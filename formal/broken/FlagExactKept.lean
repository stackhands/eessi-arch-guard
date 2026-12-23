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

theorem exact_file_dropped : hasByte (trimCpuinfo [87, 87, 87, 87] false) 87 = false := by
  decide
