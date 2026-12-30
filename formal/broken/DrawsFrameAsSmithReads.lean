inductive Store where
  | file
  | source
  deriving DecidableEq, Repr

structure Seed where
  store : Store
  bytes : List Nat
  deriving DecidableEq, Repr

def moveToSource (s : Seed) : Seed :=
  ⟨.source, s.bytes⟩

def seedBytes (s : Seed) : List Nat :=
  match s.store with
  | .file => s.bytes
  | .source => s.bytes

def leBytes (width n : Nat) : List Nat :=
  match width with
  | 0 => []
  | w + 1 => n % 256 :: leBytes w (n / 256)

inductive Draw where
  | eos (stop : Bool)
  | int (v : Nat)
  | slice (xs : List Nat)
  deriving DecidableEq, Repr

def frame (d : Draw) : List Nat :=
  match d with
  | .eos stop => [if stop then 1 else 0]
  | .int v => leBytes 4 v
  | .slice xs => leBytes 4 xs.length ++ xs

def draws (ds : List Draw) : List Nat :=
  ds.flatMap frame

def whole (framed limit : Nat) : Bool :=
  decide (framed ≤ limit)

def replayed (unread : Nat) : Bool :=
  unread == 0

inductive FileName where
  | plain
  | binary
  deriving DecidableEq, Repr

inductive Content where
  | text
  | binary
  deriving DecidableEq, Repr

structure CorpusFile where
  name : FileName
  content : Content
  deriving DecidableEq, Repr

def checkFile (f : CorpusFile) : Bool :=
  match f.name, f.content with
  | .binary, _ => false
  | .plain, .binary => false
  | .plain, .text => true

def checkDir (dir : Option (List CorpusFile)) : Bool :=
  match dir with
  | none => true
  | some files => files.all checkFile

def stepsRun (steps : Nat) (dir : Option (List CorpusFile)) : List Bool :=
  List.replicate steps (checkDir dir)

def sample : List Nat := [2, 0, 0, 0, 51, 48]

def good : CorpusFile := ⟨.plain, .text⟩

theorem draws_frame_as_smith_reads :
    draws [.eos false, .int 514, .slice [97], .eos true] = [0, 2, 2, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 97, 1] := by
  decide
