def adjust (level : Option Int) (delta : Int32) : Int :=
  let sum := level.getD 0 + delta.toInt
  if sum < 0 then 0 else if sum >= 1000 then 1 else sum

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

theorem fragment_level_2147483649_ends_at_zero :
    shlvl (some 5) (Touch.set 2147483649) = 0 := by
  decide
