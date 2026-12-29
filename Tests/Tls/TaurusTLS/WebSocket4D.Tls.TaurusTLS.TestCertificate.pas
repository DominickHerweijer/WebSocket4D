unit WebSocket4D.Tls.TaurusTLS.TestCertificate;

interface

uses
  System.SysUtils,
  TaurusTLSHeaders_types;

type
  EWsTestCertificateError = class(Exception);

  /// A self-signed certificate and its RSA key, generated with OpenSSL 3 into a temporary folder
  /// that Destroy removes, so no private key is kept in the repository. The Linux counterpart of
  /// TWsIndyTestCertificate, whose OpenSSL 1.0.2 headers exist on Windows only.
  TWsTaurusTestCertificate = class
  private const
    ValidSeconds = 3600;

  private
    FFolder: string;
    FCertFile: string;
    FKeyFile: string;

    class function NewKey: PEVP_PKEY; static;
    class function NewCertificate(const Key: PEVP_PKEY): PX509; static;
    class procedure FillCertificate(const Certificate: PX509; const Key: PEVP_PKEY); static;
    class procedure SetSubject(const Certificate: PX509); static;
    class procedure WriteCertificate(const Certificate: PX509; const FileName: string); static;
    class procedure WriteKey(const Key: PEVP_PKEY; const FileName: string); static;
    class function OpenForWriting(const FileName: string): PBIO; static;
    class procedure Check(const OpenSslResult: Integer; const Operation: string); static;
    procedure Generate;

  public
    constructor Create;
    destructor Destroy; override;

    property CertFile: string read FCertFile;
    property KeyFile: string read FKeyFile;
  end;

implementation

uses
  System.IOUtils,
  TaurusTLSHeaders_asn1,
  TaurusTLSHeaders_bio,
  TaurusTLSHeaders_evp,
  TaurusTLSHeaders_pem,
  TaurusTLSHeaders_x509,
  WebSocket4D.Tls.TaurusTLS.Loader;

const
  FolderFormat     = 'WebSocket4D.TestCertificate.%s';
  CertFileName     = 'cert.pem';
  KeyFileName      = 'key.pem';
  CommonNameField  = 'CN';
  CommonName       = AnsiString('127.0.0.1');
  WholeString      = -1;
  AppendEntry      = -1;
  NewEntrySet      = 0;
  CertificateV3    = 2;
  SerialNumber     = 1;
  WriteMode        = 'w';
  NoOffsetSeconds  = 0;
  NoPassphrase     = 0;
  FailedMessage    = 'OpenSSL failed to %s for the test certificate';
  OperationKey     = 'generate the key';
  OperationSign    = 'sign the certificate';
  OperationFields  = 'fill in the certificate';
  OperationOpen    = 'open a file';
  OperationWrite   = 'write a PEM file';

{ TWsTaurusTestCertificate }

class function TWsTaurusTestCertificate.NewKey: PEVP_PKEY;
begin
  // Without further options the key generation context makes a 2048-bit RSA key.
  const Context = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nil);
  try
    const Initialized = EVP_PKEY_keygen_init(Context);
    Check(Initialized, OperationKey);
    Result := nil;
    const Generated = EVP_PKEY_keygen(Context, @Result);
    Check(Generated, OperationKey);
  finally
    EVP_PKEY_CTX_free(Context);
  end;
end;

class function TWsTaurusTestCertificate.NewCertificate(const Key: PEVP_PKEY): PX509;
begin
  Result := X509_new;
  try
    FillCertificate(Result, Key);
    const Digest = EVP_sha256;
    const Signed = X509_sign(Result, Key, Digest);
    Check(Signed, OperationSign);
  except
    X509_free(Result);
    raise;
  end;
end;

