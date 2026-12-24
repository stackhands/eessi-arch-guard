/-
  Data invariants for runArchdetect and applyLmod in zig/guard.zig.
-/

inductive Launch where
  | direct
  | bash
  deriving DecidableEq, Repr

def archdetectLaunch (executable : Bool) : Launch :=
  if executable then Launch.direct else Launch.bash

inductive Mode where
  | python
  | bash
  deriving DecidableEq, Repr

def lmodMode : Mode := Mode.python

structure Change where
  name : Nat
  value : Option Nat
  deriving DecidableEq, Repr

abbrev Env := List (Nat × Nat)

def lookup (env : Env) (name : Nat) : Option Nat :=
  match env.find? (fun pair => pair.1 == name) with
  | some pair => some pair.2
  | none => none

def dropName (env : Env) (name : Nat) : Env :=
  env.filter (fun pair => pair.1 != name)

def applyOne (env : Env) (change : Change) : Env :=
  match change.value with
  | some value => (change.name, value) :: dropName env change.name
  | none => dropName env change.name

def applyChanges (env : Env) (changes : List Change) : Env :=
  changes.foldl applyOne env

def start : Env := [(1, 10), (2, 20)]

theorem executable_archdetect_is_direct : archdetectLaunch true = Launch.direct := by
  decide

theorem plain_archdetect_goes_to_bash : archdetectLaunch false = Launch.bash := by
  decide

theorem lmod_is_python : lmodMode = Mode.python := by
  decide

theorem later_set_wins :
    lookup (applyChanges start [⟨1, some 11⟩, ⟨1, some 12⟩]) 1 = some 12 := by
  decide

theorem unset_removes :
    lookup (applyChanges start [⟨2, none⟩]) 2 = none := by
  decide

theorem untouched_stays :
    lookup (applyChanges start [⟨1, some 11⟩]) 2 = some 20 := by
  decide
