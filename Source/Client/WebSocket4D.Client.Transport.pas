unit WebSocket4D.Client.Transport;

interface

uses
  System.SysUtils,
  System.SyncObjs,
  IdGlobal,
  IdTCPClient,
  WebSocket4D.Socket,
  WebSocket4D.Deadline,
  WebSocket4D.Tls.Types,
  WebSocket4D.Tls.Session;

type
  /// Connects with Indy (DNS, connect timeout) and, for wss, the injected TLS
  /// session (handshake, certificate checks, SNI). After that the transport
  /// bypasses Indy and talks to the socket / TLS session directly so reads land
  /// in the caller's buffer without intermediate copies or allocations. The
  /// operating system calls go through the IWsSocket that the injected factory
  /// wraps around the connected handle.
  ///
  /// Thread model: one reader thread calls Read, writers call Write serialised by
  /// the caller. OpenSSL objects are not thread-safe, so for TLS every session
  /// call runs under FSslLock on a non-blocking socket: the lock is never held
  /// while waiting for the network, so a reader never blocks a writer.
  /// Shutdown may also come from another thread during Connect: the TLS handshake
  /// starts only after the socket is published, so Shutdown can cut it off.
  ///
  /// A write that the peer does not take within SendTimeoutMs shuts the transport down and
  /// raises EWebSocketTransportError: the frame is cut off halfway, so the stream cannot go on.
  TWsTransport = class
  private const
    SocketReceiveBuffer = 1024 * 1024;
    WriteChunkSize      = 64 * 1024;
    WriteRetryWaitMs    = 50;

  private
    FSocketFactory: IWsSocketFactory;
    FClient: TIdTCPClient;
    FTls: IWsTlsSession;
    // Kept until Destroy, so Shutdown on another thread never sees it released;
    // FHasSocket says whether its handle is still open.
    FSocket: IWsSocket;
    FHasSocket: Boolean;
    FSslLock: TCriticalSection;
    FIsShutdown: Boolean;
    FSendTimeoutMs: Integer;

    class function IpVersionFor(const Host: string): TIdIPVersion; static;
    procedure DeferTls;
    procedure ConnectClient;
    procedure PublishSocket;
    procedure TuneSocket;
    procedure StartTls;
    procedure PrepareTlsIo;
    procedure CheckSocketResult(const SocketResult: Integer; const Operation: string);
    function ReadPlain(const Buffer: PByte; const Count: Integer; const TimeoutMs: Integer): Integer;
    function ReadTls(const Buffer: PByte; const Count: Integer; const TimeoutMs: Integer): Integer;
    function ReadTlsOnce(const Buffer: PByte; const Count: Integer): TWsTlsIo;
    procedure WritePlain(const Buffer: PByte; const Count: Integer);
    procedure WriteTls(const Buffer: PByte; const Count: Integer);
    function WriteTlsOnce(const Buffer: PByte; const Count: Integer): TWsTlsIo;
    procedure WaitForTlsWrite(const Io: TWsTlsIo; const StallDeadline: TWsDeadline);
    procedure FailStalledWrite;
    function WaitSocket(const Direction: TWsSocketDirection; const TimeoutMs: Integer): Boolean;
    procedure RaiseTlsError(const Io: TWsTlsIo; const Operation: string);

  public const
    DefaultSendTimeoutMs = 30000;

  public
    constructor Create(const SocketFactory: IWsSocketFactory);
    destructor Destroy; override;

    /// TlsSession = nil connects plain ws. TimeoutMs bounds the TCP connect and each
    /// read of the TLS handshake. Network and TLS handshake failures raise
    /// EWebSocketTransportError, with Indy's original exception as InnerException.
    procedure Connect(const Host: string;
                      const Port: Word;
                      const TimeoutMs: Integer;
                      const TlsSession: IWsTlsSession);
    function Read(const Buffer: PByte; const Count: Integer; const TimeoutMs: Integer): Integer;
    procedure Write(const Buffer: PByte; const Count: Integer);
    /// Unblocks a Read or Write pending on another thread.
    procedure Shutdown;
    procedure Disconnect;

    /// Set before Connect. Plain ws: the limit for each chunk of 64 KB. TLS: the limit for a
    /// stretch in which the session accepts no bytes.
    property SendTimeoutMs: Integer read FSendTimeoutMs write FSendTimeoutMs;
  end;

implementation

