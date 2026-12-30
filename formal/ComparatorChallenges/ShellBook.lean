import ComparatorChallenges.ShellBookModel

theorem untouched_level_returns :
    shlvl (some 5) Touch.keep = 5 := by
  sorry

theorem high_level_resets :
    shlvl (some 999) Touch.keep = 0 := by
  sorry

theorem sourced_level_drops :
    shlvl (some 5) (Touch.set 7) = 6 := by
  sorry

theorem cleared_level_is_zero :
    shlvl (some 5) Touch.clear = 0 := by
  sorry

theorem fragment_level_1001_ends_at_one :
    shlvl (some 5) (Touch.set 1001) = 1 := by
  sorry

theorem fragment_level_2147483648_ends_at_one :
    shlvl (some 5) (Touch.set 2147483648) = 1 := by
  sorry

theorem fragment_level_2147483649_ends_at_zero :
    shlvl (some 5) (Touch.set 2147483649) = 0 := by
  sorry

theorem untouched_pwd_is_cwd :
    pwd Touch.keep = Pwd.cwd := by
  sorry

theorem logical_pwd_stays :
    pwdNamed Touch.keep true = Pwd.logical := by
  sorry

theorem set_pwd_stays (namesDirectory : Bool) : pwdNamed (Touch.set ()) namesDirectory = Pwd.set := by
  sorry

theorem cleared_pwd_is_absent (namesDirectory : Bool) : pwdNamed Touch.clear namesDirectory = Pwd.absent := by
  sorry
