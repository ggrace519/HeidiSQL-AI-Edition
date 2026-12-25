unit ai.hostcontext;

// The AI assistant's only view into the main window: what the active query tab, connection and
// database are, and putting generated SQL into a query editor. Keeps main.pas details out of the
// other ai.* units. Main thread only.

{$mode delphi}{$H+}

interface

uses
  SysUtils, SynEditHighlighter, dbconnection, apphelpers;

type
  TAiHostState = record
    HasQueryTab: Boolean;
    TabNumber: Integer;        // Stable while the tab exists; the tab's Uid is blanked by "Clear"
    ConversationKey: String;   // Tab and session, see ai.conversations
    Connection: TDBConnection; // nil when not connected
    SessionName: String;
    SessionPath: String;       // Empty for sessions which are not saved
    Database: String;
    ActiveObject: String;      // Selected table or view in the database tree
    Sql: String;               // Selected text or the whole editor text, only with WithSql
    SqlTruncated: Boolean;     // Sql was cut at MAXEDITORSQLCHARS
    SqlIsSelection: Boolean;   // Sql is the selected text
    // A query tab is running a batch on the connection. Between two statements the connection is
    // briefly unlocked, so IsLockedByThread alone is not enough to know it is safe to use.
    ConnectionBusy: Boolean;
    Dialect: String;           // e.g. "MySQL 8.0.35"
  end;

  // What the active editor would contribute to a question
  TAiEditorSql = record
    LineCount: Integer;        // 0: nothing but blanks
    IsSelection: Boolean;
    TooLong: Boolean;          // More than the given number of characters
  end;

// WithSql also reads the editor text, which can be large; only needed when sending
function CaptureHostState(WithSql: Boolean): TAiHostState;
function QueryTabExists(TabNumber: Integer): Boolean;
// Changes whenever the active query tab, its text or its selection does. Cheap enough for idle time.
function ActiveEditorStamp: String;
// Reads at most about MaxChars characters, so it stays fast with huge scripts
function ActiveEditorSql(MaxChars: Integer): TAiEditorSql;
// Highlighter of the query editors, set to the dialect of the active connection
function SqlHighlighter: TSynCustomHighlighter;
// Conversation key of the active query tab, '' without one. Cheap enough for action updates.
function ActiveConversationKey: String;
// Puts Sql into the editor of the given tab, at the cursor (replacing a selection) or replacing
// the whole text. Never runs it. Returns False when the tab no longer exists.
function PutSqlIntoQueryTab(TabNumber: Integer; const Sql: String; ReplaceAll: Boolean): Boolean;
// SQL of the statement that failed in a finished query thread, '' without an SQL error. With
// "send batch in one go", the server ran a whole packet, so all of its statements are returned.
function FailedStatementSql(Thread: TQueryThread): String;

implementation

uses
  Classes, SynEdit, SynEditTypes, main, ai.budget, ai.conversations, ai.text;

function FindTab(TabNumber: Integer): TQueryTab;
begin
  Result := nil;
  if (TabNumber > 0) and Assigned(MainForm) then
    Result := MainForm.QueryTabs.TabByNumber(TabNumber);
end;

function ConnectionRunsQuery(Conn: TDBConnection): Boolean;
var
  Tab: TQueryTab;
begin
  Result := Conn.IsLockedByThread;
  for Tab in MainForm.QueryTabs do begin
    if Result then
      Break;
    // ExecutionThread frees itself and is not reset, so check QueryRunning first
    Result := Tab.QueryRunning and Assigned(Tab.ExecutionThread)
      and (Tab.ExecutionThread.Connection = Conn);
  end;
end;

function ActiveConversationKey: String;
var
  Conn: TDBConnection;
begin
  Result := '';
  if (MainForm = nil) or (csDestroying in MainForm.ComponentState)
    or (not MainForm.QueryTabs.HasActiveTab) then
    Exit;
  Conn := MainForm.ActiveConnection;
  if Conn = nil then
    Exit;
  Result := ConversationKey(MainForm.QueryTabs.ActiveTab.Number, Conn.Parameters.SessionPath);
end;

function SessionSaved(const Path: String): Boolean;
begin
  Result := (Path <> '') and AppSettings.SessionPathExists(Path);
end;

function CaptureHostState(WithSql: Boolean): TAiHostState;
var
  Tab: TQueryTab;
  Conn: TDBConnection;
  Obj: TDBObject;
