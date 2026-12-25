unit ai.budget;

// Splits a provider profile's context size (characters) between the SQL in the editor, the
// earlier turns and the schema, so a long conversation does not push a small local model over
// its context window. No LCL dependencies.

{$mode delphi}{$H+}

interface

const
  // Longest SQL text read from the editor, whatever the profile's context size
  MAXEDITORSQLCHARS = 100000;

// Longest editor text sent along with a question
function EditorSqlLimit(MaxChars: Integer): Integer;
// Characters for earlier turns, given the length of the SQL sent with the question
function HistoryLimit(MaxChars, SqlChars: Integer): Integer;
// Characters left for the schema. SQL of Explain and Optimize is not limited, so the schema
// always keeps a share.
function SchemaLimit(MaxChars, SqlChars, HistoryChars: Integer): Integer;

implementation

uses
  Math;

const
  // Below this, a schema block for even one table does not fit
  MINSCHEMACHARS = 1000;

function EditorSqlLimit(MaxChars: Integer): Integer;
begin
  Result := Min(MaxChars div 2, MAXEDITORSQLCHARS);
end;

function HistoryLimit(MaxChars, SqlChars: Integer): Integer;
begin
  Result := Max(MaxChars div 2 - SqlChars, MaxChars div 4);
end;

function SchemaLimit(MaxChars, SqlChars, HistoryChars: Integer): Integer;
begin
  Result := MaxChars - Min(SqlChars, MaxChars div 2) - HistoryChars;
  Result := Max(Result, Max(MaxChars div 4, Min(MaxChars, MINSCHEMACHARS)));
end;

end.
