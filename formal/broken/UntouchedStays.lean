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
  | some value => (change.name, value) :: dropName (dropName env change.name) 2
  | none => dropName env change.name

def applyChanges (env : Env) (changes : List Change) : Env :=
  changes.foldl applyOne env

def start : Env := [(1, 10), (2, 20)]

theorem untouched_stays :
    lookup (applyChanges start [⟨1, some 11⟩]) 2 = some 20 := by
  decide
