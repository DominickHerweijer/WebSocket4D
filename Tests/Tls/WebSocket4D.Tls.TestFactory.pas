unit WebSocket4D.Tls.TestFactory;

interface

uses
  WebSocket4D.Tls.Factory;

type
  /// The TLS backend the tests use on the platform under test: Indy on Windows,
  /// TaurusTLS elsewhere (the Indy backend is Windows only).
  TWsTestTls = record
  public
    class function Factory: IWsTlsFactory; static;
  end;

implementation

uses
{$IFDEF MSWINDOWS}
  WebSocket4D.Tls.Indy.Factory;
{$ELSE}
  WebSocket4D.Tls.TaurusTLS.Factory;
{$ENDIF}

{ TWsTestTls }

class function TWsTestTls.Factory: IWsTlsFactory;
begin
{$IFDEF MSWINDOWS}
  Result := TWsIndyTlsFactory.Create;
{$ELSE}
  Result := TWsTaurusTlsFactory.Create;
{$ENDIF}
end;

end.
