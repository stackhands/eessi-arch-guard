/-
  Wait bounds for recvFd, takeStatx, collectPipes, waitRanBound and runTermOnStat in tests/native_cases.zig.
-/

inductive Poll where
  | none
  | pollin
  | hup
  | err
  | nval
  deriving DecidableEq

inductive Recv where
  | blocked
  | took
  | skipped
  deriving DecidableEq

def kernelRecv (queued : Bool) : Recv :=
  if queued then .took else .blocked

def harnessRecv (p : Poll) : Recv :=
  match p with
  | .pollin => .took
  | .hup => .skipped
  | .err => .skipped
  | .nval => .skipped
  | .none => .skipped

def collectS : Nat := 15

def handoffS : Nat := 5

def reapS : Nat := 5

def killS : Nat := 1

def capWait (elapsed bound : Nat) : Nat :=
  if elapsed ≤ bound then elapsed else bound

def handoffDone (waited : Nat) (arrived : Bool) : Bool :=
  if arrived then true else waited ≥ handoffS

def reapDone (waited : Nat) (exited : Bool) : Nat :=
  if exited then (if waited ≤ reapS then waited else reapS) else reapS + killS

inductive Mode where
  | compare
  | plain
  deriving DecidableEq

inductive Note where
  | other
  | matched
  deriving DecidableEq

def termStatus (mode : Mode) (note : Note) : Nat :=
  match mode, note with
  | .compare, .other => 0
  | .compare, .matched => 2
  | .plain, .other => 15
  | .plain, .matched => 15

def signaled (mode : Mode) (note : Note) : Bool :=
  termStatus mode note != 0

def listenerHeld (watched : Bool) : Bool :=
  !watched

inductive Entry where
  | watched
  | missing
  deriving DecidableEq

def callerKilled : Entry → Bool
  | .watched => false
  | .missing => true

def collectKillsLive (e : Entry) (elapsed : Nat) : Bool :=
  !callerKilled e && elapsed > collectS
