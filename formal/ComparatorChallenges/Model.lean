/-
  Shared vocabulary for the fuzz input theorems.
  fuzzMode, fuzzLimit and debugLane model the fuzz and unit-debug steps in build.zig.
  confine models confinedDir and cgroupCpusFrom in zig/guard.zig.
  parseIds models parseCpuSpec in zig/guard.zig.
  parseTimeout models parseTimeout in zig/main.zig.
  lastValue models parseArgs in zig/main.zig.
  flatKeys models parseConfigBytes in zig/main.zig.
  render and parseTarget model formatTarget and parseTarget in zig/syslog.zig.
  acceptHost models the host parseTarget returns.
  parsePen models parsePen in zig/syslog.zig.
  compact and commas model compactJsonLine and pythonJsonCommas in zig/jsonline.zig.
  fromEnvp models fromEnvp in zig/envmap.zig.
  splitLines models splitLines in zig/text.zig.
  lowerAscii models lower in zig/pylower.zig.
-/

inductive Mode where
  | debug
  | safe
  | fast
  | small
  deriving DecidableEq, Repr

def fuzzMode : Mode := .safe

def fuzzLimit : Nat := 1000

structure Lane where
  mode : Mode
  strip : Bool
  deriving DecidableEq, Repr

def debugLane : Lane := ⟨.debug, false⟩

def keepsTraces (l : Lane) : Bool := l.mode == .debug && !l.strip

inductive Part where
  | down
  | here
  | up
  | nul
  deriving DecidableEq, Repr

def confine : Nat → List Part → Option Nat
  | d, [] => some d
  | d, .down :: r => confine (d + 1) r
  | d, .here :: r => confine d r
  | 0, .up :: _ => none
  | d + 1, .up :: r => confine d r
  | _, .nul :: _ => none

def escapes : Nat → List Part → Bool
  | _, [] => false
  | d, .down :: r => escapes (d + 1) r
  | d, .here :: r => escapes d r
  | 0, .up :: _ => true
  | d + 1, .up :: r => escapes d r
  | _, .nul :: _ => true

def cpuMax : Nat := 4096

def parseIds : List Nat → Option (List Nat)
  | [] => some []
  | i :: r =>
    if i < cpuMax then
      match parseIds r with
      | some rest => some (i :: rest)
      | none => none
    else none

def timeoutMax : Nat := 2147483

def parseTimeout (v : Nat) : Option Nat :=
  if 0 < v ∧ v ≤ timeoutMax then some v else none

def lastValue (acc : Option Nat) : List Nat → Option Nat
  | [] => acc
  | v :: r => lastValue (some v) r

inductive CfgLine where
  | key (k : Nat)
  | comment
  | section
  deriving DecidableEq, Repr

def flatKeys : List CfgLine → List Nat
  | [] => []
  | .key k :: r => k :: flatKeys r
  | .comment :: r => flatKeys r
  | .section :: _ => []

inductive Scheme where
  | unix
  | journal
  | udp
  | tcp
  deriving DecidableEq, Repr

structure Target where
  scheme : Scheme
  host : Nat
  port : Nat
  deriving DecidableEq, Repr

inductive Tok where
  | scheme (s : Scheme)
  | host (h : Nat)
  | port (p : Nat)
  deriving DecidableEq, Repr

def render (t : Target) : List Tok := [.scheme t.scheme, .host t.host, .port t.port]

def parseTarget : List Tok → Option Target
  | [.scheme s, .host h, .port p] =>
    match s with
    | .unix => if p = 0 then some ⟨s, h, p⟩ else none
    | .journal => if p = 0 then some ⟨s, h, p⟩ else none
    | .udp => if 0 < p ∧ p ≤ 65535 then some ⟨s, h, p⟩ else none
    | .tcp => if 0 < p ∧ p ≤ 65535 then some ⟨s, h, p⟩ else none
  | _ => none

def valid (t : Target) : Bool :=
  match t.scheme with
  | .unix => t.port == 0
  | .journal => t.port == 0
  | .udp => decide (0 < t.port ∧ t.port ≤ 65535)
  | .tcp => decide (0 < t.port ∧ t.port ≤ 65535)

def parsePen (digits : List Nat) : Option (List Nat) :=
  let rest := digits.dropWhile (· == 0)
  if digits.length ≤ 20 ∧ rest ≠ [] then some rest else none

inductive J where
  | space
  | comma
  | colon
  | quote
  | plain
  deriving DecidableEq, Repr

def compactGo : Bool → List J → List J
  | _, [] => []
  | true, .quote :: r => .quote :: compactGo false r
  | true, x :: r => x :: compactGo true r
  | false, .quote :: r => .quote :: compactGo true r
  | false, .space :: r => compactGo false r
  | false, x :: r => x :: compactGo false r

def compact (xs : List J) : List J := compactGo false xs

def commasGo : Bool → List J → List J
  | _, [] => []
  | true, .quote :: r => .quote :: commasGo false r
  | true, x :: r => x :: commasGo true r
  | false, .quote :: r => .quote :: commasGo true r
  | false, .comma :: r => .comma :: .space :: commasGo false r
  | false, .colon :: r => .colon :: .space :: commasGo false r
  | false, x :: r => x :: commasGo false r

def commas (xs : List J) : List J := commasGo false xs

abbrev Entry := Nat × Nat

def lookup (k : Nat) : List Entry → Option Nat
  | [] => none
  | (n, v) :: r => if n = k then some v else lookup k r

def fromEnvp : List Entry → List Entry
  | [] => []
  | e :: r => e :: (fromEnvp r).filter (fun x => x.1 != e.1)

inductive L where
  | ch (c : Nat)
  | lf
  | cr
  deriving DecidableEq, Repr

def splitGo : List L → List L → Bool → List (List L)
  | [], cur, _ => if cur.isEmpty then [] else [cur.reverse]
  | .ch c :: r, cur, _ => splitGo r (.ch c :: cur) false
  | .lf :: r, cur, true => splitGo r cur false
  | .lf :: r, cur, false => cur.reverse :: splitGo r [] false
  | .cr :: r, cur, _ => cur.reverse :: splitGo r [] true

def splitLines (xs : List L) : List (List L) := splitGo xs [] false

def isEnd : L → Bool
  | .ch _ => false
  | _ => true

def lowerByte (b : Nat) : Nat := if 65 ≤ b ∧ b ≤ 90 then b + 32 else b

def lowerAscii (bs : List Nat) : List Nat := bs.map lowerByte

inductive Host where
  | plain
  | colon
  | bracket
  | both
  deriving DecidableEq, Repr

def bracketed (h : Host) : Bool :=
  match h with
  | .colon => true
  | .both => true
  | .plain => false
  | .bracket => false

def hasClose (h : Host) : Bool :=
  match h with
  | .bracket => true
  | .both => true
  | .plain => false
  | .colon => false

def acceptHost (h : Host) : Bool :=
  !(bracketed h && hasClose h)
