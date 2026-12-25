unit ai.sqlcard;

// One SQL block of an answer in the assistant's chat: the highlighted, selectable SQL with its own
// Insert, Replace and Copy buttons, and a warning when it changes data or structure. Created in
// code; the chat view sets its width and asks for the height.

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, Controls, StdCtrls, ExtCtrls, Graphics, LCLIntf, LCLType, SynEdit, SynEditTypes,
  SynEditHighlighter;

type
  TAiPutSqlEvent = procedure(const Sql: String; ReplaceAll: Boolean) of object;

  TAiSqlCard = class(TPanel)
  private
    FMemo: TSynEdit;
    FButtons: array[0..2] of TButton;  // Insert, Replace, Copy
    FLabelBadge: TLabel;
    FSql: String;
    FReady: Boolean;
    FOnPutSql: TAiPutSqlEvent;
    function NewButton(const ACaption, AHint: String; Handler: TNotifyEvent): TButton;
    procedure InsertClick(Sender: TObject);
    procedure ReplaceClick(Sender: TObject);
    procedure CopyClick(Sender: TObject);
    procedure SetOnWheel(Value: TMouseWheelEvent);
    procedure UpdateBadge;
  public
    constructor Create(AOwner: TComponent; AParent: TWinControl; Highlighter: TSynCustomHighlighter); reintroduce;
    destructor Destroy; override;
    // Ready is False while the answer is streaming or incomplete: then the SQL cannot be used yet
    procedure ShowSql(const Sql: String; Ready: Boolean);
    // Places the controls for the given width and returns the height they need
    function Arrange(AWidth: Integer): Integer;
    property OnPutSql: TAiPutSqlEvent read FOnPutSql write FOnPutSql;
    property OnWheel: TMouseWheelEvent write SetOnWheel;
  end;

// Height of Text in the label's font, wrapped to AWidth
function WrappedTextHeight(ALabel: TLabel; AWidth: Integer): Integer;

implementation

uses
  Math, Clipbrd, apphelpers, ai.sqlextract;

function WrappedTextHeight(ALabel: TLabel; AWidth: Integer): Integer;
var
  DC: HDC;
  OldFont: HGDIOBJ;
  R: TRect;
begin
  // Like TLabel's own size calculation, which needs a laid out parent to know the width
  R := Rect(0, 0, Max(AWidth, 1), 0);
  DC := GetDC(ALabel.Parent.Handle);
  try
    OldFont := SelectObject(DC, ALabel.Font.Reference.Handle);
    DrawText(DC, PChar(ALabel.Caption), Length(ALabel.Caption), R,
      DT_CALCRECT or DT_WORDBREAK or DT_NOPREFIX or DT_EXPANDTABS);
    SelectObject(DC, OldFont);
  finally
    ReleaseDC(ALabel.Parent.Handle, DC);
  end;
  Result := R.Bottom - R.Top;
end;

constructor TAiSqlCard.Create(AOwner: TComponent; AParent: TWinControl; Highlighter: TSynCustomHighlighter);
var
  FontName: String;
begin
  inherited Create(AOwner);
  Parent := AParent;
  BevelOuter := bvNone;
  Caption := '';
  // Without an owner, so that TMainForm.SetupSynEditors does not find it and turn it into a
  // query editor with gutter, both scrollbars and editing shortcuts
  FMemo := TSynEdit.Create(nil);
  FMemo.Parent := Self;
  FMemo.ReadOnly := True;
  FMemo.Gutter.Visible := False;
  FMemo.RightGutter.Visible := False;
  FMemo.ScrollBars := ssAutoHorizontal;
  FMemo.Options := FMemo.Options + [eoNoCaret, eoHideRightMargin] - [eoScrollPastEol, eoScrollPastEof];
  FMemo.Color := clWindow;
  FMemo.Highlighter := Highlighter;
  FontName := AppSettings.ReadString(asFontName);
  if FontName <> '' then
    FMemo.Font.Name := FontName;
  FMemo.Font.Size := AppSettings.ReadInt(asFontSize);
  FButtons[0] := NewButton(_('Insert'),
    _('Insert the SQL at the cursor of the query editor. It is not executed.'), InsertClick);
  FButtons[1] := NewButton(_('Replace'),
    _('Replace the whole query editor text with the SQL. It is not executed.'), ReplaceClick);
  FButtons[2] := NewButton(_('Copy'), '', CopyClick);
  FLabelBadge := TLabel.Create(Self);
  FLabelBadge.Parent := Self;
  FLabelBadge.AutoSize := False;
  FLabelBadge.WordWrap := True;
  FLabelBadge.Font.Color := clRed;
