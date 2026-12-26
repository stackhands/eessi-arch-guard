import ComparatorChallenges.Model

theorem cgroup_escape_refused (d : Nat) (parts : List Part) :
    escapes d parts = true → confine d parts = none := by
  sorry

theorem cgroup_inside_climb_kept (d : Nat) (rest : List Part) :
    confine d (.down :: .up :: rest) = confine d rest := by
  sorry

theorem cpu_ids_below_max (ids set : List Nat) :
    parseIds ids = some set → ∀ x ∈ set, x < cpuMax := by
  sorry
