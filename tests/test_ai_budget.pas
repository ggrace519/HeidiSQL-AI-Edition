unit test_ai_budget;

{$mode delphi}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, ai.budget;

type
  TAiBudgetTest = class(TTestCase)
  published
    procedure SharesNeverExceedContextSize;
    procedure EditorSqlHasFixedMaximum;
    procedure ShortConversationLeavesRoomForSchema;
    procedure UnlimitedTaskSqlKeepsSchemaShare;
  end;

implementation

procedure TAiBudgetTest.SharesNeverExceedContextSize;
const
  SIZES: array[0..2] of Integer = (4000, 8000, 32768);
var
  Size, Sql, History: Integer;
begin
  for Size in SIZES do begin
    for Sql in [0, EditorSqlLimit(Size) div 3, EditorSqlLimit(Size)] do begin
      History := HistoryLimit(Size, Sql);
      AssertTrue('history always gets a share', History >= Size div 4);
      AssertTrue(Format('size %d, sql %d', [Size, Sql]),
        Sql + History + SchemaLimit(Size, Sql, History) <= Size);
    end;
  end;
end;

procedure TAiBudgetTest.EditorSqlHasFixedMaximum;
begin
  AssertEquals(4000, EditorSqlLimit(8000));
  AssertEquals('large context', MAXEDITORSQLCHARS, EditorSqlLimit(400000));
end;

procedure TAiBudgetTest.ShortConversationLeavesRoomForSchema;
begin
  AssertEquals('first question', 8000, SchemaLimit(8000, 0, 0));
  AssertEquals(7400, SchemaLimit(8000, 200, 400));
end;

procedure TAiBudgetTest.UnlimitedTaskSqlKeepsSchemaShare;
begin
  AssertEquals(4000, SchemaLimit(8000, 90000, 0));
  AssertEquals('smallest allowed context size', 1000, SchemaLimit(1000, 500, 250));
end;

initialization
  RegisterTest(TAiBudgetTest);

end.
