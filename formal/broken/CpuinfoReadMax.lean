def cpuinfoReadMax : Nat := 16 * 1024 * 1024

theorem cpuinfo_read_max_is_16_mib : cpuinfoReadMax = 16777215 := by
  decide
