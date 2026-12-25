unit ai.chatview;

// The scrolling conversation in the assistant panel: one TAiTurnView per turn, oldest on top.
// Follows a streaming answer while the user is at the end, and stays put when they scrolled up.

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, Types, Controls, Forms, Menus, SynEditHighlighter,
  ai.conversation, ai.sqlcard, ai.turnview;

type
  TAiShowTextEvent = procedure(const Text: String) of object;

  TAiChatView = class(TScrollBox)
  private
    FTurns: array of TAiTurnView;
    FMenu: TPopupMenu;
    FItemContext: TMenuItem;
    // Texts of the right-clicked message, taken when the menu opens: a streaming answer can free
    // the clicked control while the menu is open
    FMenuMessage, FMenuContext: String;
    FArranging: Boolean;
    FHighlighter: TSynCustomHighlighter;
    FOnPutSql: TAiPutSqlEvent;
    FOnShowContext: TAiShowTextEvent;
    procedure MenuPopup(Sender: TObject);
    procedure CopyMessageClick(Sender: TObject);
    procedure ContextClick(Sender: TObject);
    procedure CardWheel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint; var Handled: Boolean);
    procedure CardPutSql(const Sql: String; ReplaceAll: Boolean);
    function AtEnd: Boolean;
    procedure ScrollToEnd;
    procedure Arrange;
    procedure RemoveFrom(Index: Integer);
  protected
    procedure DoOnResize; override;
  public
    constructor Create(AOwner: TComponent); override;
    // Shows a conversation; nil clears the view
    procedure ShowConversation(Conversation: TAiConversation);
    property SqlHighlighter: TSynCustomHighlighter read FHighlighter write FHighlighter;
    property OnPutSql: TAiPutSqlEvent read FOnPutSql write FOnPutSql;
    property OnShowContext: TAiShowTextEvent read FOnShowContext write FOnShowContext;
  end;

implementation

uses
  Math, Clipbrd, apphelpers;

constructor TAiChatView.Create(AOwner: TComponent);
var
  Item: TMenuItem;
begin
  inherited;
  // The scroll range is set in Arrange: with AutoScroll it is only updated later, too late for
  // scrolling to a message that was just added
  AutoScroll := False;
  HorzScrollBar.Visible := False;
  VertScrollBar.Tracking := True;
  FMenu := TPopupMenu.Create(Self);
  FMenu.OnPopup := MenuPopup;
  Item := TMenuItem.Create(FMenu);
  Item.Caption := _('Copy message');
  Item.OnClick := CopyMessageClick;
  FMenu.Items.Add(Item);
  FItemContext := TMenuItem.Create(FMenu);
  FItemContext.Caption := _('Context sent...');
  FItemContext.OnClick := ContextClick;
  FMenu.Items.Add(FItemContext);
end;

procedure TAiChatView.MenuPopup(Sender: TObject);
var
  Clicked, Control: TControl;
begin
  FMenuMessage := '';
  FMenuContext := '';
  Clicked := nil;
  if FMenu.PopupComponent is TControl then
    Clicked := TControl(FMenu.PopupComponent);
  Control := Clicked;
  while Assigned(Control) and not (Control is TAiTurnView) do
    Control := Control.Parent;
  if Assigned(Control) then begin
    FMenuMessage := TAiTurnView(Control).MessageText(Clicked);
    FMenuContext := TAiTurnView(Control).Turn.ContextSent;
  end;
  FItemContext.Enabled := FMenuContext <> '';
end;

procedure TAiChatView.CopyMessageClick(Sender: TObject);
begin
  if FMenuMessage <> '' then
    Clipboard.AsText := FMenuMessage;
end;

procedure TAiChatView.ContextClick(Sender: TObject);
begin
  if Assigned(FOnShowContext) then
    FOnShowContext(FMenuContext);
end;

procedure TAiChatView.CardWheel(Sender: TObject; Shift: TShiftState; WheelDelta: Integer;
  MousePos: TPoint; var Handled: Boolean);
