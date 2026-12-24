inductive Launch where
  | direct
  | bash
  deriving DecidableEq, Repr

def archdetectLaunch (executable : Bool) : Launch :=
  if executable then Launch.direct else Launch.direct

theorem plain_archdetect_goes_to_bash : archdetectLaunch false = Launch.bash := by
  decide
