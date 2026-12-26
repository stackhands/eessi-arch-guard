import ComparatorChallenges.Model

theorem fuzz_step_is_safe : fuzzMode = .safe := by
  sorry

theorem fuzz_step_is_bounded : 0 < fuzzLimit ∧ fuzzLimit ≤ 1000000 := by
  sorry

theorem debug_lane_keeps_traces : keepsTraces debugLane = true := by
  sorry
