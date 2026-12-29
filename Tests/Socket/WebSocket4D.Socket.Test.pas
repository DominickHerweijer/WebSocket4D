unit WebSocket4D.Socket.Test;

interface

uses
  System.SyncObjs,
  DUnitX.TestFramework,
  IdContext,
  IdTCPClient,
  IdTCPServer,
  WebSocket4D.Socket;

type
  /// Runs against the socket of the platform under test (Winsock or Linux), over a
  /// loopback connection to an Indy server.
  [TestFixture]
  TWsPlatformSocketTests = class
  private type
    TSendOutcome = record
      HasFailed: Boolean;
      HasTimedOut: Boolean;
      LastSendMs: Int64;
    end;

  private
    FServer: TIdTCPServer;
    FClient: TIdTCPClient;
    FSocket: IWsSocket;
    FGreeting: string;
    FClosesAtOnce: Boolean;
    FNeverReads: Boolean;
    FStopped: TEvent;

    class function SendUntilFailed(const Socket: IWsSocket): TSendOutcome; static;
    procedure ServeConnection(AContext: TIdContext);
    procedure ConnectSocket;

  public
    [Setup]
    procedure Setup;
    [TearDown]
    procedure TearDown;

    [Test]
    procedure Wait_NoData_TimesOut;

    [Test]
    procedure Receive_PeerSentData_ReturnsIt;

    [Test]
    procedure Receive_PeerClosed_ReturnsEndOfStream;

    [Test]
    procedure Send_PeerClosed_FailsWithoutEndingProcess;

    [Test]
    procedure Send_PeerStopsReading_FailsAfterSendTimeout;

    [Test]
    procedure Shutdown_FromOtherThread_WakesReceive;

    [Test]
    procedure Shutdown_FromOtherThread_WakesSend;

    [Test]
    procedure Setup_TuningCalls_Succeed;
  end;

implementation

uses
  System.SysUtils,
  System.Classes,
  System.Diagnostics,
  IdGlobal,
  WebSocket4D.Defaults;

const
  LocalHost       = '127.0.0.1';
  AnyPort         = 0;
  TimeoutMs       = 5000;
  ShortWaitMs     = 50;
  IdleWaitMs      = 10;
  SendAttempts    = 200;
  ReceiveBufferKb = 64 * 1024;
  Greeting        = 'hello';
  ChunkSize       = 4096;
  NotSentMessage  = 'A send to a closed connection must fail within %d attempts';
  NotWokenMessage = 'Shutdown must wake a Receive blocked on another thread';
  SendTimeoutMs   = 300;
  FillAttempts    = 100000;
  NotFullMessage  = 'A peer that stops reading must make Send fail within %d attempts';
  EarlyMessage    = 'Send failed after %d ms, before the send timeout of %d ms';
  SendNotWoken    = 'Shutdown must wake a Send blocked on another thread';

{ TWsPlatformSocketTests }

class function TWsPlatformSocketTests.SendUntilFailed(const Socket: IWsSocket): TSendOutcome;
begin
  var Buffer: TBytes;
  SetLength(Buffer, ChunkSize);
  var Attempt := 0;
  Result := Default(TSendOutcome);
  while not Result.HasFailed and (Attempt < FillAttempts) do
  begin
    Inc(Attempt);
    const LastSend = TStopwatch.StartNew;
    const Sent = Socket.Send(@Buffer[0], Length(Buffer));
    Result.HasFailed   := (Sent = TWsSocketResult.Failed);
    Result.HasTimedOut := (Result.HasFailed and Socket.HasSendTimedOut);
    Result.LastSendMs  := LastSend.ElapsedMilliseconds;
  end;
end;

procedure TWsPlatformSocketTests.Setup;
begin
  // The tests share one fixture instance, so each starts from a server that stays connected.
  FGreeting     := '';
  FClosesAtOnce := False;
  FNeverReads   := False;
  FStopped      := TEvent.Create(nil, True, False, '');
