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

theorem explained_decision_is_guard_decision : explainAction false true = guardAction false true ∧ explainAction true false = guardAction true false ∧ explainAction false false = guardAction false false ∧ explainAction true true = guardAction true true := by
  decide

theorem explained_decision_is_guard_decision_any (same restoreReady : Bool) :
    explainAction same restoreReady = guardAction same restoreReady := by
  rfl

def strictStatus (failed strict : Bool) : Nat :=
  if failed && strict then 78 else 0

theorem explain_strict_failed_exits_78 : strictStatus true true = 78 := by
  decide

theorem explain_strict_status_any (failed strict : Bool) :
    strictStatus failed strict = (if failed && strict then 78 else 0) := by
  rfl

inductive Recorded where
  | decision
  | environment
  deriving DecidableEq, Repr

def recordedField (wasNonEmpty : Bool) : Recorded :=
  if wasNonEmpty then Recorded.decision else Recorded.environment

theorem empty_recorded_field_is_environment : recordedField false = Recorded.environment := by
  decide

theorem present_recorded_field_is_decision : recordedField true = Recorded.decision := by
  decide

theorem recorded_field_any (wasNonEmpty : Bool) :
    recordedField wasNonEmpty = (if wasNonEmpty then Recorded.decision else Recorded.environment) := by
  rfl
