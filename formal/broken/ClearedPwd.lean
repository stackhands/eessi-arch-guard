inductive Touch (α : Type) where
  | keep
  | clear
  | set (value : α)
  deriving DecidableEq, Repr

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
  | Touch.clear, _ => Pwd.cwd
  | Touch.set _, _ => Pwd.set

def pwd (touch : Touch Unit) : Pwd :=
  pwdNamed touch false

theorem cleared_pwd_is_absent (namesDirectory : Bool) : pwdNamed Touch.clear namesDirectory = Pwd.absent := by cases namesDirectory <;> decide
