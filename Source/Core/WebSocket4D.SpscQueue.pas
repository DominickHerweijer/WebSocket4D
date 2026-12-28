unit WebSocket4D.SpscQueue;

// The indices and byte counters wrap around by design.
{$OVERFLOWCHECKS OFF}

interface

uses
  System.SysUtils,
  System.SyncObjs,
  WebSocket4D.Types,
  WebSocket4D.SpscQueue.Types;

type
  /// Lock-free single-producer/single-consumer ring of reusable message slots.
  /// The producer (reader thread) fills the slot at the tail in place and
  /// publishes it; the consumer reads the slot at the head in place and releases
  /// it. A slot keeps a buffer of up to its retained capacity between uses, so steady
  /// state allocates nothing; a larger buffer is freed when its message is released.
  ///
  /// Two limits bound the queue: the number of slots, and MaxBytes for the payload
  /// bytes waiting in it. At either limit TryAcquire fails until the consumer releases
  /// a message. An empty queue always accepts one message, whatever its size.
  ///
  /// Memory ordering: on x86/x64 aligned native-size stores are atomic and are
  /// not reordered with earlier stores, and loads are not reordered with earlier
  /// loads. That is all publish (slot writes, then Tail) and release (slot reads,
  /// then Head) need. The only full fence is in the consumer wake-up path.
  TWsSpscQueue = class
  private const
    ReleaseWithoutPeekMessage = 'Release without a peeked message';
    MaxRetainedCapacity       = 4 * 1024 * 1024;

  private
    FSlots: TArray<TWsSlot>;
    FMask: NativeUInt;
    FCapacity: NativeUInt;
    FMaxBytes: UInt64;
    FRetainedCapacity: Integer;
    FNotEmpty: TEvent;
    FIsShutdown: Boolean;
    FIdx: TWsQueueIndices;

    function HasRoom(const Tail: NativeUInt): Boolean;
    function GetCount: Integer;

  public
    /// The slots share MaxBytes for the buffers they keep between messages: each keeps up to
    /// MaxBytes divided by the number of slots, and at most 4 MB.
    constructor Create(const Capacity: Integer; const MaxBytes: Int64);
    destructor Destroy; override;

    function TryAcquire(out Slot: PWsSlot): Boolean;
    procedure Publish; inline;
    procedure WakeConsumer;
    procedure Shutdown;
    procedure Clear;

    function WaitPeek(out Msg: TWsMessage; const TimeoutMs: Cardinal): Boolean;
    function TryPeek(out Msg: TWsMessage): Boolean;
    procedure Release;

    property Count: Integer read GetCount;
    property IsShutdown: Boolean read FIsShutdown;
  end;

implementation

uses
  System.Classes,
  System.Math;

{ TWsSpscQueue }

constructor TWsSpscQueue.Create(const Capacity: Integer; const MaxBytes: Int64);
begin
  inherited Create;
  var RoundedCapacity: NativeUInt := 2;
  while RoundedCapacity < NativeUInt(Capacity) do
  begin
    RoundedCapacity := RoundedCapacity shl 1;
  end;

  SetLength(FSlots, RoundedCapacity);
  FCapacity := RoundedCapacity;
  FMask     := RoundedCapacity - 1;
  FMaxBytes := UInt64(MaxBytes);
  FNotEmpty := TEvent.Create(nil, False, False, '');

  const SlotShare = MaxBytes div Int64(RoundedCapacity);
  const RetainedCapacity = Min(SlotShare, MaxRetainedCapacity);
  FRetainedCapacity := Integer(RetainedCapacity);
end;

destructor TWsSpscQueue.Destroy;
begin
  FNotEmpty.Free;
  inherited;
end;

function TWsSpscQueue.GetCount: Integer;
begin
  Result := Integer(FIdx.Tail - FIdx.Head);
end;

function TWsSpscQueue.TryAcquire(out Slot: PWsSlot): Boolean;
begin
  const Tail = FIdx.Tail;
  if not HasRoom(Tail) then
  begin
    FIdx.HeadCache          := FIdx.Head;
    FIdx.ReleasedBytesCache := FIdx.ReleasedBytes;
    if not HasRoom(Tail) then
      Exit(False);
  end;

  Slot := @FSlots[Tail and FMask];
  Slot.Reset;
  Result := True;
end;

