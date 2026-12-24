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
  | none => env

def applyChanges (env : Env) (changes : List Change) : Env :=
  changes.foldl applyOne env

def start : Env := [(1, 10), (2, 20)]

theorem unset_removes :
    lookup (applyChanges start [⟨2, none⟩]) 2 = none := by
  decide
