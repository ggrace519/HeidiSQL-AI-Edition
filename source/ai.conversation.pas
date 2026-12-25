unit ai.conversation;

// Conversation of one query tab with the assistant: the turns shown in the panel, and the
// history sent along with the next request. Turns are addressed by an id that is never reused,
// so late data of a cancelled or cleared request cannot end up in a newer turn.
// Not thread-safe: only the main thread uses it; the HTTP worker hands data over through the
// controller. No LCL dependencies.

{$mode delphi}{$H+}

interface

uses
  SysUtils, ai.types;

type
  TAiTurnState = (tsStreaming, tsDone, tsFailed, tsCancelled);

  TAiTurn = record
    Id: Integer;
    Task: TAiTask;
    Title: String;          // Shown in the panel, e.g. the question or "Explain query"
    HistoryMessage: String; // The request as sent along with later ones, see HistoryPrompt
    ContextSent: String;    // Everything sent with this turn, for the "Context sent" view
    TableText: String;      // The user's words and SQL, scanned for table names by follow-ups
    Answer: String;
    Reasoning: String;
    State: TAiTurnState;
    ErrorKind: TAiErrorKind;
    ErrorMessage: String;
    Usage: TAiUsage;
  end;

  TAiConversation = class
  private
    FTurns: array of TAiTurn;
    FNextId: Integer;
    FMaxHistoryTurns: Integer;
    FMaxHistoryAnswerChars: Integer;
    FLastErrorSql: String;
    FLastErrorMessage: String;
    FLastErrorDatabase: String;
    function GetCount: Integer;
    function GetTurn(Index: Integer): TAiTurn;
  public
    constructor Create;
    // Starts a turn in streaming state, returns its id
    function StartTurn(Task: TAiTask; const Title, HistoryMessage, ContextSent: String;
      const TableText: String = ''): Integer;
    // Index of a turn id, -1 when the turn no longer exists
    function IndexOfTurn(TurnId: Integer): Integer;
    // These return False and do nothing when the turn no longer exists or is not streaming
    function AppendAnswer(TurnId: Integer; const Text: String): Boolean;
    function AppendReasoning(TurnId: Integer; const Text: String): Boolean;
    function FinishTurn(TurnId: Integer; const Usage: TAiUsage): Boolean;
    function FailTurn(TurnId: Integer; Kind: TAiErrorKind; const Message: String): Boolean;
    function CancelTurn(TurnId: Integer): Boolean;
    // Earlier successful turns as user/assistant messages, oldest first, at most MaxHistoryTurns
    // and about MaxChars characters; the oldest turns are left out first. Reasoning is never sent
    // back. Long answers are shortened, except the latest one, which a follow-up works on: it is
    // only cut at MaxChars.
    function History(MaxChars: Integer = MaxInt): TAiChatMessages;
    // Texts of the last turns, newest first, to find the tables the conversation is about. Also
    // of failed and cancelled turns, as the user may just ask again.
    function RecentTexts: TStringArray;
    // Remembers the last failed query of the tab, for "Fix error"
    // Database is where the query ran, so a fix is not asked for with another database's schema
    procedure SetQueryError(const Sql, Message, Database: String);
    procedure Clear;
    property Count: Integer read GetCount;
    property Turns[Index: Integer]: TAiTurn read GetTurn; default;
    property MaxHistoryTurns: Integer read FMaxHistoryTurns write FMaxHistoryTurns;
    property MaxHistoryAnswerChars: Integer read FMaxHistoryAnswerChars write FMaxHistoryAnswerChars;
    property LastErrorSql: String read FLastErrorSql;
    property LastErrorMessage: String read FLastErrorMessage;
    property LastErrorDatabase: String read FLastErrorDatabase;
  end;

implementation

uses
  Math, ai.text;

constructor TAiConversation.Create;
begin
  inherited;
  FMaxHistoryTurns := 6;
  FMaxHistoryAnswerChars := 4000;
end;

function TAiConversation.GetCount: Integer;
begin
  Result := Length(FTurns);
end;

function TAiConversation.GetTurn(Index: Integer): TAiTurn;
begin
  Result := FTurns[Index];
end;

function TAiConversation.StartTurn(Task: TAiTask; const Title, HistoryMessage, ContextSent: String;
  const TableText: String = ''): Integer;
var
  i: Integer;
