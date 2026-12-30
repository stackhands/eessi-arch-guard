inductive Mode where
  | python
  | bash
  deriving DecidableEq, Repr

def lmodMode : Mode := Mode.bash

theorem lmod_is_python : lmodMode = Mode.python := by
  decide