uses
  System.Math,
  IdException,
  IdStack,
  IdSSL,
  WebSocket4D.IpAddress,
  WebSocket4D.Types,
  WebSocket4D.Exceptions;

const
  ConnectErrorMessage   = 'Cannot connect to %s:%d: %s';
  TlsHandshakeMessage   = 'TLS handshake with %s:%d failed: %s';
  ShutdownMessage       = 'Connection to %s:%d was shut down while connecting';
  NoSslHandlerMessage   = 'The TLS session must install a TIdSSLIOHandlerSocketBase on the client';
  SocketErrorMessage    = 'Socket %s failed with error %d';
  TlsErrorMessage       = 'TLS %s failed with SSL error %d';
  ConnectionLostMessage = 'Connection closed while writing';
  WriteStalledMessage   = 'The peer accepted no data for %d ms while writing';
  OperationRead         = 'read';
  OperationWrite        = 'write';
  OperationWait         = 'wait';
  OperationSetOption    = 'setsockopt';
  OperationNonBlocking  = 'set non-blocking';
  ReadTimedOut          = -1;
  EndOfStream           = 0;

{ TWsTransport }

constructor TWsTransport.Create(const SocketFactory: IWsSocketFactory);
begin
  inherited Create;
  FSocketFactory := SocketFactory;
  FSslLock       := TCriticalSection.Create;
  FSendTimeoutMs := DefaultSendTimeoutMs;
end;

destructor TWsTransport.Destroy;
begin
  Disconnect;
  FClient.Free;
  FSslLock.Free;
  inherited;
end;

procedure TWsTransport.Connect(const Host: string;
                               const Port: Word;
                               const TimeoutMs: Integer;
                               const TlsSession: IWsTlsSession);
begin
  FClient := TIdTCPClient.Create(nil);
  FClient.Host           := Host;
  FClient.Port           := Port;
  FClient.ConnectTimeout := TimeoutMs;
  FClient.ReadTimeout    := TimeoutMs;
  const IsSecure = Assigned(TlsSession);
  if IsSecure then
  begin
    TlsSession.Attach(FClient, Host);
    DeferTls;
  end;
  FClient.IPVersion := IpVersionFor(Host);

  ConnectClient;
  PublishSocket;
  TuneSocket;
  if IsSecure then
  begin
    StartTls;
    FTls := TlsSession;
    PrepareTlsIo;
  end;
end;

procedure TWsTransport.DeferTls;
begin
  const IOHandler = FClient.IOHandler;
  const IsSslHandler = (IOHandler is TIdSSLIOHandlerSocketBase);
  if not IsSslHandler then
    raise EWebSocketError.Create(NoSslHandlerMessage);

  // With PassThrough set, Client.Connect only opens the TCP connection; StartTls runs the
  // handshake once the socket is published, where Shutdown can reach it.
  const SslHandler = TIdSSLIOHandlerSocketBase(IOHandler);
  SslHandler.PassThrough := True;
end;

class function TWsTransport.IpVersionFor(const Host: string): TIdIPVersion;
begin
  if TWsIpAddress.IsIpv6(Host) then
    Exit(Id_IPv6);
  if TWsIpAddress.IsIpv4(Host) then
    Exit(Id_IPv4);

  // Indy resolves a host name for one family only; prefer IPv4 and fall back to
  // IPv6 for hosts that only have an AAAA record.
  Result := Id_IPv4;
  try
    GStack.ResolveHost(Host, Id_IPv4);
  except
    on E: EIdException do
    begin
      Result := Id_IPv6;
    end;
  end;
end;

procedure TWsTransport.ConnectClient;
begin
  try
    FClient.Connect;
  except
    on E: EIdException do
    begin
      const Error = EWebSocketTransportError.CreateFmt(ConnectErrorMessage, [FClient.Host, FClient.Port, E.Message]);
      Exception.RaiseOuterException(Error);
    end;
  end;
end;

procedure TWsTransport.PublishSocket;
begin
  const SocketHandler = FClient.Socket;
  const Binding = SocketHandler.Binding;
  const Handle = TWsSocketHandle(Binding.Handle);
  FSocket    := FSocketFactory.Wrap(Handle);
  FHasSocket := True;
  // Memory ordering: pairs with the barrier in Shutdown. Either Shutdown sees the socket and
  // shuts it down, or this thread sees FIsShutdown; a store-load reorder could lose both.
  MemoryBarrier;
  if FIsShutdown then
    raise EWebSocketTransportError.CreateFmt(ShutdownMessage, [FClient.Host, FClient.Port]);