function TWsSpscQueue.HasRoom(const Tail: NativeUInt): Boolean;
begin
  const QueuedCount = Tail - FIdx.HeadCache;
  const QueuedBytes = FIdx.PublishedBytes - FIdx.ReleasedBytesCache;
  const IsFull = (QueuedCount >= FCapacity);
  // An empty queue takes a message of any size: one larger than MaxBytes could never arrive otherwise.
  const IsEmpty = (QueuedCount = 0);
  const IsOverMaxBytes = ((QueuedBytes >= FMaxBytes) and not IsEmpty);
  Result := not (IsFull or IsOverMaxBytes);
end;

procedure TWsSpscQueue.Publish;
begin
  const Tail = FIdx.Tail;
  const Slot: PWsSlot = @FSlots[Tail and FMask];
  FIdx.PublishedBytes := FIdx.PublishedBytes + NativeUInt(Slot.Len);
  FIdx.Tail := Tail + 1;
end;

procedure TWsSpscQueue.WakeConsumer;
begin
  // Store(Tail) followed by Load(ConsumerWaiting) is the one reordering x86
  // allows, so this needs a full fence. Paid once per socket read, not per message.
  MemoryBarrier;
  const IsConsumerWaiting = (FIdx.ConsumerWaiting <> 0);
  if IsConsumerWaiting then
  begin
    FNotEmpty.SetEvent;
  end;
end;

procedure TWsSpscQueue.Shutdown;
begin
  FIsShutdown := True;
  MemoryBarrier;
  FNotEmpty.SetEvent;
end;

procedure TWsSpscQueue.Clear;
begin
  FIdx.Head               := 0;
  FIdx.Tail               := 0;
  FIdx.HeadCache          := 0;
  FIdx.TailCache          := 0;
  FIdx.PublishedBytes     := 0;
  FIdx.ReleasedBytes      := 0;
  FIdx.ReleasedBytesCache := 0;
  FIsShutdown             := False;
  FNotEmpty.ResetEvent;

  // Messages that were never released skip the trim in Release.
  for var Index := 0 to High(FSlots) do
  begin
    FSlots[Index].Trim(FRetainedCapacity);
  end;
end;

function TWsSpscQueue.WaitPeek(out Msg: TWsMessage; const TimeoutMs: Cardinal): Boolean;
begin
  if TryPeek(Msg) then
    Exit(True);

  const Deadline = TThread.GetTickCount64 + TimeoutMs;
  repeat
    // Handshake with WakeConsumer: publish the waiting flag with a full fence
    // (AtomicExchange), then re-check the queue before sleeping.
    AtomicExchange(FIdx.ConsumerWaiting, 1);
    try
      if TryPeek(Msg) then
        Exit(True);
      if FIsShutdown then
        Exit(False);

      const CurrentTick = TThread.GetTickCount64;
      const IsExpired = (CurrentTick >= Deadline);
      if IsExpired then
        Exit(False);
      FNotEmpty.WaitFor(Cardinal(Deadline - CurrentTick));
    finally
      FIdx.ConsumerWaiting := 0;
    end;
  until False;
end;

function TWsSpscQueue.TryPeek(out Msg: TWsMessage): Boolean;
begin
  const Head = FIdx.Head;
  const IsEmptyByCache = (Head = FIdx.TailCache);
  if IsEmptyByCache then
  begin
    FIdx.TailCache := FIdx.Tail;
    const IsEmpty = (Head = FIdx.TailCache);
    if IsEmpty then
      Exit(False);
  end;

  const Slot: PWsSlot = @FSlots[Head and FMask];
  Msg.Opcode  := Slot.Opcode;
  Msg.Len     := Slot.Len;
  Msg.Payload := PByte(Slot.Buffer);
  Result := True;
end;

procedure TWsSpscQueue.Release;
begin
  Assert(FIdx.Head <> FIdx.Tail, ReleaseWithoutPeekMessage);
  const Head = FIdx.Head;
  const Slot: PWsSlot = @FSlots[Head and FMask];
  FIdx.ReleasedBytes := FIdx.ReleasedBytes + NativeUInt(Slot.Len);
  // Thread ownership: the slot is the consumer's until Head moves, so its buffer is trimmed first.
  Slot.Trim(FRetainedCapacity);
  FIdx.Head := Head + 1;
end;

end.
