unit ai.turnview;

// One turn in the assistant's chat: the user's message as a tinted block, then the answer as text
// and SQL cards. Updated in place while the answer streams. Created in code; the chat view sets
// its width and asks for the height.

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, Controls, StdCtrls, ExtCtrls, Graphics, Menus, SynEditHighlighter,
  ai.conversation, ai.sqlextract, ai.sqlcard;

type
  TAiTurnView = class(TPanel)
  private
    FTurn: TAiTurn;
    FShown: Boolean;
    FQuestion: TPanel;
    FLabelQuestion: TLabel;
    FParts: array of TControl;   // TLabel for text, TAiSqlCard for SQL
    FLabelState: TLabel;         // Waiting, error, cancelled
    FHighlighter: TSynCustomHighlighter;
    FArrangedWidth: Integer;     // 0: content changed since the last Arrange
    FArrangedHeight: Integer;
    FOnPutSql: TAiPutSqlEvent;
    FOnWheel: TMouseWheelEvent;
    function NewLabel(AParent: TWinControl): TLabel;
    procedure ShowParts(const Parts: TAiAnswerParts);
    procedure ShowState(HasAnswer: Boolean);
  public
    constructor Create(AOwner: TComponent; AParent: TWinControl; Highlighter: TSynCustomHighlighter;
      Menu: TPopupMenu); reintroduce;
    procedure ShowTurn(const Turn: TAiTurn);
    // Places the controls for the given width and returns the height they need
    function Arrange(AWidth: Integer): Integer;
    // The message Control belongs to, for copying: the user's or the answer
    function MessageText(Control: TControl): String;
    property Turn: TAiTurn read FTurn;
    property OnPutSql: TAiPutSqlEvent read FOnPutSql write FOnPutSql;
    property OnWheel: TMouseWheelEvent read FOnWheel write FOnWheel;
  end;

implementation

uses
  apphelpers, ai.text;

// Color with a share of Tint mixed in; works for light and dark themes
function Blend(Color, Tint: TColor; Percent: Integer): TColor;
var
  A, B: LongInt;

  function Mix(X, Y: Byte): Byte;
  begin
    Result := (X * (100 - Percent) + Y * Percent) div 100;
  end;

begin
  A := ColorToRGB(Color);
  B := ColorToRGB(Tint);
  Result := RGBToColor(Mix(Red(A), Red(B)), Mix(Green(A), Green(B)), Mix(Blue(A), Blue(B)));
end;

constructor TAiTurnView.Create(AOwner: TComponent; AParent: TWinControl;
  Highlighter: TSynCustomHighlighter; Menu: TPopupMenu);
begin
  inherited Create(AOwner);
  Parent := AParent;
  BevelOuter := bvNone;
  Caption := '';
  PopupMenu := Menu;
  FHighlighter := Highlighter;
  FQuestion := TPanel.Create(Self);
  FQuestion.Parent := Self;
  FQuestion.BevelOuter := bvNone;
  FQuestion.Caption := '';
  FQuestion.ParentColor := False;
  FQuestion.Color := Blend(clWindow, clHighlight, 20);
  FQuestion.Font.Color := clWindowText;
  FQuestion.PopupMenu := Menu;
  FLabelQuestion := NewLabel(FQuestion);
  FLabelState := NewLabel(Self);
end;

function TAiTurnView.NewLabel(AParent: TWinControl): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := AParent;
  Result.AutoSize := False;
  Result.WordWrap := True;
  Result.ShowAccelChar := False;
  Result.PopupMenu := PopupMenu;
end;

procedure TAiTurnView.ShowTurn(const Turn: TAiTurn);
var
  Parts: TAiAnswerParts;
begin
  if FShown and (Turn.State = FTurn.State) and (Turn.Answer = FTurn.Answer)
    and ((Turn.Reasoning = '') = (FTurn.Reasoning = '')) then
    Exit;
  FShown := True;
  FTurn := Turn;
  FArrangedWidth := 0;
  FLabelQuestion.Caption := Turn.Title;
  Parts := AnswerParts(Turn.Answer);
  ShowParts(Parts);
  ShowState(Length(Parts) > 0);
