unit WebSocket4D.Client.StalledServer;

interface

uses
  System.SysUtils,
  System.SyncObjs,
  IdIOHandler,
  WebSocket4D.Client.TestServer;

type
  /// Answers the opening handshake and then never reads again. With SendPings it keeps sending
  /// Ping frames, so the client's reader thread has Pong frames to write; without, it stays silent.
  /// FirstFrames goes out once, before that.
  TWsStalledServer = class(TWsTestServer)
  private
    FStopped: TEvent;
    FSendPings: Boolean;
    FFirstFrames: TBytes;

  protected
    procedure ServeFrames(const IO: TIdIOHandler); override;

  public
    procedure AfterConstruction; override;
    destructor Destroy; override;

    procedure Stop; override;

    property SendPings: Boolean read FSendPings write FSendPings;
    property FirstFrames: TBytes read FFirstFrames write FFirstFrames;
  end;

implementation

uses
  IdGlobal;

const
  PingHeader     = $89;
  PingPayloadLen = 125;
  PingFrameLen   = 2 + PingPayloadLen;
  NoPauseMs      = 0;
  SilenceMs      = 20;

{ TWsStalledServer }

procedure TWsStalledServer.AfterConstruction;
begin
  inherited;
  FStopped := TEvent.Create(nil, True, False, '');
end;

destructor TWsStalledServer.Destroy;
begin
  inherited;
  FStopped.Free;
end;

procedure TWsStalledServer.Stop;
begin
  // Indy waits for ServeFrames to return, and nothing else ends a connection that never reads.
  // The event is missing when a constructor raised.
  if Assigned(FStopped) then
  begin
    FStopped.SetEvent;
  end;
  inherited;
end;

procedure TWsStalledServer.ServeFrames(const IO: TIdIOHandler);
begin
  const HasFirstFrames = (Length(FFirstFrames) > 0);
  if HasFirstFrames then
  begin
    const Frames = RawToBytes(FFirstFrames[0], Length(FFirstFrames));
    IO.Write(Frames);
  end;

  var Ping: TIdBytes;
  SetLength(Ping, PingFrameLen);
  Ping[0] := PingHeader;
  Ping[1] := PingPayloadLen;

  var PauseMs := SilenceMs;
  if FSendPings then
  begin
    PauseMs := NoPauseMs;
  end;

  while FStopped.WaitFor(PauseMs) = TWaitResult.wrTimeout do
  begin
    if FSendPings then
    begin
      IO.Write(Ping);
    end;
  end;
end;

end.
