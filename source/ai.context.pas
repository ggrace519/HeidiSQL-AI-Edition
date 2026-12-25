unit ai.context;

// Schema context for the model: which tables get full detail, and a compact text format that
// fits a character budget. Works on plain records filled by the caller, no database access and
// no LCL dependencies.
//
// Format, one block per detailed table, then the remaining table names:
//   orders (~12000 rows) -- Customer orders
//     id int PK
//     customer_id int NOT NULL -> customers.id
//   Other tables: audit_log (~3M rows), settings, ...

{$mode delphi}{$H+}

interface

uses
  SysUtils;

type
  TAiSchemaColumn = record
    Name: String;
    DataType: String;      // As shown to users, e.g. "varchar(100)"
    NotNull: Boolean;
    PrimaryKey: Boolean;
    Comment: String;
  end;

  TAiForeignKey = record
    Columns: TStringArray;
    RefTable: String;
    RefColumns: TStringArray;
  end;

  TAiSchemaTable = record
    Name: String;
    IsView: Boolean;
    RowsEstimate: Int64;   // -1 when unknown
    Comment: String;
    DetailLoaded: Boolean; // Columns, keys and indexes were fetched
    Columns: array of TAiSchemaColumn;
    ForeignKeys: array of TAiForeignKey;
    Indexes: TStringArray; // e.g. "idx_customer (customer_id)", only filled when useful
  end;
  TAiSchemaTables = array of TAiSchemaTable;

  TAiContextBudget = record
    MaxChars: Integer;
    MaxDetailTables: Integer;
    MaxColumnsPerTable: Integer;
    MaxTableNames: Integer;
    MaxCommentLen: Integer;
  end;

// Defaults: schema text costs about 2 characters per token, so 8000 characters are ~4k tokens,
// which fits the context window of small local models.
function DefaultContextBudget: TAiContextBudget;

// Table names occurring in Text as whole words, case-insensitive, in TableNames order.
// Simple English plurals match ("order" finds "orders", "category" finds "categories").
// Only the first 200000 bytes of Text are scanned.
function FindMentionedTables(const Text: String; const TableNames: TStringArray): TStringArray;

// Tables whose name contains a word of Prompt as one of its parts ("address" finds
// "customer_addresses"), not yet in Known. Tables which also share a part with a table in Known
// come first. Common words are ignored. At most MaxCount entries.
function FindPartlyMentionedTables(const Prompt: String; const TableNames, Known: TStringArray;
  MaxCount: Integer): TStringArray;

type
  // Where to look for the tables a request is about
  TAiTableSources = record
    Prompt: String;
    Sql: String;
    ActiveObject: String;  // Selected in the database tree, may be empty
    Recent: TStringArray;  // Earlier turns of the conversation, newest first
  end;

// Tables to load in detail, by priority: mentioned in Prompt, used in Sql, in the latest turn,
// partly mentioned in Prompt, in older turns, the active object, then all tables if there are no
// more than MaxDetail. Deduplicated, at most MaxDetail entries.
function PlanDetailTables(const TableNames: TStringArray; const Sources: TAiTableSources;
  MaxDetail: Integer): TStringArray;

// Tables referenced by foreign keys of the given detailed tables, not yet in Detailed
function ForeignKeyNeighbours(const Tables: TAiSchemaTables; const Detailed: TStringArray): TStringArray;

// Formats the context. DetailOrder lists the tables to show in detail, most important first;
// a detailed block that does not fit the remaining budget is shown as a name only.
function FormatSchemaContext(const Tables: TAiSchemaTables; const DetailOrder: TStringArray;
  const Budget: TAiContextBudget): String;

implementation

uses
  Classes, Math, StrUtils, ai.text;

const
  // Text beyond this is not scanned for table names, so a huge script cannot stall the UI
  MAXSCANBYTES = 200000;
  // Partly matching names are guesses, so only a few may take room from the other tables
  MAXPARTLYMENTIONED = 5;
  MINPARTLEN = 3;
  // Words of ordinary requests which say nothing about a table
  COMMONWORDS: array[0..37] of String = ('add', 'all', 'and', 'are', 'but', 'can', 'column', 'data',
    'each', 'for', 'from', 'get', 'give', 'has', 'have', 'her', 'his', 'how', 'its', 'list', 'make',
    'not', 'now', 'only', 'per', 'query', 'row', 'show', 'table', 'that', 'the', 'their', 'them',
    'thi', 'this', 'use', 'where', 'with');

