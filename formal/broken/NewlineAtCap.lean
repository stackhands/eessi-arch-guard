def nl : UInt8 := 10

def trimCpuinfo (raw : List UInt8) (sawPastCap : Bool) : List UInt8 :=
  if sawPastCap = false then
    raw
  else if raw.getLast? = some nl then
    raw
  else
    (raw.reverse.dropWhile (· != nl)).reverse

def hasByte (xs : List UInt8) (b : UInt8) : Bool :=
  xs.any (· == b)

theorem newline_at_cap_kept : hasByte (trimCpuinfo [70, nl] true) 70 = false := by
  decide
