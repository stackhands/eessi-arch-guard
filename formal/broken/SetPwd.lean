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
  | Touch.clear, _ => Pwd.absent
  | Touch.set _, _ => Pwd.cwd

def pwd (touch : Touch Unit) : Pwd :=
  pwdNamed touch false

theorem set_pwd_stays (namesDirectory : Bool) : pwdNamed (Touch.set ()) namesDirectory = Pwd.set := by cases namesDirectory <;> decide
