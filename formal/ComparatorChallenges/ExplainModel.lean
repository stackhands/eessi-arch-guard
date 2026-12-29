/-
  Models explainAction, guardAction, explainExit and viewOf in zig/explain.zig.
-/

inductive Stack where
  | reload
  | keep
  deriving DecidableEq, Repr

def guardAction (same restoreReady : Bool) : Stack :=
  if same || !restoreReady then Stack.keep else Stack.reload

def explainAction (same restoreReady : Bool) : Stack :=
  guardAction same restoreReady

def strictStatus (failed strict : Bool) : Nat :=
  if failed && strict then 78 else 0

inductive Recorded where
  | decision
  | environment
  deriving DecidableEq, Repr

def recordedField (wasNonEmpty : Bool) : Recorded :=
  if wasNonEmpty then Recorded.decision else Recorded.environment
