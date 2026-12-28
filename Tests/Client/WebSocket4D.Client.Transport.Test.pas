unit WebSocket4D.Client.Transport.Test;

interface

uses
  System.SysUtils,
  DUnitX.TestFramework,
  IdContext,
  WebSocket4D.Client.Transport;

type
  [TestFixture]
  TWsTransportTests = class
  private
    FTransport: TWsTransport;

    FReceivedCount: Integer;
    FReceivedSum: Cardinal;

    procedure IdleUntilDisconnected(AContext: TIdContext);
    procedure ReceiveAfterPause(AContext: TIdContext);
    class function ByteSum(const Bytes: TBytes): Cardinal; static;

  public
    [Setup]
    procedure Setup;

    [TearDown]
    procedure TearDown;

    [Test]
    procedure Connect_PortRefused_RaisesTransportError;

    [Test]
    procedure Connect_PortRefused_KeepsIndyErrorAsInner;

    [Test]
    procedure Connect_Ipv6Loopback_Connects;

    [Test]
    procedure Connect_SessionWithoutSslHandler_RaisesBeforeNetwork;

    [Test]
    procedure Connect_InjectedSocketFactory_WrapsConnection;

    [Test]
    procedure Write_SlowReaderWithinSendTimeout_DeliversAll;
  end;

implementation

uses
  System.Classes,
  System.Diagnostics,
  IdException,
  IdGlobal,
  IdTCPServer,
  WebSocket4D.Exceptions,
  WebSocket4D.Tls.Factory,
  WebSocket4D.Tls.Types,
  WebSocket4D.Tls.DelayedFactory,
  WebSocket4D.Socket,
  WebSocket4D.Defaults,
  WebSocket4D.Socket.CountingFactory;

const
  LocalHost    = '127.0.0.1';
  Ipv6Loopback = '::1';
  AnyPort      = 0;
  IdleWaitMs   = 10;
  ClosedPort   = 1;
  TimeoutMs    = 5000;
  InnerMessage = 'The original Indy exception must stay reachable as InnerException';
  NoDelayMs    = 0;
  NoSslHandler = 'The TLS session must install a TIdSSLIOHandlerSocketBase on the client';
  PayloadSize  = 16 * 1024 * 1024;
  ReadPauseMs  = 300;
  ReadSliceLen = 256 * 1024;
  ReadSliceMs  = 20;
  SendLimitMs  = 1000;
  PollMs       = 10;

procedure TWsTransportTests.Setup;
begin
  FTransport := TWsTransport.Create(TWsDefaults.Platform);
end;

procedure TWsTransportTests.TearDown;
begin
  FTransport.Free;
end;

procedure TWsTransportTests.Connect_PortRefused_RaisesTransportError;
begin
  Assert.WillRaise(
    procedure
    begin
      FTransport.Connect(LocalHost, ClosedPort, TimeoutMs, nil);
    end,
    EWebSocketTransportError);
end;

procedure TWsTransportTests.Connect_PortRefused_KeepsIndyErrorAsInner;
begin
  var IsInnerIndyError := False;
  try
    FTransport.Connect(LocalHost, ClosedPort, TimeoutMs, nil);
  except
    on E: EWebSocketTransportError do
    begin
      IsInnerIndyError := (E.InnerException is EIdException);
    end;
  end;

  Assert.IsTrue(IsInnerIndyError, InnerMessage);
end;

procedure TWsTransportTests.IdleUntilDisconnected(AContext: TIdContext);
begin
  AContext.Connection.IOHandler.CheckForDataOnSource(IdleWaitMs);
end;

