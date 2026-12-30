inductive Release where
  | bash52
  | bash53
  deriving DecidableEq, Repr

def space (b : Nat) : Bool :=
  b == 32 || (decide (9 ≤ b) && decide (b ≤ 13))

def trailingSpace (r : Release) (b : Nat) : Bool :=
  match r with
  | .bash52 => b == 32 || b == 9
  | .bash53 => space b

def digit (b : Nat) : Bool :=
  decide (48 ≤ b) && decide (b ≤ 57)

def digitsOf (xs : List Nat) : List Nat :=
  xs.takeWhile digit

def valueOf (ds : List Nat) : Nat :=
  ds.foldl (fun acc d => acc * 10 + (d - 48)) 0

def unsigned (r : Release) (negative : Bool) (xs : List Nat) : Option Int :=
  let ds := digitsOf xs
  let rest := xs.drop ds.length
  let v := valueOf ds
  if ds.isEmpty || decide (v > 9223372036854775807) || !rest.all (trailingSpace r) then none
  else if negative then some (-(v : Int))
  else some (v : Int)

def bashNumber (r : Release) (raw : List Nat) : Option Int :=
  match raw.dropWhile space with
  | 43 :: xs => unsigned r false xs
  | 45 :: xs => unsigned r true xs
  | xs => unsigned r false xs

def releaseOf (major minor : Nat) : Release :=
  if decide (major > 5) || (major == 5 && decide (minor ≥ 3)) then .bash53 else .bash52

def hostRelease (version : Option (Nat × Nat)) : Release :=
  match version with
  | some (major, minor) => releaseOf major minor
  | none => .bash52

def hostNumber (version : Option (Nat × Nat)) (raw : List Nat) : Option Int :=
  bashNumber (hostRelease version) raw

def readsHost (raw : List Nat) : Bool :=
  bashNumber .bash52 raw != bashNumber .bash53 raw

def chosen (version : Option (Nat × Nat)) (raw : List Nat) : Option Int :=
  bashNumber .bash52 raw

def five : List Nat := [53]

def withTail (tail : List Nat) : List Nat := five ++ tail

theorem host_read_only_on_difference :
    readsHost five = false ∧ readsHost (withTail [32]) = false ∧ readsHost (withTail [10]) = true ∧
      chosen (some (5, 3)) (withTail [10]) = some 5 ∧ chosen (some (5, 2)) (withTail [10]) = none := by
  decide
