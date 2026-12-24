/-
  Data invariants for the SHLVL and PWD bookkeeping of applyLmod,
  adjustLevel and namesWorkingDirectory in zig/guard.zig.
-/

/-- Bash `adjust_shell_level`: the low 32 bits of the level, or 0 when it is unreadable,
plus `delta` with 32-bit wrap. A negative sum becomes 0, and a sum of 1000 or more becomes 1. -/
def adjust (level : Option Int) (delta : Int32) : Int :=
  let low := Int32.ofInt (level.getD 0)
  let sum := (low + delta).toInt
  if sum < 0 then 0 else if sum >= 1000 then 1 else sum

/-- Lmod's python output may replace SHLVL. `keep` means the name was not mentioned. -/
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

theorem untouched_level_returns :
    shlvl (some 5) Touch.keep = 5 := by
  decide

theorem high_level_resets :
    shlvl (some 999) Touch.keep = 0 := by
  decide

theorem sourced_level_drops :
    shlvl (some 5) (Touch.set 7) = 6 := by
  decide

theorem cleared_level_is_zero :
    shlvl (some 5) Touch.clear = 0 := by
  decide

theorem fragment_level_1001_ends_at_one :
    shlvl (some 5) (Touch.set 1001) = 1 := by
  decide

theorem fragment_level_2147483648_ends_at_one :
    shlvl (some 5) (Touch.set 2147483648) = 1 := by
  decide

theorem fragment_level_2147483649_ends_at_zero :
    shlvl (some 5) (Touch.set 2147483649) = 0 := by
  decide

inductive Pwd where
  | old
  | cwd
  | logical
  | set
  | absent
  deriving DecidableEq, Repr

def pwdNamed (touch : Touch Unit) (namesDirectory : Bool) : Pwd :=
  match touch, namesDirectory with
  | Touch.keep, true => Pwd.logical
  | Touch.keep, false => Pwd.cwd
  | Touch.clear, _ => Pwd.absent
  | Touch.set _, _ => Pwd.set

def pwd (touch : Touch Unit) : Pwd :=
  pwdNamed touch false

theorem untouched_pwd_is_cwd :
    pwd Touch.keep = Pwd.cwd := by
  decide

theorem logical_pwd_stays :
    pwdNamed Touch.keep true = Pwd.logical := by
  decide

theorem set_pwd_stays (namesDirectory : Bool) : pwdNamed (Touch.set ()) namesDirectory = Pwd.set := by cases namesDirectory <;> decide

theorem cleared_pwd_is_absent (namesDirectory : Bool) : pwdNamed Touch.clear namesDirectory = Pwd.absent := by cases namesDirectory <;> decide
