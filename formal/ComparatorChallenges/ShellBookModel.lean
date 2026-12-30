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
