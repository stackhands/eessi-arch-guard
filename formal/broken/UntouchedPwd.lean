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
  | Touch.keep, _ => Pwd.old
  | Touch.clear, _ => Pwd.absent
  | Touch.set _, _ => Pwd.set

def pwd (touch : Touch Unit) : Pwd :=
  pwdNamed touch false

theorem untouched_pwd_is_cwd :
    pwd Touch.keep = Pwd.cwd := by
  decide
