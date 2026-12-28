unit WebSocket4D.SpscQueue.Test;

interface

uses
  DUnitX.TestFramework,
  WebSocket4D.SpscQueue,
  WebSocket4D.SpscQueue.Types;

type
  [TestFixture]
  TWsSpscQueueTests = class
  private const
    Capacity     = 64;
    MaxBytes     = 64 * 1024;
    MessageCount = 1000000;
    WaitMs       = 5000;

  private
    FQueue: TWsSpscQueue;

    procedure ProduceSequence;
    function PublishMessage(const Len: Integer): PWsSlot;
    procedure ReleaseMessage;

  public
    [Setup]
    procedure Setup;

    [TearDown]
    procedure TearDown;

    [Test]
    procedure TryAcquire_WhenFull_ReturnsFalse;

    [Test]
    procedure TryAcquire_QueuedBytesAtMaxBytes_ReturnsFalseUntilRelease;

    [Test]
    procedure TryAcquire_EmptyQueue_TakesMessageAboveMaxBytes;

    [Test]
    procedure TryAcquire_ByteCountPastFourGigabytes_KeepsApplyingMaxBytes;

    [Test]
    procedure Release_BufferWithinSlotShare_KeepsBuffer;

    [Test]
    procedure Release_BufferAboveSlotShare_FreesBuffer;

    [Test]
    procedure Clear_UnreleasedBufferAboveSlotShare_FreesBuffer;

    [Test]
    procedure TryPeek_Empty_ReturnsFalse;

    [Test]
    procedure WaitPeek_EmptyQueue_TimesOut;

    [Test]
    procedure ProducerThread_ManyMessages_ArriveInOrder;
  end;

implementation

uses
  System.SysUtils,
  System.Classes,
  WebSocket4D.Types;

const
  ShortWaitMs   = 20;
  SlotShare     = TWsSpscQueueTests.MaxBytes div TWsSpscQueueTests.Capacity;
  HalfMaxBytes  = TWsSpscQueueTests.MaxBytes div 2;
  AboveMaxBytes = TWsSpscQueueTests.MaxBytes + 1;
  HugeLen       = MaxInt;
  HugeCount     = 3;

procedure TWsSpscQueueTests.Setup;
begin
  FQueue := TWsSpscQueue.Create(Capacity, MaxBytes);
end;

procedure TWsSpscQueueTests.TearDown;
begin
  FQueue.Free;
end;

procedure TWsSpscQueueTests.ProduceSequence;
begin
  for var Seq := 0 to MessageCount - 1 do
  begin
    var Slot: PWsSlot;
    while not FQueue.TryAcquire(Slot) do
    begin
      FQueue.WakeConsumer;
      TThread.Yield;
    end;
    Slot.Opcode := TWsOpcode.Binary;
    Slot.Append(@Seq, SizeOf(Seq));
    FQueue.Publish;
  end;
  FQueue.WakeConsumer;
end;

procedure TWsSpscQueueTests.TryAcquire_WhenFull_ReturnsFalse;
begin
  for var Index := 1 to Capacity do
  begin
    var Slot: PWsSlot;
    Assert.IsTrue(FQueue.TryAcquire(Slot));
    FQueue.Publish;
  end;

  var Extra: PWsSlot;
  const IsAcquired = FQueue.TryAcquire(Extra);

  Assert.IsFalse(IsAcquired);
end;

function TWsSpscQueueTests.PublishMessage(const Len: Integer): PWsSlot;
begin
  const IsAcquired = FQueue.TryAcquire(Result);
  Assert.IsTrue(IsAcquired);
  Result.EnsureCapacity(Len);
  Result.Len := Len;
  FQueue.Publish;
end;

procedure TWsSpscQueueTests.ReleaseMessage;
begin
  var Msg: TWsMessage;
  const HasMessage = FQueue.TryPeek(Msg);
  Assert.IsTrue(HasMessage);
  FQueue.Release;
end;

