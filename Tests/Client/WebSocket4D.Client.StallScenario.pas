unit WebSocket4D.Client.StallScenario;

interface

uses
  System.SysUtils,
  WebSocket4D.Client,
  WebSocket4D.Client.StalledServer;

type
  /// What a client does against a server that stops reading. The fixtures pass the server, so
  /// the same scenario runs over ws and over wss with the TLS server of each platform.
  TWsStallScenario = class
  public const
    ShortTimeoutMs = 500;

  public
    /// A connected client with a CloseTimeout of ShortTimeoutMs; the caller frees it.
    class function CreateClient(const Server: TWsStalledServer; const SendTimeoutMs: Integer): TWebSocketClient; static;
    /// Runs Action on a new thread, and stops Server afterwards so a blocked Action fails.
    class function CompletesWithin(const Action: TProc; const TimeoutMs: Cardinal; const Server: TWsStalledServer): Boolean; static;
    class procedure SendUntilRefused(const Client: TWebSocketClient); static;

    class procedure AssertSendRaisesAfterSendTimeout(const Server: TWsStalledServer); static;
    class procedure AssertDestroyReturnsWithinCloseTimeout(const Server: TWsStalledServer); static;
  end;

implementation

uses
  System.Classes,
  System.SyncObjs,
  DUnitX.TestFramework,
  WebSocket4D.Types,
  WebSocket4D.Exceptions,
  WebSocket4D.Defaults;

const
  WaitMs        = 5000;
  SlackMs       = 1500;
  StallMs       = 1000;
  SendChunkSize = 256 * 1024;
  StalledText   = 'The peer accepted no data for %d ms while writing';
  StillSending  = 'SendBinary must give up after SendTimeout when the server stops reading';
  StillClosing  = 'The client must not wait behind a send the server does not take for longer than CloseTimeout';

{ TWsStallScenario }

class function TWsStallScenario.CreateClient(const Server: TWsStalledServer; const SendTimeoutMs: Integer): TWebSocketClient;
begin
  Result := TWsDefaults.CreateClient;
  try
    var Options := Result.TlsOptions;
    Options.VerifyPeer  := False;
    Result.TlsOptions   := Options;
    Result.SendTimeout  := SendTimeoutMs;
    Result.CloseTimeout := ShortTimeoutMs;
    Result.Connect(Server.Url);
  except
    Result.Free;
    raise;
  end;
end;

class function TWsStallScenario.CompletesWithin(const Action: TProc; const TimeoutMs: Cardinal; const Server: TWsStalledServer): Boolean;
begin
  const Completed = TEvent.Create(nil, True, False, '');
  const Worker = TThread.CreateAnonymousThread(
    procedure
    begin
      Action();
      Completed.SetEvent;
    end);
  Worker.FreeOnTerminate := False;
  Worker.Start;
  try
    const WaitResult = Completed.WaitFor(TimeoutMs);
    Result := (WaitResult = TWaitResult.wrSignaled);
  finally
    // An action that is still blocked on the server fails once the server closes the connection.
    Server.Stop;
    Worker.WaitFor;
    Worker.Free;
    Completed.Free;
  end;
end;

class procedure TWsStallScenario.SendUntilRefused(const Client: TWebSocketClient);
begin
  var Chunk: TBytes;
  SetLength(Chunk, SendChunkSize);
  while True do
  begin
    Client.SendBinary(Chunk);
  end;
end;

class procedure TWsStallScenario.AssertSendRaisesAfterSendTimeout(const Server: TWsStalledServer);
begin
  const Client = CreateClient(Server, ShortTimeoutMs);
  try
    var RaisedText := '';
    const HasGivenUp = CompletesWithin(
      procedure
      begin
        try
          SendUntilRefused(Client);
        except
          on E: EWebSocketTransportError do
            RaisedText := E.Message;
        end;
      end,
      WaitMs,
      Server);

    const ExpectedText = Format(StalledText, [ShortTimeoutMs]);
    Assert.IsTrue(HasGivenUp, StillSending);
    Assert.AreEqual(ExpectedText, RaisedText);
  finally
    Client.Free;
  end;
end;

class procedure TWsStallScenario.AssertDestroyReturnsWithinCloseTimeout(const Server: TWsStalledServer);
begin
  // The pings keep the reader thread sending Pong frames, which the server does not take.
  Server.SendPings := True;
  const Client = CreateClient(Server, WaitMs);
  TThread.Sleep(StallMs);

  const IsDestroyedInTime = CompletesWithin(
    procedure
    begin
      Client.Free;
    end,
    ShortTimeoutMs + SlackMs,
    Server);

  Assert.IsTrue(IsDestroyedInTime, StillClosing);
end;

end.
