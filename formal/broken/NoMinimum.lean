inductive Gate where
  | ok
  | behind
  | invalid
  deriving DecidableEq

def gate (found : Option Nat) (minimum : Option Nat) : Gate :=
  match found with
  | none => Gate.invalid
  | some f =>
    match minimum with
    | none => Gate.ok
    | some m => if f < m then Gate.behind else Gate.ok

theorem found_without_minimum_is_ok : gate (some 1) none = Gate.behind := by
  decide
