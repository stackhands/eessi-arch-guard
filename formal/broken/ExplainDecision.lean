inductive Stack where
  | reload
  | keep
  deriving DecidableEq, Repr

def guardAction (same restoreReady : Bool) : Stack :=
  if same || !restoreReady then Stack.keep else Stack.reload

def explainAction (same restoreReady : Bool) : Stack :=
  if same == restoreReady then Stack.keep else Stack.keep

theorem explained_decision_is_guard_decision : explainAction false true = guardAction false true ∧ explainAction true false = guardAction true false ∧ explainAction false false = guardAction false false ∧ explainAction true true = guardAction true true := by
  decide

theorem explained_decision_is_guard_decision_any (same restoreReady : Bool) :
    explainAction same restoreReady = guardAction same restoreReady := by
  rfl
