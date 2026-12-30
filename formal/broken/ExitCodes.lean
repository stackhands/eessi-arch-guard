inductive Gate where
  | ok
  | behind
  | invalid
  deriving DecidableEq

def exitOf : Gate → Nat
  | Gate.ok => 0
  | Gate.behind => 1
  | Gate.invalid => 2

theorem exit_codes : exitOf Gate.ok = 1 := by
  decide
