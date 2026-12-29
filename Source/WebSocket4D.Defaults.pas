unit WebSocket4D.Defaults;

interface

uses
  WebSocket4D.Platform,
  WebSocket4D.Tls.Factory,
  WebSocket4D.Client;

type
  /// The platform and TLS backend for the target the code is compiled for: Windows uses
  /// TWsWindowsPlatform and Indy's TLS backend, Linux uses TWsLinuxPlatform and TaurusTLS.
  /// This is the one unit in WebSocket4D that chooses by platform, and it is optional: an
  /// application that passes its own IWsPlatform and IWsTlsFactory to
  /// TWebSocketClient.Create does not need it. The WebSocket4D package contains it on
  /// Windows only, because on Linux it needs TaurusTLS.
  TWsDefaults = record
  public
    class function Platform: IWsPlatform; static;
    class function TlsFactory: IWsTlsFactory; static;
    /// TWebSocketClient.Create(TlsFactory, Platform).
    class function CreateClient: TWebSocketClient; overload; static;
    /// The default platform with another TLS backend.
    class function CreateClient(const TlsFactory: IWsTlsFactory): TWebSocketClient; overload; static;
  end;

implementation

// The platform choice: a uses clause and one alias per role, never code in a method body
// (see "Platform-specific code" in coding-rules.md).
uses
{$IFDEF MSWINDOWS}
  WebSocket4D.Platform.Windows,
  WebSocket4D.Tls.Indy.Factory;
{$ENDIF}
{$IFDEF LINUX}
  WebSocket4D.Platform.Linux,
  WebSocket4D.Tls.TaurusTLS.Factory;
{$ENDIF}

type
{$IFDEF MSWINDOWS}
  TNativePlatform   = TWsWindowsPlatform;
  TNativeTlsFactory = TWsIndyTlsFactory;
{$ENDIF}
{$IFDEF LINUX}
  TNativePlatform   = TWsLinuxPlatform;
  TNativeTlsFactory = TWsTaurusTlsFactory;
{$ENDIF}

{ TWsDefaults }

class function TWsDefaults.Platform: IWsPlatform;
begin
  Result := TNativePlatform.Create;
end;

class function TWsDefaults.TlsFactory: IWsTlsFactory;
begin
  Result := TNativeTlsFactory.Create;
end;

class function TWsDefaults.CreateClient: TWebSocketClient;
begin
  Result := CreateClient(TlsFactory);
end;

class function TWsDefaults.CreateClient(const TlsFactory: IWsTlsFactory): TWebSocketClient;
begin
  Result := TWebSocketClient.Create(TlsFactory, Platform);
end;

end.
