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

theorem cpuinfo_read_max_is_16_mib : cpuinfoReadMax = 16777216 := by
  decide

theorem tail_dropped : hasByte (trimCpuinfo cutSample true) 87 = false := by
  decide

theorem complete_kept : hasByte (trimCpuinfo cutSample true) 70 = true := by
  decide

theorem exact_kept : hasByte (trimCpuinfo [87, 87, 87, 87] false) 87 = true := by
  decide

theorem newline_at_cap_kept : hasByte (trimCpuinfo [70, nl] true) 70 = true := by
  decide

theorem cut_without_newline_is_empty :
    (trimCpuinfo [87, 88] true).length = 0 := by
  decide

theorem short_file_kept (file : List UInt8) (h : file.length ≤ cpuinfoReadMax) :
    body file = file := by
  unfold body sawPast readPrefix trimCpuinfo
  have hsaw : decide (file.length > cpuinfoReadMax) = false := by
    simp [decide_eq_false_iff_not, Nat.not_lt, h]
  simp [hsaw, List.take_of_length_le h]
