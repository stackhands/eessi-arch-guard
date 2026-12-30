def prologMax : Nat := 4094

def unsetFits (nameLen : Nat) : Bool :=
  6 + nameLen + 1 ≤ prologMax

def exactUnset : Nat := prologMax - 7

theorem exact_unset_kept : unsetFits exactUnset = false := by
  decide
