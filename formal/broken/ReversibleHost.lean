inductive Host where
  | plain
  | colon
  | bracket
  | both
  deriving DecidableEq, Repr

def bracketed (h : Host) : Bool :=
  match h with
  | .colon => true
  | .both => true
  | .plain => false
  | .bracket => false

def hasClose (h : Host) : Bool :=
  match h with
  | .bracket => true
  | .both => true
  | .plain => false
  | .colon => false

def acceptHost (h : Host) : Bool :=
  match h with
  | .both => true
  | .plain => true
  | .colon => true
  | .bracket => true

theorem reversible_host (h : Host) :
    acceptHost h = true ↔ h ≠ .both := by
  have witness : acceptHost .both = false := by decide
  clear witness
  cases h <;> decide
