import ComparatorChallenges.Model

theorem timeout_in_range (v w : Nat) :
    parseTimeout v = some w → 0 < w ∧ w ≤ timeoutMax := by
  sorry

theorem args_last_value_wins (acc : Option Nat) (pre : List Nat) (v : Nat) :
    lastValue acc (pre ++ [v]) = some v := by
  sorry

theorem config_stops_at_section (pre post : List CfgLine) :
    flatKeys (pre ++ .section :: post) = flatKeys (pre ++ [.section]) := by
  sorry
