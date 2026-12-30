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

def cutSample : List UInt8 := [70, nl, 87, 88]

theorem complete_lost : hasByte (trimCpuinfo cutSample true) 70 = false := by
  decide
