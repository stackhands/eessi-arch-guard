/-
  Data invariants for readCpuFlags in zig/guard.zig.
-/

def nl : UInt8 := 10

def cpuinfoReadMax : Nat := 16 * 1024 * 1024

def trimCpuinfo (raw : List UInt8) (sawPastCap : Bool) : List UInt8 :=
  if sawPastCap = false then
    raw
  else if raw.getLast? = some nl then
    raw
  else
    (raw.reverse.dropWhile (· != nl)).reverse

def readPrefix (file : List UInt8) : List UInt8 :=
  file.take cpuinfoReadMax

def sawPast (file : List UInt8) : Bool :=
  decide (file.length > cpuinfoReadMax)

def body (file : List UInt8) : List UInt8 :=
  trimCpuinfo (readPrefix file) (sawPast file)

def hasByte (xs : List UInt8) (b : UInt8) : Bool :=
  xs.any (· == b)

def cutSample : List UInt8 := [70, nl, 87, 88]
