unit WebSocket4D.Client.MaskKeys;

interface

type
  /// RFC 6455 10.3: mask keys must come from a strong entropy source. Keys are
  /// fetched from the OS CSPRNG 256 at a time so the per-frame cost is a load.
  /// Windows: RtlGenRandom. POSIX: getentropy (glibc 2.25 and later, macOS).
  TWsMaskKeys = record
{$IFDEF MSWINDOWS}
  private type
    TGenRandom = function(const Buffer: Pointer; const BufferLength: Cardinal): Boolean; stdcall;

  private class var
    FGenRandom: TGenRandom;
{$ENDIF}

  private
    FKeys: array[0..255] of Cardinal;
    FIndex: Integer;

{$IFDEF MSWINDOWS}
    class function GenRandom: TGenRandom; static;
{$ENDIF}
    procedure Refill;

  public
    procedure Init;
    function Next: Cardinal; inline;
  end;

implementation

uses
{$IFDEF MSWINDOWS}
  Winapi.Windows,
{$ELSE}
  Posix.Base,
{$ENDIF}
  System.SysUtils;

{$IFDEF MSWINDOWS}
const
  AdvApiLibrary            = 'advapi32.dll';
  GenRandomExport          = 'SystemFunction036';
  RandomUnavailableMessage = 'No OS random source available for WebSocket mask keys';
{$ELSE}
const
  // getentropy fills at most 256 bytes per call.
  MaxEntropyRequest = 256;
  EntropyFailed     = -1;

function getentropy(Buffer: Pointer; Length: NativeUInt): Integer; cdecl;
  external libc name _PU + 'getentropy';
{$ENDIF}

{ TWsMaskKeys }

{$IFDEF MSWINDOWS}
class function TWsMaskKeys.GenRandom: TGenRandom;
begin
  if not Assigned(FGenRandom) then
  begin
    const Module = LoadLibrary(AdvApiLibrary);
    FGenRandom := TGenRandom(GetProcAddress(Module, GenRandomExport));
    if not Assigned(FGenRandom) then
      raise ENotSupportedException.Create(RandomUnavailableMessage);
  end;
  Result := FGenRandom;
end;
{$ENDIF}

procedure TWsMaskKeys.Init;
begin
  FIndex := Length(FKeys);
end;

function TWsMaskKeys.Next: Cardinal;
begin
  const IsExhausted = (FIndex >= Length(FKeys));
  if IsExhausted then
  begin
    Refill;
  end;
  Result := FKeys[FIndex];
  Inc(FIndex);
end;

procedure TWsMaskKeys.Refill;
begin
{$IFDEF MSWINDOWS}
  const Generate = GenRandom;
  const IsFilled = Generate(@FKeys[0], SizeOf(FKeys));
  if not IsFilled then
  begin
    RaiseLastOSError;
  end;
{$ELSE}
  var Position := PByte(@FKeys[0]);
  var Remaining := SizeOf(FKeys);
  while Remaining > 0 do
  begin
    var Request := Remaining;
    if Request > MaxEntropyRequest then
    begin
      Request := MaxEntropyRequest;
    end;
    const IsFailed = (getentropy(Position, Request) = EntropyFailed);
    if IsFailed then
    begin
      RaiseLastOSError;
    end;
    Inc(Position, Request);
    Dec(Remaining, Request);
  end;
{$ENDIF}
  FIndex := 0;
end;

end.