end;

procedure TWsPlatformSocketTests.ServeConnection(AContext: TIdContext);
begin
  const Connection = AContext.Connection;
  if FNeverReads then
  begin
    // Indy reads from the socket whenever this handler returns, so it stays here.
    FStopped.WaitFor(INFINITE);
    Exit;
  end;
  if not FGreeting.IsEmpty then
  begin
    Connection.IOHandler.Write(FGreeting, IndyTextEncoding_UTF8);
    FGreeting := '';
  end;
  if FClosesAtOnce then
  begin
    Connection.Disconnect;
    Exit;
  end;
  Connection.IOHandler.CheckForDataOnSource(IdleWaitMs);
end;

procedure TWsPlatformSocketTests.ConnectSocket;
begin
  FServer := TIdTCPServer.Create(nil);
  const Binding = FServer.Bindings.Add;
  Binding.IP        := LocalHost;
  Binding.Port      := AnyPort;
  FServer.OnExecute := ServeConnection;
  FServer.Active    := True;

  FClient := TIdTCPClient.Create(nil);
  FClient.Host           := LocalHost;
  FClient.Port           := Binding.Port;
  FClient.ConnectTimeout := TimeoutMs;
  FClient.Connect;

  const Handle = TWsSocketHandle(FClient.Socket.Binding.Handle);
  const Factory = TWsDefaults.Platform;
  FSocket := Factory.Wrap(Handle);
end;

procedure TWsPlatformSocketTests.TearDown;
begin
  FSocket := nil;
  if Assigned(FClient) then
  begin
    FClient.Disconnect;
  end;
  FreeAndNil(FClient);
  FStopped.SetEvent;
  if Assigned(FServer) then
  begin
    FServer.Active := False;
  end;
  FreeAndNil(FServer);
  FreeAndNil(FStopped);
end;

procedure TWsPlatformSocketTests.Wait_NoData_TimesOut;
begin
  ConnectSocket;

  const Ready = FSocket.Wait(TWsSocketDirection.Read, ShortWaitMs);

  Assert.AreEqual(TWsSocketResult.TimedOut, Ready);
end;

procedure TWsPlatformSocketTests.Receive_PeerSentData_ReturnsIt;
begin
  FGreeting := Greeting;
  ConnectSocket;

  const Ready = FSocket.Wait(TWsSocketDirection.Read, TimeoutMs);
  var Buffer: TBytes;
  SetLength(Buffer, ChunkSize);
  const Count = FSocket.Receive(@Buffer[0], Length(Buffer));

  Assert.AreEqual(TWsSocketResult.Ready, Ready);
  Assert.AreEqual(Greeting, TEncoding.UTF8.GetString(Buffer, 0, Count));
end;

procedure TWsPlatformSocketTests.Receive_PeerClosed_ReturnsEndOfStream;
begin
  FClosesAtOnce := True;
  ConnectSocket;

  FSocket.Wait(TWsSocketDirection.Read, TimeoutMs);
  var Buffer: TBytes;
  SetLength(Buffer, ChunkSize);
  const Count = FSocket.Receive(@Buffer[0], Length(Buffer));

  Assert.AreEqual(0, Count);
end;

procedure TWsPlatformSocketTests.Send_PeerClosed_FailsWithoutEndingProcess;
begin
  FClosesAtOnce := True;
  ConnectSocket;
  FSocket.Wait(TWsSocketDirection.Read, TimeoutMs);

  // The first sends may still succeed; once the peer answers with a reset, a send
  // fails. On POSIX without MSG_NOSIGNAL that send would end the test process.
  var Buffer: TBytes;
  SetLength(Buffer, ChunkSize);
  var Attempt := 0;
  var HasFailed := False;
  while not HasFailed and (Attempt < SendAttempts) do
  begin
    Inc(Attempt);
    HasFailed := (FSocket.Send(@Buffer[0], Length(Buffer)) = TWsSocketResult.Failed);
    if not HasFailed then
    begin
      TThread.Sleep(IdleWaitMs);
    end;
  end;

  const HasTimedOut = FSocket.HasSendTimedOut;

  Assert.IsTrue(HasFailed, Format(NotSentMessage, [SendAttempts]));
  Assert.IsFalse(HasTimedOut);
