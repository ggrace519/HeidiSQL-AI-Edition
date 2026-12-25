unit ai.panel;

// The AI assistant panel on the right side of the main window: a status line, the conversation
// of the active query tab, what is sent along from the query editor, and the prompt box. A passive
// view: it shows what the controller gives it and reports clicks through events. Created in code,
// so main.lfm stays untouched.

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, Controls, StdCtrls, ExtCtrls, Forms, Graphics, LCLType,
  SynEditHighlighter, ai.conversation, ai.sqlcard, ai.chatview;

type
  TAiSendEvent = procedure(const Text: String) of object;

  TAiPanel = class(TPanel)
  private
    FLabelStatus: TLabel;
    FChat: TAiChatView;
    FBarError: TPanel;
    FLabelError: TLabel;
    FBtnFixError: TButton;
    FLabelEditorSql: TLabel;
    FMemoPrompt: TMemo;
    FBtnSend, FBtnCancel, FBtnClear, FBtnContext: TButton;
    FContextSent: String;
    FCanSend: Boolean;
    FOnSend: TAiSendEvent;
    FOnCancel: TNotifyEvent;
    FOnClear: TNotifyEvent;
    FOnPutSql: TAiPutSqlEvent;
    FOnFixError: TNotifyEvent;
    function S(Value: Integer): Integer;
    function NewButton(AParent: TWinControl; const ACaption: String; Handler: TNotifyEvent): TButton;
    procedure SendClick(Sender: TObject);
    procedure CancelClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure ChatPutSql(const Sql: String; ReplaceAll: Boolean);
    procedure ShowContext(const Text: String);
    procedure FixErrorClick(Sender: TObject);
    procedure ContextClick(Sender: TObject);
    procedure PromptKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
  public
    constructor Create(AOwner: TComponent); override;
    procedure SetStatus(const Text: String; IsProblem: Boolean);
    // What is sent along from the query editor; '' for nothing
    procedure SetEditorNote(const Text: String; IsProblem: Boolean);
    // Colors the SQL in answers like the query editor does
    procedure SetSqlHighlighter(Highlighter: TSynCustomHighlighter);
    // False disables sending, e.g. while no database is selected
    property CanSend: Boolean read FCanSend write FCanSend;
    // Shows a conversation; nil clears the view. Busy disables sending and enables Cancel.
    procedure ShowConversation(Conversation: TAiConversation; Busy: Boolean);
    // Offers "Fix error" for the active tab's last failed query; '' hides it
    procedure ShowQueryError(const Message: String);
    procedure FocusPrompt;
    procedure ClearPrompt;
    function PromptText: String;
    property OnSend: TAiSendEvent read FOnSend write FOnSend;
    property OnCancel: TNotifyEvent read FOnCancel write FOnCancel;
    property OnClear: TNotifyEvent read FOnClear write FOnClear;
    property OnPutSql: TAiPutSqlEvent read FOnPutSql write FOnPutSql;
    property OnFixError: TNotifyEvent read FOnFixError write FOnFixError;
  end;

implementation

uses
  ButtonPanel, apphelpers, ai.text;

function TAiPanel.S(Value: Integer): Integer;
begin
  Result := Scale96ToForm(Value);
end;

