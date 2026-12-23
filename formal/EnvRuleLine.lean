/-
  Data invariants for applyEnvRules in zig/main.zig and render in zig/envmap.zig.
-/

def prologMax : Nat := 4094

def exportFits (nameLen valueLen : Nat) : Bool :=
  7 + nameLen + 1 + valueLen + 1 ≤ prologMax

def unsetFits (nameLen : Nat) : Bool :=
  6 + nameLen + 1 ≤ prologMax

def nameLen : Nat := 1

def exactValue : Nat := prologMax - (7 + nameLen + 1 + 1)

def exactUnset : Nat := prologMax - 7

def keep (n : Nat) : Bool := n ≤ prologMax

def publish (acc : List Nat) (n : Nat) : List Nat :=
  if keep n then acc ++ [n] else acc

def ruled : List Nat :=
  publish (publish (publish [] 1) prologMax) (prologMax + 1)

theorem exact_export_kept : exportFits nameLen exactValue = true := by
  decide

theorem over_export_skipped : exportFits nameLen (exactValue + 1) = false := by
  decide

theorem exact_unset_kept : unsetFits exactUnset = true := by
  decide

theorem over_unset_skipped : unsetFits (exactUnset + 1) = false := by
  decide

theorem earlier_and_exact_stay : ruled = [1, prologMax] := by
  decide
