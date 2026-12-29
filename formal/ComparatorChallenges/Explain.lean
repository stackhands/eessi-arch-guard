import ComparatorChallenges.ExplainModel

theorem explained_decision_is_guard_decision : explainAction false true = guardAction false true ∧ explainAction true false = guardAction true false ∧ explainAction false false = guardAction false false ∧ explainAction true true = guardAction true true := by
  sorry

theorem explained_decision_is_guard_decision_any (same restoreReady : Bool) :
    explainAction same restoreReady = guardAction same restoreReady := by
  sorry

theorem explain_strict_failed_exits_78 : strictStatus true true = 78 := by
  sorry

theorem explain_strict_status_any (failed strict : Bool) :
    strictStatus failed strict = (if failed && strict then 78 else 0) := by
  sorry

theorem empty_recorded_field_is_environment : recordedField false = Recorded.environment := by
  sorry

theorem present_recorded_field_is_decision : recordedField true = Recorded.decision := by
  sorry

theorem recorded_field_any (wasNonEmpty : Bool) :
    recordedField wasNonEmpty = (if wasNonEmpty then Recorded.decision else Recorded.environment) := by
  sorry
