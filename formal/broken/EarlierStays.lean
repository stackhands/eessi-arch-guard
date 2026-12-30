def prologMax : Nat := 4094

def keep (n : Nat) : Bool := n ≤ prologMax

def publish (acc : List Nat) (n : Nat) : List Nat :=
  if keep n then acc ++ [n] else acc

def ruled : List Nat :=
  publish (publish (publish [] 1) prologMax) (prologMax + 1)

theorem earlier_dropped : ruled = [prologMax] := by
  decide