function TAiPanel.NewButton(AParent: TWinControl; const ACaption: String; Handler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := AParent;
  Result.Caption := ACaption;
  Result.AutoSize := True;
  // Left-aligned controls are ordered by Left; place each new button after the existing ones
  Result.Left := AParent.ControlCount * 1000;
  Result.Align := alLeft;
  Result.BorderSpacing.Right := S(4);
  Result.OnClick := Handler;
end;

constructor TAiPanel.Create(AOwner: TComponent);
var
  Bottom, PromptButtons: TPanel;
begin
  inherited;
  BevelOuter := bvNone;
  Caption := '';
  // Scale96ToForm needs a parent form; sizes are applied after the panel is placed on one
  if AOwner is TCustomForm then
    Self.Parent := TWinControl(AOwner);

  FLabelStatus := TLabel.Create(Self);
  FLabelStatus.Parent := Self;
  FLabelStatus.Align := alTop;
  FLabelStatus.WordWrap := True;
  FLabelStatus.AutoSize := True;
  FLabelStatus.BorderSpacing.Around := S(4);

  // Bottom: failed query, note about the editor's SQL, prompt and its buttons
  Bottom := TPanel.Create(Self);
  Bottom.Parent := Self;
  Bottom.BevelOuter := bvNone;
  Bottom.Align := alBottom;
  Bottom.AutoSize := True;

  // Shown while the active tab's last query failed
  FBarError := TPanel.Create(Self);
  FBarError.Parent := Bottom;
  FBarError.BevelOuter := bvNone;
  FBarError.Align := alTop;
  FBarError.AutoSize := True;
  FBarError.BorderSpacing.Around := S(4);
  FBtnFixError := NewButton(FBarError, _('Fix error'), FixErrorClick);
  FBtnFixError.Hint := _('Ask the AI provider to correct the failed query. The fix is not executed.');
  FLabelError := TLabel.Create(Self);
  FLabelError.Parent := FBarError;
  FLabelError.Align := alClient;
  FLabelError.WordWrap := True;
  FLabelError.Layout := tlCenter;
  FLabelError.Font.Color := clRed;
  FBarError.Visible := False;

  FLabelEditorSql := TLabel.Create(Self);
  FLabelEditorSql.Parent := Bottom;
  FLabelEditorSql.Align := alTop;
  FLabelEditorSql.WordWrap := True;
  FLabelEditorSql.BorderSpacing.Left := S(4);
  FLabelEditorSql.BorderSpacing.Right := S(4);
  FLabelEditorSql.Top := FBarError.Top + FBarError.Height + 1;

  FMemoPrompt := TMemo.Create(Self);
  FMemoPrompt.Parent := Bottom;
  FMemoPrompt.Align := alTop;
  FMemoPrompt.Height := S(80);
  FMemoPrompt.WordWrap := True;
  FMemoPrompt.ScrollBars := ssAutoVertical;
  FMemoPrompt.BorderSpacing.Around := S(4);
  FMemoPrompt.TextHint := _('Describe the query you need, e.g. "Customers without orders in 2024"');
  FMemoPrompt.OnKeyDown := PromptKeyDown;
  FMemoPrompt.Top := FLabelEditorSql.Top + FLabelEditorSql.Height + 1;

  PromptButtons := TPanel.Create(Self);
  PromptButtons.Parent := Bottom;
  PromptButtons.BevelOuter := bvNone;
  PromptButtons.Align := alTop;
  PromptButtons.AutoSize := True;
  PromptButtons.BorderSpacing.Around := S(4);
  PromptButtons.Top := FMemoPrompt.Top + FMemoPrompt.Height + 1;
  FBtnSend := NewButton(PromptButtons, _('Send'), SendClick);
  FBtnSend.Hint := _('Send the message to the AI provider (Enter). Shift+Enter starts a new line.');
  FBtnCancel := NewButton(PromptButtons, _('Cancel'), CancelClick);
  FBtnClear := NewButton(PromptButtons, _('Clear'), ClearClick);
  FBtnClear.Hint := _('Start a new conversation in this query tab');
  FBtnClear.Align := alRight;
  FBtnClear.BorderSpacing.Right := 0;
  FBtnContext := NewButton(PromptButtons, _('Context sent...'), ContextClick);
  FBtnContext.Hint := _('Show exactly what was sent to the AI provider with the last question');
  FBtnContext.Align := alRight;

  FChat := TAiChatView.Create(Self);
  FChat.Parent := Self;
  FChat.Align := alClient;
  FChat.BorderSpacing.Left := S(4);
  FChat.BorderSpacing.Right := S(4);
  FChat.OnPutSql := ChatPutSql;
  FChat.OnShowContext := ShowContext;

  ShowHint := True;
  ShowConversation(nil, False);
end;

procedure TAiPanel.SetStatus(const Text: String; IsProblem: Boolean);
begin
  FLabelStatus.Caption := Text;
  if IsProblem then
    FLabelStatus.Font.Color := clRed
  else
    FLabelStatus.Font.Color := clDefault;
end;

procedure TAiPanel.SetEditorNote(const Text: String; IsProblem: Boolean);
begin
  FLabelEditorSql.Caption := Text;
  // A control shown again is laid out by its old Top, so keep it above the prompt box
  if not FLabelEditorSql.Visible then
    FLabelEditorSql.Top := FMemoPrompt.Top - 1;
  FLabelEditorSql.Visible := Text <> '';
  if IsProblem then
    FLabelEditorSql.Font.Color := clRed
  else
    FLabelEditorSql.Font.Color := clGrayText;
end;

procedure TAiPanel.SetSqlHighlighter(Highlighter: TSynCustomHighlighter);
begin
  FChat.SqlHighlighter := Highlighter;
end;

procedure TAiPanel.ShowConversation(Conversation: TAiConversation; Busy: Boolean);
var
  HasTurns: Boolean;
begin
  FChat.ShowConversation(Conversation);
  HasTurns := Assigned(Conversation) and (Conversation.Count > 0);
  if HasTurns then
    FContextSent := Conversation[Conversation.Count-1].ContextSent
  else
    FContextSent := '';
  FBtnContext.Enabled := FContextSent <> '';
  FBtnSend.Enabled := FCanSend and (not Busy);
  FBtnCancel.Enabled := Busy;
  FBtnClear.Enabled := (not Busy) and HasTurns;
end;

procedure TAiPanel.FocusPrompt;
begin
  if FMemoPrompt.CanFocus then
    FMemoPrompt.SetFocus;
end;

procedure TAiPanel.ClearPrompt;
begin
  FMemoPrompt.Clear;
end;

function TAiPanel.PromptText: String;
begin
  Result := Trim(FMemoPrompt.Text);
end;

procedure TAiPanel.SendClick(Sender: TObject);
begin
  if Assigned(FOnSend) and FBtnSend.Enabled then
    FOnSend(PromptText);
end;

procedure TAiPanel.CancelClick(Sender: TObject);
begin
  if Assigned(FOnCancel) then
    FOnCancel(Self);
end;

procedure TAiPanel.ClearClick(Sender: TObject);
begin
  if Assigned(FOnClear) then
    FOnClear(Self);
end;

procedure TAiPanel.ChatPutSql(const Sql: String; ReplaceAll: Boolean);
begin
  if Assigned(FOnPutSql) then
    FOnPutSql(Sql, ReplaceAll);
end;

procedure TAiPanel.FixErrorClick(Sender: TObject);
begin
  if Assigned(FOnFixError) then
    FOnFixError(Self);
end;

procedure TAiPanel.ShowQueryError(const Message: String);
begin
  FLabelError.Caption := f_('Last query failed: %s', [Utf8Truncate(Trim(Message), 200)]);
  FBarError.Visible := Message <> '';
  // Disabled while a request runs, like the other ask buttons
  FBtnFixError.Enabled := not FBtnCancel.Enabled;
end;

procedure TAiPanel.ContextClick(Sender: TObject);
begin
  if FContextSent <> '' then
    ShowContext(FContextSent);
end;

procedure TAiPanel.ShowContext(const Text: String);
var
  Dialog: TForm;
  Memo: TMemo;
  Buttons: TButtonPanel;
begin
  Dialog := TForm.CreateNew(nil);
  try
    Dialog.Caption := _('Context sent to the AI provider');
    Dialog.Position := poMainFormCenter;
    Dialog.Width := Dialog.Scale96ToForm(700);
    Dialog.Height := Dialog.Scale96ToForm(500);
    Buttons := TButtonPanel.Create(Dialog);
    Buttons.Parent := Dialog;
    Buttons.ShowButtons := [pbClose];
    Memo := TMemo.Create(Dialog);
    Memo.Parent := Dialog;
    Memo.Align := alClient;
    Memo.ReadOnly := True;
    Memo.ScrollBars := ssAutoBoth;
    Memo.Font.Name := AppSettings.ReadString(asFontName);
    Memo.Text := Text;
    Dialog.ShowModal;
  finally
    Dialog.Free;
  end;
end;

procedure TAiPanel.PromptKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  // Enter and Ctrl+Enter send, Shift+Enter starts a new line
  if (Key = VK_RETURN) and not (ssShift in Shift) then begin
    Key := 0;
    SendClick(Sender);
  end;
end;

end.
