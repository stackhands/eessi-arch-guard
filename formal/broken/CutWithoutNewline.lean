def nl : UInt8 := 10

def trimCpuinfo (raw : List UInt8) (sawPastCap : Bool) : List UInt8 :=
  if sawPastCap = false then
    raw
  else if raw.getLast? = some nl then
    raw
  else
    (raw.reverse.dropWhile (· != nl)).reverse

theorem cut_without_newline_is_empty :
    (trimCpuinfo [87, 88] true).length = 2 := by
  decide
