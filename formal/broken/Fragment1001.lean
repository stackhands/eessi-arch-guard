def adjust (level : Option Int) (delta : Int32) : Int :=
  let low := Int32.ofInt (level.getD 0)
  let sum := (low + delta).toInt
  if sum < 0 then 0 else if delta == 1 && sum >= 1000 then 1 else sum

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

theorem fragment_level_1001_ends_at_one :
    shlvl (some 5) (Touch.set 1001) = 1 := by
  decide
