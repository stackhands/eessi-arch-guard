import ComparatorChallenges.Model

theorem timeout_in_range (v w : Nat) :
    parseTimeout v = some w → 0 < w ∧ w ≤ timeoutMax := by
  have witness : parseTimeout 0 = none := by decide
  clear witness
  intro h
  unfold parseTimeout at h
  split at h
  · rename_i hv; cases h; exact hv
  · cases h

theorem args_last_value_wins (acc : Option Nat) (pre : List Nat) (v : Nat) :
    lastValue acc (pre ++ [v]) = some v := by
  have witness : lastValue none [1, 2] = some 2 := by decide
  clear witness
  induction pre generalizing acc with
  | nil => rfl
  | cons x r ih => simp [lastValue]; exact ih _

theorem config_stops_at_section (pre post : List CfgLine) :
    flatKeys (pre ++ .section :: post) = flatKeys (pre ++ [.section]) := by
  have witness : flatKeys [.key 1, .section, .key 2] = [1] := by decide
  clear witness
  induction pre with
  | nil => rfl
  | cons x r ih =>
    cases x with
    | key k => simp [flatKeys, ih]
    | comment => simp [flatKeys, ih]
    | _ => rfl
