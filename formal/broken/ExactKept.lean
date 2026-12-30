def prologMax : Nat := 4094

def exportFits (nameLen valueLen : Nat) : Bool :=
  7 + nameLen + 1 + valueLen + 1 ≤ prologMax

def nameLen : Nat := 1

def exactValue : Nat := prologMax - (7 + nameLen + 1 + 1)

theorem exact_export_refused : exportFits nameLen exactValue = false := by
  decide