function DefaultContextBudget: TAiContextBudget;
begin
  Result.MaxChars := 8000;
  Result.MaxDetailTables := 25;
  Result.MaxColumnsPerTable := 50;
  Result.MaxTableNames := 400;
  Result.MaxCommentLen := 80;
end;

function IndexOfText(const List: TStringArray; const Value: String): Integer;
var
  i: Integer;
begin
  for i:=0 to High(List) do begin
    if SameText(List[i], Value) then
      Exit(i);
  end;
  Result := -1;
end;

procedure AddUnique(var List: TStringArray; const Value: String);
begin
  if (Value <> '') and (IndexOfText(List, Value) < 0) then begin
    SetLength(List, Length(List) + 1);
    List[High(List)] := Value;
  end;
end;

function IsWordChar(c: Char): Boolean;
begin
  Result := c in ['A'..'Z', 'a'..'z', '0'..'9', '_', '$', #128..#255];
end;

function NewWordSet: TStringList;
begin
  Result := TStringList.Create;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
  Result.CaseSensitive := True;
end;

// Lowercase words of Text, splitting on everything but identifier characters
procedure CollectWords(const Text: String; Words: TStringList);
var
  i, Start, Len: Integer;
begin
  Len := Length(Text);
  if Len > MAXSCANBYTES then
    Len := MAXSCANBYTES;
  i := 1;
  while i <= Len do begin
    if IsWordChar(Text[i]) then begin
      Start := i;
      while (i <= Len) and IsWordChar(Text[i]) do
        Inc(i);
      Words.Add(LowerCase(Copy(Text, Start, i - Start)));
    end else
      Inc(i);
  end;
end;

// Rough English singular, only used to match words against table names
function Singular(const Word: String): String;
begin
  Result := Word;
  if Length(Result) <= 3 then
    Exit;
  if Result.EndsWith('ies') then
    Result := Copy(Result, 1, Length(Result) - 3) + 'y'                  // categories
  else if Result.EndsWith('sses') or Result.EndsWith('uses') or Result.EndsWith('xes')
    or Result.EndsWith('ches') or Result.EndsWith('shes') then
    SetLength(Result, Length(Result) - 2)                                // addresses, statuses, boxes
  else if Result.EndsWith('s') and not (Result.EndsWith('ss') or Result.EndsWith('us')) then
    SetLength(Result, Length(Result) - 1);                               // orders
end;

function FindMentionedTables(const Text: String; const TableNames: TStringArray): TStringArray;
var
  Words, Singulars: TStringList;
  i, Dummy: Integer;
  Name: String;
begin
  Result := nil;
  Words := NewWordSet;
  Singulars := NewWordSet;
  try
    CollectWords(Text, Words);
    for i:=0 to Words.Count-1 do
      Singulars.Add(Singular(Words[i]));
    for i:=0 to High(TableNames) do begin
      Name := LowerCase(TableNames[i]);
      if Words.Find(Name, Dummy) or Singulars.Find(Singular(Name), Dummy) then
        AddUnique(Result, TableNames[i]);
    end;
  finally
    Words.Free;
    Singulars.Free;
  end;
end;

// Singular, lowercase parts of an identifier: "customerAddresses" and "customer_addresses" both
// give "customer" and "address"
procedure CollectNameParts(const Name: String; Parts: TStringList);
var
  Spaced: String;
  i: Integer;
  Words: TStringList;
begin
  Spaced := '';
  for i:=1 to Length(Name) do begin
    if (i > 1) and (Name[i] in ['A'..'Z']) and (Name[i-1] in ['a'..'z', '0'..'9']) then
      Spaced := Spaced + ' ';
    if Name[i] in ['_', '$'] then
      Spaced := Spaced + ' '
    else
      Spaced := Spaced + Name[i];
  end;
  Words := NewWordSet;
  try
    CollectWords(Spaced, Words);
    for i:=0 to Words.Count-1 do begin
      if Length(Words[i]) >= MINPARTLEN then
        Parts.Add(Singular(Words[i]));
    end;
  finally
    Words.Free;
  end;
end;

function FindPartlyMentionedTables(const Prompt: String; const TableNames, Known: TStringArray;
  MaxCount: Integer): TStringArray;
var
  Asked, KnownParts, Parts: TStringList;
  Scores: array of Integer;
  Name, CommonWord: String;
  i, p, Best, Dummy, Hits: Integer;
  Related: Boolean;
begin
  Result := nil;
  Asked := NewWordSet;
  KnownParts := NewWordSet;
  Parts := NewWordSet;
  try
    CollectNameParts(Prompt, Asked);
    for CommonWord in COMMONWORDS do begin
      if Asked.Find(CommonWord, Dummy) then
        Asked.Delete(Dummy);
    end;
    if Asked.Count = 0 then
      Exit;
    for Name in Known do
      CollectNameParts(Name, KnownParts);
    SetLength(Scores, Length(TableNames));
    for i:=0 to High(TableNames) do begin
      Scores[i] := 0;
      if IndexOfText(Known, TableNames[i]) >= 0 then
        Continue;
      Parts.Clear;
      CollectNameParts(TableNames[i], Parts);
      Hits := 0;
      Related := False;
      for p:=0 to Parts.Count-1 do begin
        if Asked.Find(Parts[p], Dummy) then
          Inc(Hits)
        else if KnownParts.Find(Parts[p], Dummy) then
          Related := True;
      end;
      // More matching words win, then relation to a known table, then the shorter name
      if Hits > 0 then
        Scores[i] := Hits * 100 + IfThen(Related, 50, 0) + 20 - Min(Parts.Count, 10);
    end;
    while Length(Result) < MaxCount do begin
      Best := -1;
      for i:=0 to High(Scores) do begin
        if (Scores[i] > 0) and ((Best < 0) or (Scores[i] > Scores[Best])) then
          Best := i;
      end;
      if Best < 0 then
        Break;
      AddUnique(Result, TableNames[Best]);
      Scores[Best] := 0;
    end;
  finally
    Asked.Free;
    KnownParts.Free;
    Parts.Free;
  end;
end;

function PlanDetailTables(const TableNames: TStringArray; const Sources: TAiTableSources;
  MaxDetail: Integer): TStringArray;
var
  Name: String;
  Planned: TStringArray;
  i: Integer;

  procedure AddMentioned(const Text: String);
  var
    Found: String;
  begin
    for Found in FindMentionedTables(Text, TableNames) do
      AddUnique(Planned, Found);
  end;

begin
  Planned := nil;
  AddMentioned(Sources.Prompt);
  AddMentioned(Sources.Sql);
  if Length(Sources.Recent) > 0 then
    AddMentioned(Sources.Recent[0]);
  for Name in FindPartlyMentionedTables(Sources.Prompt, TableNames, Planned, MAXPARTLYMENTIONED) do
    AddUnique(Planned, Name);
  for i:=1 to High(Sources.Recent) do
    AddMentioned(Sources.Recent[i]);
  Result := Planned;
  if IndexOfText(TableNames, Sources.ActiveObject) >= 0 then
    AddUnique(Result, TableNames[IndexOfText(TableNames, Sources.ActiveObject)]);
  if Length(TableNames) <= MaxDetail then begin
    for Name in TableNames do
      AddUnique(Result, Name);
  end;
  if Length(Result) > MaxDetail then
    SetLength(Result, MaxDetail);
end;

function FindTable(const Tables: TAiSchemaTables; const Name: String): Integer;
var
  i: Integer;
begin
  for i:=0 to High(Tables) do begin
    if SameText(Tables[i].Name, Name) then
      Exit(i);
  end;
  Result := -1;
end;

function ForeignKeyNeighbours(const Tables: TAiSchemaTables; const Detailed: TStringArray): TStringArray;
var
  Name: String;
  t, f: Integer;
begin
  Result := nil;
  for Name in Detailed do begin
    t := FindTable(Tables, Name);
    if t < 0 then
      Continue;
    for f:=0 to High(Tables[t].ForeignKeys) do begin
      if (IndexOfText(Detailed, Tables[t].ForeignKeys[f].RefTable) < 0)
        and (FindTable(Tables, Tables[t].ForeignKeys[f].RefTable) >= 0) then
        AddUnique(Result, Tables[FindTable(Tables, Tables[t].ForeignKeys[f].RefTable)].Name);
    end;
  end;
end;

function OneLine(const Text: String; MaxLen: Integer): String;
begin
  Result := Text.Replace(#13#10, ' ').Replace(#10, ' ').Replace(#13, ' ').Trim;
  if (MaxLen > 3) and (Length(Result) > MaxLen) then
    Result := Utf8Truncate(Result, MaxLen - 3);
end;

function RowsLabel(Rows: Int64): String;
begin
  if Rows < 0 then
    Result := ''
  else if Rows >= 999500 then
    Result := ' (~' + IntToStr(Round(Rows / 1000000)) + 'M rows)'
  else if Rows >= 10000 then
    Result := ' (~' + IntToStr(Round(Rows / 1000)) + 'k rows)'
  else
    Result := ' (~' + IntToStr(Rows) + ' rows)';
end;

function NameLabel(const Table: TAiSchemaTable): String;
begin
  Result := Table.Name;
  if Table.IsView then
    Result := Result + ' [view]';
  Result := Result + RowsLabel(Table.RowsEstimate);
end;

function FormatTableBlock(const Table: TAiSchemaTable; const Budget: TAiContextBudget): String;
var
  Lines: TStringList;
  c, f: Integer;
  Col: TAiSchemaColumn;
  Line: String;
  SingleFkTarget: array of String;
begin
  Lines := TStringList.Create;
  try
    Line := NameLabel(Table);
    if Table.Comment <> '' then
      Line := Line + ' -- ' + OneLine(Table.Comment, Budget.MaxCommentLen);
    Lines.Add(Line);
    // Single-column foreign keys are shown on their column, others on their own line
    SetLength(SingleFkTarget, Length(Table.Columns));
    for f:=0 to High(Table.ForeignKeys) do begin
      if Length(Table.ForeignKeys[f].Columns) <> 1 then
        Continue;
      for c:=0 to High(Table.Columns) do begin
        if SameText(Table.Columns[c].Name, Table.ForeignKeys[f].Columns[0]) then
          SingleFkTarget[c] := Table.ForeignKeys[f].RefTable + '.'
            + IfThen(Length(Table.ForeignKeys[f].RefColumns) > 0, Table.ForeignKeys[f].RefColumns[0], '?');
      end;
    end;
    for c:=0 to High(Table.Columns) do begin
      if c >= Budget.MaxColumnsPerTable then begin
        Lines.Add('  ... +' + IntToStr(Length(Table.Columns) - c) + ' columns');
        Break;
      end;
      Col := Table.Columns[c];
      Line := '  ' + Col.Name + ' ' + Col.DataType;
      if Col.PrimaryKey then
        Line := Line + ' PK'
      else if Col.NotNull then
        Line := Line + ' NOT NULL';
      if SingleFkTarget[c] <> '' then
        Line := Line + ' -> ' + SingleFkTarget[c];
      if Col.Comment <> '' then
        Line := Line + ' -- ' + OneLine(Col.Comment, Budget.MaxCommentLen);
      Lines.Add(Line);
    end;
    for f:=0 to High(Table.ForeignKeys) do begin
      if Length(Table.ForeignKeys[f].Columns) > 1 then
        Lines.Add('  FK (' + String.Join(', ', Table.ForeignKeys[f].Columns) + ') -> '
          + Table.ForeignKeys[f].RefTable + ' (' + String.Join(', ', Table.ForeignKeys[f].RefColumns) + ')');
    end;
    for Line in Table.Indexes do
      Lines.Add('  INDEX ' + Line);
    Lines.LineBreak := #10;
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function FormatSchemaContext(const Tables: TAiSchemaTables; const DetailOrder: TStringArray;
  const Budget: TAiContextBudget): String;
var
  Detailed, NameOnly: TStringArray;
  Name, Block, NamesLine, Item: String;
  t, i, Listed: Integer;
begin
  Result := '';
  Detailed := nil;
  NameOnly := nil;
  for Name in DetailOrder do begin
    t := FindTable(Tables, Name);
    if (t < 0) or (not Tables[t].DetailLoaded) or (Length(Detailed) >= Budget.MaxDetailTables) then
      Continue;
    Block := FormatTableBlock(Tables[t], Budget);
    // Leave room for a short names line
    if Length(Result) + Length(Block) > Budget.MaxChars - 200 then
      Continue;
    Result := Result + Block;
    AddUnique(Detailed, Tables[t].Name);
  end;

  for i:=0 to High(Tables) do begin
    if IndexOfText(Detailed, Tables[i].Name) < 0 then
      AddUnique(NameOnly, Tables[i].Name);
  end;
  if Length(NameOnly) = 0 then
    Exit;

  NamesLine := IfThen(Length(Detailed) > 0, 'Other tables: ', 'Tables: ');
  Listed := 0;
  for Name in NameOnly do begin
    Item := NameLabel(Tables[FindTable(Tables, Name)]);
    if (Listed >= Budget.MaxTableNames)
      or (Length(Result) + Length(NamesLine) + Length(Item) + 40 > Budget.MaxChars) then
      Break;
    if Listed > 0 then
      NamesLine := NamesLine + ', ';
    NamesLine := NamesLine + Item;
    Inc(Listed);
  end;
  if Listed < Length(NameOnly) then
    NamesLine := NamesLine + IfThen(Listed > 0, ', ', '') + '... ' + IntToStr(Length(NameOnly) - Listed) + ' more';
  Result := Result + NamesLine + #10;
end;

end.