end;

destructor TAiSqlCard.Destroy;
begin
  FreeAndNil(FMemo);
  inherited;
end;

function TAiSqlCard.NewButton(const ACaption, AHint: String; Handler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.Caption := ACaption;
  Result.Hint := AHint;
  Result.OnClick := Handler;
end;

procedure TAiSqlCard.SetOnWheel(Value: TMouseWheelEvent);
begin
  FMemo.OnMouseWheel := Value;
end;

procedure TAiSqlCard.ShowSql(const Sql: String; Ready: Boolean);
var
  Button: TButton;
begin
  if Sql <> FSql then begin
    FSql := Sql;
    FMemo.Text := Sql;
  end;
  FReady := Ready;
  for Button in FButtons do
    Button.Enabled := Ready;
  UpdateBadge;
end;

procedure TAiSqlCard.UpdateBadge;
var
  Effects: TSqlEffects;
  Text: String;
begin
  Text := '';
  if FReady then begin
    Effects := SqlEffects(FSql);
    if seModifiesSchema in Effects then
      Text := _('Changes the database structure (DDL). Review it before running.')
    else if seModifiesData in Effects then
      Text := _('Changes data (DML). Review it before running.');
  end;
  FLabelBadge.Caption := Text;
  FLabelBadge.Visible := Text <> '';
end;

function TAiSqlCard.Arrange(AWidth: Integer): Integer;
var
  Gap, x, w, h, RowHeight, Longest, i: Integer;
  Button: TButton;
begin
  Gap := Scale96ToForm(4);
  Longest := 0;
  for i:=0 to FMemo.Lines.Count-1 do
    Longest := Max(Longest, Length(FMemo.Lines[i]));
  h := Max(FMemo.Lines.Count, 1) * FMemo.LineHeight + Gap;
  if Longest * FMemo.CharWidth > AWidth - 2 * Gap then
    Inc(h, GetSystemMetrics(SM_CYHSCROLL));
  FMemo.SetBounds(0, 0, AWidth, h);
  Result := h + Gap;

  x := 0;
  RowHeight := 0;
  for Button in FButtons do begin
    w := 0;
    h := 0;
    Button.GetPreferredSize(w, h);
    // Long translations wrap to a second row in a narrow panel
    if (x > 0) and (x + w > AWidth) then begin
      x := 0;
      Inc(Result, RowHeight + Gap);
    end;
    Button.SetBounds(x, Result, w, h);
    Inc(x, w + Gap);
    RowHeight := Max(RowHeight, h);
  end;
  Inc(Result, RowHeight);

  if FLabelBadge.Visible then begin
    h := WrappedTextHeight(FLabelBadge, AWidth);
    FLabelBadge.SetBounds(0, Result + Gap, AWidth, h);
    Inc(Result, Gap + h);
  end;
end;

procedure TAiSqlCard.InsertClick(Sender: TObject);
begin
  if Assigned(FOnPutSql) then
    FOnPutSql(FSql, False);
end;

procedure TAiSqlCard.ReplaceClick(Sender: TObject);
begin
  if Assigned(FOnPutSql) then
    FOnPutSql(FSql, True);
end;

procedure TAiSqlCard.CopyClick(Sender: TObject);
begin
  Clipboard.AsText := FSql;
end;

end.