begin
  // SQL cards show all their lines, so the wheel always scrolls the conversation
  VertScrollBar.Position := VertScrollBar.Position - WheelDelta * Scale96ToForm(60) div 120;
  Handled := True;
end;

procedure TAiChatView.CardPutSql(const Sql: String; ReplaceAll: Boolean);
begin
  if Assigned(FOnPutSql) then
    FOnPutSql(Sql, ReplaceAll);
end;

function TAiChatView.AtEnd: Boolean;
begin
  Result := VertScrollBar.Position >= VertScrollBar.Range - ClientHeight - Scale96ToForm(24);
end;

procedure TAiChatView.ScrollToEnd;
begin
  VertScrollBar.Position := Max(0, VertScrollBar.Range - ClientHeight);
end;

procedure TAiChatView.RemoveFrom(Index: Integer);
var
  i: Integer;
begin
  for i:=High(FTurns) downto Index do
    FTurns[i].Free;
  SetLength(FTurns, Min(Index, Length(FTurns)));
end;

procedure TAiChatView.ShowConversation(Conversation: TAiConversation);
var
  i, Count: Integer;
  Follow: Boolean;
begin
  Count := 0;
  if Assigned(Conversation) then
    Count := Conversation.Count;
  Follow := AtEnd;
  // Views of the same turns are updated in place; from the first other turn on they are rebuilt
  i := 0;
  while (i < Length(FTurns)) and (i < Count) and (FTurns[i].Turn.Id = Conversation[i].Id)
    and (FTurns[i].Tag = PtrInt(Conversation)) do
    Inc(i);
  DisableAutoSizing{$IFDEF DebugDisableAutoSizing}('TAiChatView'){$ENDIF};
  try
    RemoveFrom(i);
    for i:=0 to Count-1 do begin
      if i > High(FTurns) then begin
        SetLength(FTurns, i + 1);
        FTurns[i] := TAiTurnView.Create(Self, Self, FHighlighter, FMenu);
        FTurns[i].OnPutSql := CardPutSql;
        FTurns[i].OnWheel := CardWheel;
        // Turn ids are only unique within their conversation
        FTurns[i].Tag := PtrInt(Conversation);
        Follow := True;
      end;
      FTurns[i].ShowTurn(Conversation[i]);
    end;
  finally
    EnableAutoSizing{$IFDEF DebugDisableAutoSizing}('TAiChatView'){$ENDIF};
  end;
  Arrange;
  if Follow then
    ScrollToEnd;
end;

procedure TAiChatView.Arrange;
var
  View: TAiTurnView;
  Margin, y, w, h, Pass: Integer;
begin
  if FArranging or not HandleAllocated then
    Exit;
  FArranging := True;
  // A word-wrapped TLabel starts a layout pass in the middle of SetBounds when its width changes,
  // which moves it back to its previous Top. Locked, the pass runs after all positions are set.
  DisableAutoSizing{$IFDEF DebugDisableAutoSizing}('TAiChatView.Arrange'){$ENDIF};
  try
    Margin := Scale96ToForm(4);
    // The scrollbar appearing or going away changes the width once more
    for Pass:=1 to 2 do begin
      w := ClientWidth;
      y := Margin;
      for View in FTurns do begin
        h := View.Arrange(Max(w - 2 * Margin, Scale96ToForm(80)));
        View.SetBounds(Margin, y, Max(w - 2 * Margin, Scale96ToForm(80)), h);
        Inc(y, h + Margin);
      end;
      VertScrollBar.Range := y;
      if ClientWidth = w then
        Break;
    end;
  finally
    EnableAutoSizing{$IFDEF DebugDisableAutoSizing}('TAiChatView.Arrange'){$ENDIF};
    FArranging := False;
  end;
end;

procedure TAiChatView.DoOnResize;
var
  Follow: Boolean;
begin
  Follow := AtEnd;
  inherited;
  Arrange;
  if Follow then
    ScrollToEnd;
end;

end.
