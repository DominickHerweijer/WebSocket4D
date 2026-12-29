unit WebSocket4D.Socket.Linux.SigPipeCounter;

interface

uses
  Posix.Signal;

type
  /// Counts the SIGPIPE signals delivered to the process while an instance exists. Without a
  /// handler SIGPIPE ends the test program without a report; with one, a test can assert that none
  /// was raised. Destroy restores the previous handler. Use one instance at a time.
  TWsSigPipeCounter = class
  private
    FPrevious: sigaction_t;

    function GetCount: Integer;

  public
    constructor Create;
    destructor Destroy; override;

    /// Makes the calling thread receive SIGPIPE. A new thread inherits the signal mask of the
    /// thread that starts it, so without this call an earlier TLS test could hide a missing block.
    class procedure UnblockForThread; static;

    property Count: Integer read GetCount;
  end;

implementation

uses
  System.SysUtils;

var
  SignalCount: Integer;

procedure CountSignal(SignalNumber: Integer); cdecl;
begin
  AtomicIncrement(SignalCount);
end;

{ TWsSigPipeCounter }

constructor TWsSigPipeCounter.Create;
begin
  inherited Create;
  SignalCount := 0;
  var Action := Default(sigaction_t);
  Action._u.sa_handler := CountSignal;
  const ActionResult = sigaction(SIGPIPE, @Action, @FPrevious);
  CheckOSError(ActionResult);
end;

destructor TWsSigPipeCounter.Destroy;
begin
  sigaction(SIGPIPE, @FPrevious, nil);
  inherited;
end;

function TWsSigPipeCounter.GetCount: Integer;
begin
  Result := SignalCount;
end;

class procedure TWsSigPipeCounter.UnblockForThread;
begin
  var SignalSet: sigset_t;
  sigemptyset(SignalSet);
  sigaddset(SignalSet, SIGPIPE);
  pthread_sigmask(SIG_UNBLOCK, @SignalSet, nil);
end;

end.
