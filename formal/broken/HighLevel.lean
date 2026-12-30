def adjust (level : Option Int) (delta : Int32) : Int :=
  let low := Int32.ofInt (level.getD 0)
  let sum := (low + delta).toInt
  if sum < 0 then 0 else sum

inductive Touch (α : Type) where
  | keep
  | clear
  | set (value : α)
  deriving DecidableEq, Repr

def afterSource (started : Int) (touch : Touch Int) : Option Int :=
  match touch with
  | Touch.keep => some started
  | Touch.clear => none
  | Touch.set value => some value

def shlvl (previous : Option Int) (touch : Touch Int) : Int :=
  adjust (afterSource (adjust previous 1) touch) (-1)

theorem high_level_resets :
    shlvl (some 999) Touch.keep = 0 := by
  decide
