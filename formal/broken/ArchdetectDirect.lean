inductive Launch where
  | direct
  | bash
  deriving DecidableEq, Repr

def archdetectLaunch (executable : Bool) : Launch :=
  if executable then Launch.bash else Launch.bash

theorem executable_archdetect_is_direct : archdetectLaunch true = Launch.direct := by
  decide