end;

procedure TWsTransport.TuneSocket;
begin
  const NoDelayResult = FSocket.SetNoDelay;
  CheckSocketResult(NoDelayResult, OperationSetOption);

  const BufferResult = FSocket.SetReceiveBufferSize(SocketReceiveBuffer);
  CheckSocketResult(BufferResult, OperationSetOption);

  // Bounds each blocking send of the plain path; the non-blocking TLS path keeps its own deadline.
  const TimeoutResult = FSocket.SetSendTimeout(FSendTimeoutMs);
  CheckSocketResult(TimeoutResult, OperationSetOption);
end;

procedure TWsTransport.StartTls;
begin
  const SslHandler = TIdSSLIOHandlerSocketBase(FClient.IOHandler);
  try
    SslHandler.PassThrough := False;
  except
    on E: EIdException do
    begin
      const Error = EWebSocketTransportError.CreateFmt(TlsHandshakeMessage, [FClient.Host, FClient.Port, E.Message]);
      Exception.RaiseOuterException(Error);
    end;
  end;
end;

procedure TWsTransport.PrepareTlsIo;
begin
  FTls.PrepareIo(FSocket);
  const NonBlockingResult = FSocket.SetNonBlocking;
  CheckSocketResult(NonBlockingResult, OperationNonBlocking);
end;

procedure TWsTransport.CheckSocketResult(const SocketResult: Integer; const Operation: string);
begin
  const IsFailed = (SocketResult = TWsSocketResult.Failed);
  if IsFailed then
    raise EWebSocketTransportError.CreateFmt(SocketErrorMessage, [Operation, FSocket.LastError]);
end;

function TWsTransport.Read(const Buffer: PByte; const Count: Integer; const TimeoutMs: Integer): Integer;
begin
  if Assigned(FTls) then
  begin
    Result := ReadTls(Buffer, Count, TimeoutMs);
  end
  else
  begin
    Result := ReadPlain(Buffer, Count, TimeoutMs);
  end;
end;

function TWsTransport.ReadPlain(const Buffer: PByte; const Count: Integer; const TimeoutMs: Integer): Integer;
begin
  const HasTimeout = (TimeoutMs <> TWsLimits.WaitForever);
  const IsReady = (not HasTimeout or WaitSocket(TWsSocketDirection.Read, TimeoutMs));
  if not IsReady then
    Exit(ReadTimedOut);

  Result := FSocket.Receive(Buffer, Count);
  const IsFailed = (Result = TWsSocketResult.Failed);
  if IsFailed then
  begin
    const ErrorCode = FSocket.LastError;
    if FIsShutdown then
      Exit(EndOfStream);
    raise EWebSocketTransportError.CreateFmt(SocketErrorMessage, [OperationRead, ErrorCode]);
  end;
end;

function TWsTransport.ReadTls(const Buffer: PByte; const Count: Integer; const TimeoutMs: Integer): Integer;
begin
  // SSL_read can write too, for example to answer a TLS 1.3 KeyUpdate.
  FSocket.PrepareThread;
  while True do
  begin
    const Io = ReadTlsOnce(Buffer, Count);
    case Io.Status of
      TWsTlsStatus.Data:
        Exit(Io.Bytes);
      TWsTlsStatus.WantRead:
        if not WaitSocket(TWsSocketDirection.Read, TimeoutMs) then
          Exit(ReadTimedOut);
      TWsTlsStatus.WantWrite:
        WaitSocket(TWsSocketDirection.Write, TimeoutMs);
      TWsTlsStatus.Closed:
        Exit(EndOfStream);
    else
      if FIsShutdown then
        Exit(EndOfStream);
      RaiseTlsError(Io, OperationRead);
    end;
  end;
end;

function TWsTransport.ReadTlsOnce(const Buffer: PByte; const Count: Integer): TWsTlsIo;
begin
  FSslLock.Enter;
  try
    Result := FTls.Read(Buffer, Count);
  finally
    FSslLock.Leave;
  end;
end;

procedure TWsTransport.Write(const Buffer: PByte; const Count: Integer);
begin
  if Assigned(FTls) then
  begin
    WriteTls(Buffer, Count);
  end
  else
  begin
    WritePlain(Buffer, Count);
  end;
end;