begin
  Inc(FNextId);
  Result := FNextId;
  SetLength(FTurns, Length(FTurns) + 1);
  i := High(FTurns);
  FTurns[i] := Default(TAiTurn);
  FTurns[i].Id := Result;
  FTurns[i].Task := Task;
  FTurns[i].Title := Title;
  FTurns[i].HistoryMessage := HistoryMessage;
  FTurns[i].ContextSent := ContextSent;
  FTurns[i].TableText := TableText;
  FTurns[i].State := tsStreaming;
end;

function TAiConversation.IndexOfTurn(TurnId: Integer): Integer;
var
  i: Integer;
begin
  for i:=High(FTurns) downto 0 do begin
    if FTurns[i].Id = TurnId then
      Exit(i);
  end;
  Result := -1;
end;

function TAiConversation.AppendAnswer(TurnId: Integer; const Text: String): Boolean;
var
  i: Integer;
begin
  i := IndexOfTurn(TurnId);
  Result := (i >= 0) and (FTurns[i].State = tsStreaming);
  if Result then
    FTurns[i].Answer := FTurns[i].Answer + Text;
end;

function TAiConversation.AppendReasoning(TurnId: Integer; const Text: String): Boolean;
var
  i: Integer;
begin
  i := IndexOfTurn(TurnId);
  Result := (i >= 0) and (FTurns[i].State = tsStreaming);
  if Result then
    FTurns[i].Reasoning := FTurns[i].Reasoning + Text;
end;

function TAiConversation.FinishTurn(TurnId: Integer; const Usage: TAiUsage): Boolean;
var
  i: Integer;
begin
  i := IndexOfTurn(TurnId);
  Result := (i >= 0) and (FTurns[i].State = tsStreaming);
  if Result then begin
    FTurns[i].Usage := Usage;
    FTurns[i].State := tsDone;
  end;
end;

function TAiConversation.FailTurn(TurnId: Integer; Kind: TAiErrorKind; const Message: String): Boolean;
var
  i: Integer;
begin
  i := IndexOfTurn(TurnId);
  Result := (i >= 0) and (FTurns[i].State = tsStreaming);
  if Result then begin
    FTurns[i].ErrorKind := Kind;
    FTurns[i].ErrorMessage := Message;
    FTurns[i].State := tsFailed;
  end;
end;

function TAiConversation.CancelTurn(TurnId: Integer): Boolean;
var
  i: Integer;
begin
  i := IndexOfTurn(TurnId);
  Result := (i >= 0) and (FTurns[i].State = tsStreaming);
  if Result then begin
    FTurns[i].ErrorKind := ekCancelled;
    FTurns[i].State := tsCancelled;
  end;
end;

function TAiConversation.History(MaxChars: Integer = MaxInt): TAiChatMessages;
const
  CUTMARK = #10'[...]';
var
  i, Taken, Used: Integer;
  Question, Answer: String;
begin
  Result := nil;
  Taken := 0;
  Used := 0;
  for i:=High(FTurns) downto 0 do begin
    if Taken >= FMaxHistoryTurns then
      Break;
    // Reasoning written inline is not sent back
    Answer := StripThinking(FTurns[i].Answer);
    if (FTurns[i].State <> tsDone) or (Answer = '') then
      Continue;
    Question := FTurns[i].HistoryMessage;
    if Taken = 0 then begin
      Question := Utf8Truncate(Question, MaxChars div 2, CUTMARK);
      Answer := Utf8Truncate(Answer, MaxChars - Length(Question), CUTMARK);
    end else begin
      Answer := Utf8Truncate(Answer, FMaxHistoryAnswerChars, CUTMARK);
      if Used + Length(Question) + Length(Answer) > MaxChars then
        Break;
    end;
    Inc(Used, Length(Question) + Length(Answer));
    Inc(Taken);
    Result := [AiChatMessage(crUser, Question), AiChatMessage(crAssistant, Answer)] + Result;
  end;
end;

function TAiConversation.RecentTexts: TStringArray;
var
  i: Integer;
begin
  Result := nil;
  for i:=High(FTurns) downto Max(0, Length(FTurns) - FMaxHistoryTurns) do
    Result := Result + [FTurns[i].TableText + #10 + StripThinking(FTurns[i].Answer)];
end;

procedure TAiConversation.SetQueryError(const Sql, Message, Database: String);
begin
  FLastErrorSql := Sql;
  FLastErrorMessage := Message;
  FLastErrorDatabase := Database;
end;

procedure TAiConversation.Clear;
begin
  FTurns := nil;
  FLastErrorSql := '';
  FLastErrorMessage := '';
  FLastErrorDatabase := '';
end;

end.