procedure TWsTransportTests.Connect_InjectedSocketFactory_WrapsConnection;
begin
  const Server = TIdTCPServer.Create(nil);
  const Counting = TWsCountingSocketFactory.Create;
  const Factory: IWsSocketFactory = Counting;
  const Transport = TWsTransport.Create(Factory);
  try
    const Binding = Server.Bindings.Add;
    Binding.IP       := LocalHost;
    Binding.Port     := AnyPort;
    Server.OnExecute := IdleUntilDisconnected;
    Server.Active    := True;

    Transport.Connect(LocalHost, Binding.Port, TimeoutMs, nil);
    Transport.Disconnect;

    Assert.AreEqual(1, Counting.WrapCount);
  finally
    Transport.Free;
    Server.Free;
  end;
end;

procedure TWsTransportTests.Connect_Ipv6Loopback_Connects;
begin
  const Server = TIdTCPServer.Create(nil);
  try
    const Binding = Server.Bindings.Add;
    Binding.IPVersion := Id_IPv6;
    Binding.IP        := Ipv6Loopback;
    Binding.Port      := AnyPort;
    Server.OnExecute  := IdleUntilDisconnected;
    Server.Active     := True;
    const Port = Binding.Port;

    Assert.WillNotRaise(
      procedure
      begin
        FTransport.Connect(Ipv6Loopback, Port, TimeoutMs, nil);
      end);

    FTransport.Disconnect;
  finally
    Server.Free;
  end;
end;

procedure TWsTransportTests.Connect_SessionWithoutSslHandler_RaisesBeforeNetwork;
begin
  const Factory: IWsTlsFactory = TWsDelayedTlsFactory.Create(nil, NoDelayMs, NoDelayMs);
  const Options = Default(TWsTlsOptions);
  const Session = Factory.CreateSession(Options);

  Assert.WillRaiseWithMessage(
    procedure
    begin
      FTransport.Connect(LocalHost, ClosedPort, TimeoutMs, Session);
    end,
    EWebSocketError,
    NoSslHandler);
end;

class function TWsTransportTests.ByteSum(const Bytes: TBytes): Cardinal;
begin
  Result := 0;
  for var Value in Bytes do
  begin
    Inc(Result, Value);
  end;
end;

procedure TWsTransportTests.ReceiveAfterPause(AContext: TIdContext);
begin
  const IO = AContext.Connection.IOHandler;
  TThread.Sleep(ReadPauseMs);
  while FReceivedCount < PayloadSize do
  begin
    var Slice: TIdBytes;
    IO.ReadBytes(Slice, ReadSliceLen, False);
    const SliceSum = ByteSum(TBytes(Slice));
    Inc(FReceivedSum, SliceSum);
    AtomicIncrement(FReceivedCount, Length(Slice));
    TThread.Sleep(ReadSliceMs);
  end;
  AContext.Connection.Disconnect;
end;

procedure TWsTransportTests.Write_SlowReaderWithinSendTimeout_DeliversAll;
begin
  // The reader needs longer than SendTimeoutMs for the whole payload, but never leaves a chunk
  // waiting that long.
  FReceivedCount := 0;
  FReceivedSum   := 0;
  var Payload: TBytes;
  SetLength(Payload, PayloadSize);
  for var Offset := 0 to High(Payload) do
  begin
    Payload[Offset] := Byte(Offset * 7);
  end;
  const Server = TIdTCPServer.Create(nil);
  try
    const Binding = Server.Bindings.Add;
    Binding.IP       := LocalHost;
    Binding.Port     := AnyPort;
    Server.OnExecute := ReceiveAfterPause;
    Server.Active    := True;
    FTransport.SendTimeoutMs := SendLimitMs;
    FTransport.Connect(LocalHost, Binding.Port, TimeoutMs, nil);

    FTransport.Write(PByte(Payload), Length(Payload));
    const Stopwatch = TStopwatch.StartNew;
    while (FReceivedCount < PayloadSize) and (Stopwatch.ElapsedMilliseconds < TimeoutMs) do
    begin
      TThread.Sleep(PollMs);
    end;

    const PayloadSum = ByteSum(Payload);
    Assert.AreEqual(PayloadSize, FReceivedCount);
    Assert.AreEqual(PayloadSum, FReceivedSum);
  finally
    Server.Free;
  end;
end;

end.
