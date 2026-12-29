import ComparatorChallenges.EnvRuleLineModel

theorem exact_export_kept : exportFits nameLen exactValue = true := by
  sorry

theorem over_export_skipped : exportFits nameLen (exactValue + 1) = false := by
  sorry

theorem exact_unset_kept : unsetFits exactUnset = true := by
  sorry

theorem over_unset_skipped : unsetFits (exactUnset + 1) = false := by
  sorry

theorem earlier_and_exact_stay : ruled = [1, prologMax] := by
  sorry
