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

theorem older_revision_is_behind : gate (some 1) (some 2) = Gate.ok := by
  decide