end;

procedure TAiTurnView.ShowParts(const Parts: TAiAnswerParts);
var
  i: Integer;
  Card: TAiSqlCard;
begin
  // Parts already shown are kept, so streaming does not flicker or lose a selection
  for i:=High(FParts) downto 0 do begin
    if (i <= High(Parts)) and ((FParts[i] is TAiSqlCard) = Parts[i].IsSql) then
      Continue;
    FParts[i].Free;
    Delete(FParts, i, 1);
    // What follows would no longer be at its own index
    while High(FParts) >= i do begin
      FParts[High(FParts)].Free;
      SetLength(FParts, High(FParts));
    end;
  end;
  for i:=0 to High(Parts) do begin
    if i > High(FParts) then begin
      SetLength(FParts, i + 1);
      if Parts[i].IsSql then begin
        Card := TAiSqlCard.Create(Self, Self, FHighlighter);
        Card.OnPutSql := FOnPutSql;
        Card.OnWheel := FOnWheel;
        FParts[i] := Card;
      end else
        FParts[i] := NewLabel(Self);
    end;
    if Parts[i].IsSql then
      TAiSqlCard(FParts[i]).ShowSql(Parts[i].Text, FTurn.State = tsDone)
    else
      FParts[i].Caption := Parts[i].Text;
  end;
end;

procedure TAiTurnView.ShowState(HasAnswer: Boolean);
var
  Text: String;
begin
  Text := '';
  case FTurn.State of
    tsStreaming:
      if not HasAnswer then begin
        if (FTurn.Reasoning <> '') or (FTurn.Answer <> '') then
          Text := _('Thinking...')
        else
          Text := _('Waiting for the answer...');
      end;
    tsDone:
      if not HasAnswer then
        Text := _('The answer was empty.');
    tsFailed: Text := f_('Error: %s', [FTurn.ErrorMessage]);
    tsCancelled: Text := _('Cancelled.');
  end;
  FLabelState.Caption := Text;
  FLabelState.Visible := Text <> '';
  if FTurn.State = tsFailed then
    FLabelState.Font.Color := clRed
  else
    FLabelState.Font.Color := clGrayText;
end;

function TAiTurnView.Arrange(AWidth: Integer): Integer;
var
  Gap, Indent, y, h: Integer;
  Part: TControl;
begin
  if AWidth = FArrangedWidth then
    Exit(FArrangedHeight);
  Gap := Scale96ToForm(8);
  // The user's messages are indented on the left, like in other chat programs
  Indent := Scale96ToForm(28);
  h := WrappedTextHeight(FLabelQuestion, AWidth - Indent - 2 * Gap);
  FQuestion.SetBounds(Indent, 0, AWidth - Indent, h + Gap);
  FLabelQuestion.SetBounds(Gap, Gap div 2, AWidth - Indent - 2 * Gap, h);
  y := FQuestion.Height + Gap;
  for Part in FParts do begin
    if Part is TAiSqlCard then
      h := TAiSqlCard(Part).Arrange(AWidth)
    else
      h := WrappedTextHeight(TLabel(Part), AWidth);
    Part.SetBounds(0, y, AWidth, h);
    Inc(y, h + Gap);
  end;
  if FLabelState.Visible then begin
    h := WrappedTextHeight(FLabelState, AWidth);
    FLabelState.SetBounds(0, y, AWidth, h);
    Inc(y, h + Gap);
  end;
  FArrangedWidth := AWidth;
  FArrangedHeight := y;
  Result := y;
end;

function TAiTurnView.MessageText(Control: TControl): String;
var
  Part: TAiAnswerPart;
begin
  if (Control = FLabelQuestion) or (Control = FQuestion) then
    Exit(FTurn.Title);
  Result := '';
  for Part in AnswerParts(FTurn.Answer) do begin
    if Result <> '' then
      Result := Result + LineEnding + LineEnding;
    Result := Result + String.Join(LineEnding, SplitLines(Part.Text));
  end;
  if Result = '' then
    Result := FLabelState.Caption;
end;

end.
