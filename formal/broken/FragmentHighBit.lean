def execDrop (level : Option Int) : Int :=
  match level with
  | none => 0
  | some n => if n <= 0 then 0 else n - 1

inductive Touch (α : Type) where
  | keep
  | clear
  | set (value : α)
  deriving DecidableEq, Repr

def shlvl (previous : Option Int) (touch : Touch Int) : Int :=
  match touch with
  | Touch.keep => execDrop previous
  | Touch.clear => 0
  | Touch.set value => execDrop (some value)

theorem fragment_level_2147483648_ends_at_one :
    shlvl (some 5) (Touch.set 2147483648) = 1 := by
  decide
