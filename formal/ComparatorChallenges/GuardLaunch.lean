import ComparatorChallenges.GuardLaunchModel

theorem executable_archdetect_is_direct : archdetectLaunch true = Launch.direct := by
  sorry

theorem plain_archdetect_goes_to_bash : archdetectLaunch false = Launch.bash := by
  sorry

theorem lmod_is_python : lmodMode = Mode.python := by
  sorry

theorem later_set_wins :
    lookup (applyChanges start [⟨1, some 11⟩, ⟨1, some 12⟩]) 1 = some 12 := by
  sorry

theorem unset_removes :
    lookup (applyChanges start [⟨2, none⟩]) 2 = none := by
  sorry

theorem untouched_stays :
    lookup (applyChanges start [⟨1, some 11⟩]) 2 = some 20 := by
  sorry
