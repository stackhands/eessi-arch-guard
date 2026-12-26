import ComparatorChallenges.Model

theorem syslog_round_trip (t : Target) :
    valid t = true → parseTarget (render t) = some t := by
  sorry

theorem pen_is_canonical (digits out : List Nat) :
    parsePen digits = some out → out ≠ [] ∧ out.head? ≠ some 0 := by
  sorry