procedure TWsTransport.WritePlain(const Buffer: PByte; const Count: Integer);
begin
  var Position := Buffer;
  var Remaining := Count;
  while Remaining > 0 do
  begin
    // The send timeout covers one send call, so the payload goes out in chunks: a large message
    // on a slow connection takes many calls, and only a chunk the peer does not take times out.
    const Chunk = Min(Remaining, WriteChunkSize);
    const Sent = FSocket.Send(Position, Chunk);
    const IsTimedOut = ((Sent = TWsSocketResult.Failed) and FSocket.HasSendTimedOut);
    if IsTimedOut then
      FailStalledWrite;

    CheckSocketResult(Sent, OperationWrite);
    Inc(Position, Sent);
    Dec(Remaining, Sent);
  end;
end;

procedure TWsTransport.WriteTls(const Buffer: PByte; const Count: Integer);
begin
  FSocket.PrepareThread;
  var Position := Buffer;
  var Remaining := Count;
  var IsStalled := False;
  var StallDeadline: TWsDeadline;
  while Remaining > 0 do
  begin
    if FIsShutdown then
      raise EWebSocketTransportError.Create(ConnectionLostMessage);

    const Io = WriteTlsOnce(Position, Remaining);
    const HasWritten = (Io.Status = TWsTlsStatus.Data);
    if HasWritten then
    begin
      Inc(Position, Io.Bytes);
      Dec(Remaining, Io.Bytes);
      IsStalled := False;
      Continue;
    end;

    // The deadline starts with the first wait and ends with the next bytes written, so it
    // limits a stretch without progress, not the write as a whole.
    if not IsStalled then
    begin
      StallDeadline := TWsDeadline.Start(FSendTimeoutMs);
      IsStalled     := True;
    end;
    WaitForTlsWrite(Io, StallDeadline);
  end;
end;

function TWsTransport.WriteTlsOnce(const Buffer: PByte; const Count: Integer): TWsTlsIo;
begin
  FSslLock.Enter;
  try
    Result := FTls.Write(Buffer, Count);
  finally
    FSslLock.Leave;
  end;
end;

procedure TWsTransport.WaitForTlsWrite(const Io: TWsTlsIo; const StallDeadline: TWsDeadline);
begin
  const IsWaitingForSocket = (Io.Status in [TWsTlsStatus.WantWrite, TWsTlsStatus.WantRead]);
  if not IsWaitingForSocket then
    RaiseTlsError(Io, OperationWrite);
  if StallDeadline.IsExpired then
    FailStalledWrite;

  var Direction := TWsSocketDirection.Read;
  const IsForWrite = (Io.Status = TWsTlsStatus.WantWrite);
  if IsForWrite then
  begin
    Direction := TWsSocketDirection.Write;
  end;
  WaitSocket(Direction, WriteRetryWaitMs);
end;

procedure TWsTransport.FailStalledWrite;
begin
  Shutdown;
  raise EWebSocketTransportError.CreateFmt(WriteStalledMessage, [FSendTimeoutMs]);
end;

function TWsTransport.WaitSocket(const Direction: TWsSocketDirection; const TimeoutMs: Integer): Boolean;
begin
  const Ready = FSocket.Wait(Direction, TimeoutMs);
  const IsFailed = (Ready = TWsSocketResult.Failed);
  if IsFailed then
  begin
    const ErrorCode = FSocket.LastError;
    if FIsShutdown then
      Exit(True);
    raise EWebSocketTransportError.CreateFmt(SocketErrorMessage, [OperationWait, ErrorCode]);
  end;
  Result := (Ready = TWsSocketResult.Ready);
end;

procedure TWsTransport.RaiseTlsError(const Io: TWsTlsIo; const Operation: string);
begin
  raise EWebSocketTransportError.CreateFmt(TlsErrorMessage, [Operation, Io.ErrorCode]);
end;

procedure TWsTransport.Shutdown;
begin
  FIsShutdown := True;
  MemoryBarrier;
  if FHasSocket then
  begin
    FSocket.Shutdown;
  end;
end;

procedure TWsTransport.Disconnect;
begin
  if not Assigned(FClient) then
    Exit;

  FIsShutdown := True;
  // Disconnecting the client frees its TLS session, and SSL_shutdown then writes to a socket
  // that is already shut down, on a thread that may not have used the connection before.
  if Assigned(FTls) then
  begin
    FSocket.PrepareThread;
  end;
  FTls        := nil;
  FHasSocket  := False;
  try
    FClient.Disconnect(False);
  except
    on E: EIdException do
      FClient.IOHandler.Close;
  end;
end;

end.
