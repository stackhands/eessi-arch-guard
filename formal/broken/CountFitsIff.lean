def i64Max : Nat := 9223372036854775807

def countFits : Option Nat → Bool
  | none => true
  | some n => decide (n < i64Max)

theorem countFits_iff : (countFits (some i64Max) = true ↔ i64Max ≤ i64Max) := by
  decide