procedure TWsSpscQueueTests.TryAcquire_QueuedBytesAtMaxBytes_ReturnsFalseUntilRelease;
begin
  PublishMessage(HalfMaxBytes);
  PublishMessage(HalfMaxBytes);

  var Slot: PWsSlot;
  const IsAcquiredAtLimit = FQueue.TryAcquire(Slot);
  ReleaseMessage;
  const IsAcquiredAfterRelease = FQueue.TryAcquire(Slot);

  Assert.IsFalse(IsAcquiredAtLimit);
  Assert.IsTrue(IsAcquiredAfterRelease);
end;

procedure TWsSpscQueueTests.TryAcquire_EmptyQueue_TakesMessageAboveMaxBytes;
begin
  PublishMessage(AboveMaxBytes);

  var Slot: PWsSlot;
  const IsAcquiredBehindIt = FQueue.TryAcquire(Slot);
  ReleaseMessage;
  const IsAcquiredWhenEmpty = FQueue.TryAcquire(Slot);

  Assert.IsFalse(IsAcquiredBehindIt);
  Assert.IsTrue(IsAcquiredWhenEmpty);
end;

procedure TWsSpscQueueTests.TryAcquire_ByteCountPastFourGigabytes_KeepsApplyingMaxBytes;
begin
  // The byte counters are native-sized and wrap on Win32; only their difference counts.
  for var Index := 1 to HugeCount do
  begin
    var Huge: PWsSlot;
    const IsAcquired = FQueue.TryAcquire(Huge);
    Assert.IsTrue(IsAcquired);
    Huge.Len := HugeLen;
    FQueue.Publish;
    ReleaseMessage;
  end;
  PublishMessage(HalfMaxBytes);

  var Slot: PWsSlot;
  const IsAcquiredBelowLimit = FQueue.TryAcquire(Slot);
  PublishMessage(HalfMaxBytes);
  const IsAcquiredAtLimit = FQueue.TryAcquire(Slot);

  Assert.IsTrue(IsAcquiredBelowLimit);
  Assert.IsFalse(IsAcquiredAtLimit);
end;

procedure TWsSpscQueueTests.Release_BufferWithinSlotShare_KeepsBuffer;
begin
  const Slot = PublishMessage(SlotShare);

  ReleaseMessage;

  Assert.AreEqual(SlotShare, Integer(Length(Slot.Buffer)));
end;

procedure TWsSpscQueueTests.Release_BufferAboveSlotShare_FreesBuffer;
begin
  const Slot = PublishMessage(SlotShare + 1);

  ReleaseMessage;

  Assert.AreEqual(0, Integer(Length(Slot.Buffer)));
end;

procedure TWsSpscQueueTests.Clear_UnreleasedBufferAboveSlotShare_FreesBuffer;
begin
  const Slot = PublishMessage(SlotShare + 1);

  FQueue.Clear;

  Assert.AreEqual(0, Integer(Length(Slot.Buffer)));
end;

procedure TWsSpscQueueTests.TryPeek_Empty_ReturnsFalse;
begin
  var Msg: TWsMessage;

  const HasMessage = FQueue.TryPeek(Msg);

  Assert.IsFalse(HasMessage);
end;

procedure TWsSpscQueueTests.WaitPeek_EmptyQueue_TimesOut;
begin
  var Msg: TWsMessage;

  const HasMessage = FQueue.WaitPeek(Msg, ShortWaitMs);

  Assert.IsFalse(HasMessage);
end;

procedure TWsSpscQueueTests.ProducerThread_ManyMessages_ArriveInOrder;
begin
  const Producer = TThread.CreateAnonymousThread(ProduceSequence);
  Producer.FreeOnTerminate := False;
  Producer.Start;
  try
    var Expected := 0;
    var IsOrdered := True;
    var Msg: TWsMessage;
    while (Expected < MessageCount) and FQueue.WaitPeek(Msg, WaitMs) do
    begin
      const Actual = PInteger(Msg.Payload)^;
      IsOrdered := IsOrdered and (Actual = Expected);
      FQueue.Release;
      Inc(Expected);
    end;

    Assert.IsTrue(IsOrdered);
    Assert.AreEqual(MessageCount, Expected);
  finally
    Producer.WaitFor;
    Producer.Free;
  end;
end;

end.
