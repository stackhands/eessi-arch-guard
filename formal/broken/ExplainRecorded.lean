inductive Recorded where
  | decision
  | environment
  deriving DecidableEq, Repr

def recordedField (wasNonEmpty : Bool) : Recorded :=
  if wasNonEmpty then Recorded.environment else Recorded.decision

theorem empty_recorded_field_is_environment : recordedField false = Recorded.environment := by
  decide

theorem present_recorded_field_is_decision : recordedField true = Recorded.decision := by
  decide

theorem recorded_field_any (wasNonEmpty : Bool) :
    recordedField wasNonEmpty = (if wasNonEmpty then Recorded.decision else Recorded.environment) := by
  rfl
