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

theorem short_file_kept : body [87, 88] = [] := by
  decide
