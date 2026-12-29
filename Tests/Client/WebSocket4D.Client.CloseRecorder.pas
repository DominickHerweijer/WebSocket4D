unit WebSocket4D.Client.CloseRecorder;

interface

uses
  System.SyncObjs,
  WebSocket4D.Client;

type
  /// Keeps what a client's OnClose reports. Free it after the client: the handler may still run
  /// while the client is being freed.
  TWsCloseRecorder = class
  private
    FClosed: TEvent;
    FCode: Word;
    FReason: string;
    FWasClean: Boolean;

    procedure HandleClose(const Code: Word; const Reason: string; const WasClean: Boolean);

  public
    constructor Create;
    destructor Destroy; override;

    procedure Attach(const Client: TWebSocketClient);
    function WaitForClose(const TimeoutMs: Cardinal): Boolean;

    property Code: Word read FCode;
    property Reason: string read FReason;
    property WasClean: Boolean read FWasClean;
  end;

implementation

{ TWsCloseRecorder }

constructor TWsCloseRecorder.Create;
begin
  inherited Create;
  FClosed := TEvent.Create(nil, True, False, '');
end;

destructor TWsCloseRecorder.Destroy;
begin
  FClosed.Free;
  inherited;
end;

procedure TWsCloseRecorder.Attach(const Client: TWebSocketClient);
begin
  Client.OnClose := HandleClose;
end;

procedure TWsCloseRecorder.HandleClose(const Code: Word; const Reason: string; const WasClean: Boolean);
begin
  FCode     := Code;
  FReason   := Reason;
  FWasClean := WasClean;
  FClosed.SetEvent;
end;

function TWsCloseRecorder.WaitForClose(const TimeoutMs: Cardinal): Boolean;
begin
  const WaitResult = FClosed.WaitFor(TimeoutMs);
  Result := (WaitResult = TWaitResult.wrSignaled);
end;

end.