begin
  Result := Default(TAiHostState);
  if (MainForm = nil) or (csDestroying in MainForm.ComponentState) then
    Exit;
  Result.HasQueryTab := MainForm.QueryTabs.HasActiveTab;
  if Result.HasQueryTab then begin
    Tab := MainForm.QueryTabs.ActiveTab;
    Result.TabNumber := Tab.Number;
    if WithSql then begin
      Result.SqlIsSelection := Tab.Memo.SelAvail;
      if Result.SqlIsSelection then
        Result.Sql := Trim(Tab.Memo.SelText)
      else
        Result.Sql := Trim(Tab.Memo.Text);
      Result.SqlTruncated := Length(Result.Sql) > MAXEDITORSQLCHARS;
      Result.Sql := Utf8Truncate(Result.Sql, MAXEDITORSQLCHARS, '');
    end;
  end;

  Conn := MainForm.ActiveConnection;
  if Conn = nil then
    Exit;
  Result.Connection := Conn;
  Result.ConnectionBusy := ConnectionRunsQuery(Conn);
  Result.SessionName := Conn.Parameters.SessionName;
  if SessionSaved(Conn.Parameters.SessionPath) then
    Result.SessionPath := Conn.Parameters.SessionPath;
  if Result.HasQueryTab then
    Result.ConversationKey := ConversationKey(Result.TabNumber, Conn.Parameters.SessionPath);
  Result.Database := MainForm.ActiveDatabase;
  Result.Dialect := Conn.Parameters.NetTypeName(False) + ' ' + Conn.ServerVersionStr;
  Obj := MainForm.ActiveDbObj;
  if Assigned(Obj) and (Obj.Connection = Conn) and (Obj.NodeType in [lntTable, lntView]) then
    Result.ActiveObject := Obj.Name;
end;

function QueryTabExists(TabNumber: Integer): Boolean;
begin
  Result := FindTab(TabNumber) <> nil;
end;

function ActiveEditorStamp: String;
var
  Memo: TSynEdit;
begin
  Result := '';
  if (MainForm = nil) or (csDestroying in MainForm.ComponentState)
    or (not MainForm.QueryTabs.HasActiveTab) then
    Exit;
  Memo := MainForm.QueryTabs.ActiveTab.Memo;
  Result := Format('%d %d %d:%d %d:%d', [MainForm.QueryTabs.ActiveTab.Number, Memo.ChangeStamp,
    Memo.BlockBegin.X, Memo.BlockBegin.Y, Memo.BlockEnd.X, Memo.BlockEnd.Y]);
end;

function ActiveEditorSql(MaxChars: Integer): TAiEditorSql;
var
  Memo: TSynEdit;
  Sql, Line: String;
  Chars, First, Last, i: Integer;
begin
  Result := Default(TAiEditorSql);
  if (MainForm = nil) or (not MainForm.QueryTabs.HasActiveTab) then
    Exit;
  Memo := MainForm.QueryTabs.ActiveTab.Memo;
  Result.IsSelection := Memo.SelAvail;
  First := 0;
  Last := Memo.Lines.Count - 1;
  if Result.IsSelection then begin
    // Only the lines selected in full. A column selection has none.
    First := Memo.BlockBegin.Y;
    Last := Memo.BlockEnd.Y - 2;
    if Memo.SelectionMode = smColumn then
      Last := First - 1;
  end;
  Chars := 0;
  for i:=First to Last do begin
    Inc(Chars, Length(Trim(Memo.Lines[i])));
    if Chars > MaxChars then begin
      Result.LineCount := Last - First + 1;
      Result.TooLong := True;
      Exit;
    end;
  end;
  if Result.IsSelection then
    Sql := Trim(Memo.SelText)
  else
    Sql := Trim(Memo.Text);
  Result.TooLong := Length(Sql) > MaxChars;
  if Sql <> '' then
    for Line in SplitLines(Sql) do
      Inc(Result.LineCount);
end;

function SqlHighlighter: TSynCustomHighlighter;
begin
  Result := MainForm.SynSQLSynUsed;
end;

function PutSqlIntoQueryTab(TabNumber: Integer; const Sql: String; ReplaceAll: Boolean): Boolean;
var
  Tab: TQueryTab;
  Memo: TSynEdit;
begin
  Tab := FindTab(TabNumber);
  Result := Assigned(Tab);
  if not Result then
    Exit;
  Memo := Tab.Memo;
  // One undo step, so Ctrl+Z restores the previous text
  Memo.BeginUndoBlock;
  try
    if ReplaceAll then
      Memo.SelectAll;
    Memo.SelText := Sql;
  finally
    Memo.EndUndoBlock;
  end;
  Memo.Modified := True;
  if Memo.CanFocus then
    Memo.SetFocus;
end;

function FailedStatementSql(Thread: TQueryThread): String;
var
  i: Integer;
begin
  Result := '';
  // The thread records which statements the server rejected; other errors have no range
  if (Thread.ErrorMessage = '') or (Thread.ErrorBatchFrom < 0)
    or (Thread.ErrorBatchTo >= Thread.Batch.Count) then
    Exit;
  for i:=Thread.ErrorBatchFrom to Thread.ErrorBatchTo do begin
    if Result <> '' then
      Result := Result + ';' + sLineBreak;
    Result := Result + Thread.Batch[i].SQL;
  end;
end;

end.
