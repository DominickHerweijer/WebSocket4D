unit WebSocket4D.SpscQueue.Types;

interface

uses
  System.SysUtils,
  WebSocket4D.Types;

type
  TWsSlot = record
  private const
    MinCapacity = 256;

  public
    Opcode: TWsOpcode;
    Len: Integer;
    Buffer: TBytes;

    procedure Reset; inline;
    /// Frees a buffer larger than RetainedCapacity; a smaller one stays for the next message.
    procedure Trim(const RetainedCapacity: Integer); inline;
    procedure Append(const Source: PByte; const Count: Integer);
    procedure EnsureCapacity(const Needed: Integer);
  end;

  PWsSlot = ^TWsSlot;

  TWsCacheLinePad = array[0..63] of Byte;

  /// Consumer-owned (Head, TailCache, ConsumerWaiting, ReleasedBytes) and producer-owned
  /// (Tail, HeadCache, PublishedBytes, ReleasedBytesCache) indices sit on separate 64-byte
  /// cache lines so the two threads never invalidate each other's line on the hot path (no
  /// false sharing). PublishedBytes and ReleasedBytes count payload bytes and only ever grow;
  /// they wrap around like the indices, and their difference is the payload waiting in the queue.
  TWsQueueIndices = record
    LeadPadding: TWsCacheLinePad;
    Head: NativeUInt;
    TailCache: NativeUInt;
    ConsumerWaiting: Integer;
    ReleasedBytes: NativeUInt;
    HeadPadding: TWsCacheLinePad;
    Tail: NativeUInt;
    HeadCache: NativeUInt;
    PublishedBytes: NativeUInt;
    ReleasedBytesCache: NativeUInt;
    TailPadding: TWsCacheLinePad;
  end;

implementation

uses
  System.Math;

{ TWsSlot }

procedure TWsSlot.Reset;
begin
  Len := 0;
end;

procedure TWsSlot.Trim(const RetainedCapacity: Integer);
begin
  const IsOversized = (Length(Buffer) > RetainedCapacity);
  if IsOversized then
  begin
    Buffer := nil;
  end;
end;

procedure TWsSlot.Append(const Source: PByte; const Count: Integer);
begin
  EnsureCapacity(Len + Count);
  Move(Source^, Buffer[Len], Count);
  Inc(Len, Count);
end;

procedure TWsSlot.EnsureCapacity(const Needed: Integer);
begin
  const Current = Length(Buffer);
  const IsLargeEnough = (Current >= Needed);
  if IsLargeEnough then
    Exit;

  const Doubled = Max(Current * 2, MinCapacity);
  SetLength(Buffer, Max(Needed, Doubled));
end;

end.
