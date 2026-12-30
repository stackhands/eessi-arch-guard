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
  | Touch.keep, _ => Pwd.cwd
  | Touch.clear, _ => Pwd.absent
  | Touch.set _, _ => Pwd.set

theorem logical_pwd_stays :
    pwdNamed Touch.keep true = Pwd.logical := by
  decide
