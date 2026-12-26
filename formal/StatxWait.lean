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

theorem recv_blocks_when_idle : kernelRecv false = .blocked ∧ harnessRecv .none = .skipped := by
  decide

theorem hung_listener_drops : harnessRecv .hup = .skipped ∧ harnessRecv .err = .skipped ∧ harnessRecv .nval = .skipped := by
  decide

theorem ready_receives : harnessRecv .pollin = .took ∧ kernelRecv true = .took := by
  decide

def collectS : Nat := 15

def handoffS : Nat := 5

def reapS : Nat := 5

def killS : Nat := 1

def capWait (elapsed bound : Nat) : Nat :=
  if elapsed ≤ bound then elapsed else bound

theorem wait_stays_in_bound : capWait (collectS + 3) collectS = collectS := by
  decide

def handoffDone (waited : Nat) (arrived : Bool) : Bool :=
  if arrived then true else waited ≥ handoffS

theorem handoff_ends_without_fd : handoffDone handoffS false = true ∧ handoffDone (handoffS - 1) false = false := by
  decide

def reapDone (waited : Nat) (exited : Bool) : Nat :=
  if exited then (if waited ≤ reapS then waited else reapS) else reapS + killS

theorem reap_ends_after_kill : reapDone (reapS + 100) false = reapS + killS ∧ reapDone (reapS + 100) true = reapS := by
  decide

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

theorem watched_stat_signals : signaled .compare .matched = true := by
  decide

theorem compare_match_exits_two : termStatus .compare .matched = 2 := by
  decide

theorem plain_other_dies_by_term : termStatus .plain .other = 15 := by
  decide

theorem compare_other_stays_quiet : termStatus .compare .other = 0 := by
  decide

def listenerHeld (watched : Bool) : Bool :=
  !watched

theorem watched_closes_listener : listenerHeld true = false ∧ listenerHeld false = true := by
  decide

inductive Entry where
  | watched
  | missing
  deriving DecidableEq

def callerKilled : Entry → Bool
  | .watched => false
  | .missing => true

def collectKillsLive (e : Entry) (elapsed : Nat) : Bool :=
  !callerKilled e && elapsed > collectS

theorem missing_listener_is_already_killed : collectKillsLive .missing (collectS + 5) = false ∧ collectKillsLive .watched (collectS + 5) = true := by
  decide
