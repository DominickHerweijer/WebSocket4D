unit WebSocket4D.Socket.Platform;

interface

uses
  WebSocket4D.Socket;

type
  /// The socket backend for the platform the code is compiled for: Winsock on Windows,
  /// POSIX sockets elsewhere. The choice is made by the compiler, not at run time.
  TWsPlatformSocket = record
  public
    class function Factory: IWsSocketFactory; static;
  end;

implementation

uses
{$IFDEF MSWINDOWS}
  WebSocket4D.Socket.Winsock;
{$ELSE}
  WebSocket4D.Socket.Posix;
{$ENDIF}

{ TWsPlatformSocket }

class function TWsPlatformSocket.Factory: IWsSocketFactory;
begin
{$IFDEF MSWINDOWS}
  Result := TWsWinsockSocketFactory.Create;
{$ELSE}
  Result := TWsPosixSocketFactory.Create;
{$ENDIF}
end;

end.
