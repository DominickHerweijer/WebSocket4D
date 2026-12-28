unit WebSocket4D.Client.TlsServer.Linux.Test;

interface

uses
  DUnitX.TestFramework,
  WebSocket4D.Client.StalledServer,
  WebSocket4D.Tls.TaurusTLS.TestCertificate;

type
  /// Client tests against a wss:// test server. The server serves TLS through TaurusTLS,
  /// so the test project lists this unit for Linux targets only.
  [TestFixture]
  TWsClientTlsServerLinuxTests = class
  private
    FCertificate: TWsTaurusTestCertificate;
    FServer: TWsStalledServer;

  public
    [Setup]
    procedure Setup;
    [TearDown]
    procedure TearDown;

    [Test]
    procedure SendBinary_ServerStopsReading_RaisesAfterSendTimeout;

    [Test]
    procedure Destroy_ServerStopsReading_ReturnsWithinCloseTimeout;
  end;

implementation

uses
  System.SysUtils,
  TaurusTLS,
  WebSocket4D.Client.StallScenario;

{ TWsClientTlsServerLinuxTests }

procedure TWsClientTlsServerLinuxTests.Setup;
begin
  FCertificate := TWsTaurusTestCertificate.Create;
  const TlsHandler = TTaurusTLSServerIOHandler.Create(nil);
  const ServerCertificate = TlsHandler.DefaultCert;
  ServerCertificate.PublicKey  := FCertificate.CertFile;
  ServerCertificate.PrivateKey := FCertificate.KeyFile;
  FServer := TWsStalledServer.CreateSecure(TlsHandler);
end;

procedure TWsClientTlsServerLinuxTests.TearDown;
begin
  FreeAndNil(FServer);
  FreeAndNil(FCertificate);
end;

procedure TWsClientTlsServerLinuxTests.SendBinary_ServerStopsReading_RaisesAfterSendTimeout;
begin
  TWsStallScenario.AssertSendRaisesAfterSendTimeout(FServer);
end;

procedure TWsClientTlsServerLinuxTests.Destroy_ServerStopsReading_ReturnsWithinCloseTimeout;
begin
  TWsStallScenario.AssertDestroyReturnsWithinCloseTimeout(FServer);
end;

end.