end;

procedure TWsPlatformSocketTests.Send_PeerStopsReading_FailsAfterSendTimeout;
begin
  FNeverReads := True;
  ConnectSocket;
  const TimeoutResult = FSocket.SetSendTimeout(SendTimeoutMs);

  // Every send before the last returns at once; the last waits for the whole timeout.
  const Outcome = SendUntilFailed(FSocket);

  Assert.AreNotEqual(TWsSocketResult.Failed, TimeoutResult);
  Assert.IsTrue(Outcome.HasFailed, Format(NotFullMessage, [FillAttempts]));
  Assert.IsTrue(Outcome.HasTimedOut);
  Assert.IsTrue(Outcome.LastSendMs >= SendTimeoutMs - ShortWaitMs, Format(EarlyMessage, [Outcome.LastSendMs, SendTimeoutMs]));
end;

procedure TWsPlatformSocketTests.Shutdown_FromOtherThread_WakesReceive;
begin
  // A peer that answers the shutdown by closing its side would wake the Receive by itself.
  FNeverReads := True;
  ConnectSocket;
  const Socket = FSocket;
  const Woken = TEvent.Create(nil, True, False, '');
  const Reader = TThread.CreateAnonymousThread(
    procedure
    begin
      var Buffer: TBytes;
      SetLength(Buffer, ChunkSize);
      Socket.Receive(@Buffer[0], Length(Buffer));
      Woken.SetEvent;
    end);
  Reader.Start;
  TThread.Sleep(ShortWaitMs);

  Socket.Shutdown;

  const WaitResult = Woken.WaitFor(TimeoutMs);
  // A reader that never woke still holds the event, so it is freed only on success.
  if WaitResult = TWaitResult.wrSignaled then
  begin
    Woken.Free;
  end;
  Assert.AreEqual<TWaitResult>(TWaitResult.wrSignaled, WaitResult, NotWokenMessage);
end;

procedure TWsPlatformSocketTests.Shutdown_FromOtherThread_WakesSend;
begin
  FNeverReads := True;
  ConnectSocket;
  const Socket = FSocket;
  const Woken = TEvent.Create(nil, True, False, '');
  var Outcome := Default(TSendOutcome);
  const Writer = TThread.CreateAnonymousThread(
    procedure
    begin
      Outcome := SendUntilFailed(Socket);
      Woken.SetEvent;
    end);
  Writer.Start;
  TThread.Sleep(SendTimeoutMs);

  Socket.Shutdown;

  const WaitResult = Woken.WaitFor(TimeoutMs);
  // A writer that never woke still holds the event, so it is freed only on success.
  const HasWoken = (WaitResult = TWaitResult.wrSignaled);
  if HasWoken then
  begin
    Woken.Free;
  end;
  Assert.AreEqual<TWaitResult>(TWaitResult.wrSignaled, WaitResult, SendNotWoken);
  Assert.IsTrue(Outcome.HasFailed);
  Assert.IsFalse(Outcome.HasTimedOut);
end;

procedure TWsPlatformSocketTests.Setup_TuningCalls_Succeed;
begin
  ConnectSocket;

  const NoDelayResult = FSocket.SetNoDelay;
  const BufferResult = FSocket.SetReceiveBufferSize(ReceiveBufferKb);
  const NonBlockingResult = FSocket.SetNonBlocking;
  FSocket.PrepareThread;

  Assert.AreNotEqual(TWsSocketResult.Failed, NoDelayResult);
  Assert.AreNotEqual(TWsSocketResult.Failed, BufferResult);
  Assert.AreNotEqual(TWsSocketResult.Failed, NonBlockingResult);
end;

end.
