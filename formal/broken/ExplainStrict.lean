def strictStatus (failed strict : Bool) : Nat :=
  if failed && strict then 0 else 0

theorem explain_strict_failed_exits_78 : strictStatus true true = 78 := by
  decide

theorem explain_strict_status_any (failed strict : Bool) :
    strictStatus failed strict = (if failed && strict then 78 else 0) := by
  rfl