class procedure TWsTaurusTestCertificate.FillCertificate(const Certificate: PX509; const Key: PEVP_PKEY);
begin
  const VersionSet = X509_set_version(Certificate, CertificateV3);
  Check(VersionSet, OperationFields);
  const Serial = X509_get_serialNumber(Certificate);
  const SerialSet = ASN1_INTEGER_set(Serial, SerialNumber);
  Check(SerialSet, OperationFields);

  const NotBefore = X509_getm_notBefore(Certificate);
  const NotAfter = X509_getm_notAfter(Certificate);
  X509_gmtime_adj(NotBefore, NoOffsetSeconds);
  X509_gmtime_adj(NotAfter, ValidSeconds);

  const KeySet = X509_set_pubkey(Certificate, Key);
  Check(KeySet, OperationFields);
  SetSubject(Certificate);
end;

class procedure TWsTaurusTestCertificate.SetSubject(const Certificate: PX509);
begin
  const Name = X509_get_subject_name(Certificate);
  const Added = X509_NAME_add_entry_by_txt(Name, CommonNameField, MBSTRING_ASC, PByte(PAnsiChar(CommonName)), WholeString, AppendEntry, NewEntrySet);
  Check(Added, OperationFields);
  const IssuerSet = X509_set_issuer_name(Certificate, Name);
  Check(IssuerSet, OperationFields);
end;

class procedure TWsTaurusTestCertificate.WriteCertificate(const Certificate: PX509; const FileName: string);
begin
  const Bio = OpenForWriting(FileName);
  try
    const Written = PEM_write_bio_X509(Bio, Certificate);
    Check(Written, OperationWrite);
  finally
    BIO_free(Bio);
  end;
end;

class procedure TWsTaurusTestCertificate.WriteKey(const Key: PEVP_PKEY; const FileName: string);
begin
  const Bio = OpenForWriting(FileName);
  try
    const Written = PEM_write_bio_PrivateKey(Bio, Key, nil, nil, NoPassphrase, nil, nil);
    Check(Written, OperationWrite);
  finally
    BIO_free(Bio);
  end;
end;

class function TWsTaurusTestCertificate.OpenForWriting(const FileName: string): PBIO;
begin
  const Utf8FileName = UTF8Encode(FileName);
  Result := BIO_new_file(PAnsiChar(Utf8FileName), WriteMode);
  const IsOpen = Assigned(Result);
  if not IsOpen then
    raise EWsTestCertificateError.CreateFmt(FailedMessage, [OperationOpen]);
end;

class procedure TWsTaurusTestCertificate.Check(const OpenSslResult: Integer; const Operation: string);
begin
  const IsFailed = (OpenSslResult <= 0);
  if IsFailed then
    raise EWsTestCertificateError.CreateFmt(FailedMessage, [Operation]);
end;

constructor TWsTaurusTestCertificate.Create;
begin
  inherited Create;
  const FolderId = TGUID.NewGuid;
  const FolderName = Format(FolderFormat, [FolderId.ToString]);
  const TempPath = TPath.GetTempPath;
  FFolder   := TPath.Combine(TempPath, FolderName);
  FCertFile := TPath.Combine(FFolder, CertFileName);
  FKeyFile  := TPath.Combine(FFolder, KeyFileName);
  TDirectory.CreateDirectory(FFolder);
  Generate;
end;

destructor TWsTaurusTestCertificate.Destroy;
begin
  const HasFolder = (not FFolder.IsEmpty and TDirectory.Exists(FFolder));
  if HasFolder then
  begin
    TDirectory.Delete(FFolder, True);
  end;
  inherited;
end;

procedure TWsTaurusTestCertificate.Generate;
begin
  TWsTaurusLoader.Ensure;
  const Key = NewKey;
  try
    const Certificate = NewCertificate(Key);
    try
      WriteCertificate(Certificate, FCertFile);
      WriteKey(Key, FKeyFile);
    finally
      X509_free(Certificate);
    end;
  finally
    EVP_PKEY_free(Key);
  end;
end;

end.
