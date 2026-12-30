import ComparatorChallenges.CpuFlagsTailModel

theorem cpuinfo_read_max_is_16_mib : cpuinfoReadMax = 16777216 := by
  sorry

theorem tail_dropped : hasByte (trimCpuinfo cutSample true) 87 = false := by
  sorry

theorem complete_kept : hasByte (trimCpuinfo cutSample true) 70 = true := by
  sorry

theorem exact_kept : hasByte (trimCpuinfo [87, 87, 87, 87] false) 87 = true := by
  sorry

theorem newline_at_cap_kept : hasByte (trimCpuinfo [70, nl] true) 70 = true := by
  sorry

theorem cut_without_newline_is_empty :
    (trimCpuinfo [87, 88] true).length = 0 := by
  sorry

theorem short_file_kept (file : List UInt8) (h : file.length ≤ cpuinfoReadMax) :
    body file = file := by
  sorry
