/-
  Data invariants for the SHLVL and PWD bookkeeping of applyLmod,
  adjustLevel and namesWorkingDirectory in zig/guard.zig.
-/

import ComparatorChallenges.ShellBookModel

theorem untouched_level_returns :
    shlvl (some 5) Touch.keep = 5 := by
  decide

theorem high_level_resets :
    shlvl (some 999) Touch.keep = 0 := by
  decide

theorem sourced_level_drops :
    shlvl (some 5) (Touch.set 7) = 6 := by
  decide

theorem cleared_level_is_zero :
    shlvl (some 5) Touch.clear = 0 := by
  decide

theorem fragment_level_1001_ends_at_one :
    shlvl (some 5) (Touch.set 1001) = 1 := by
  decide

theorem fragment_level_2147483648_ends_at_one :
    shlvl (some 5) (Touch.set 2147483648) = 1 := by
  decide

theorem fragment_level_2147483649_ends_at_zero :
    shlvl (some 5) (Touch.set 2147483649) = 0 := by
  decide

theorem untouched_pwd_is_cwd :
    pwd Touch.keep = Pwd.cwd := by
  decide

theorem logical_pwd_stays :
    pwdNamed Touch.keep true = Pwd.logical := by
  decide

theorem set_pwd_stays (namesDirectory : Bool) : pwdNamed (Touch.set ()) namesDirectory = Pwd.set := by cases namesDirectory <;> decide

theorem cleared_pwd_is_absent (namesDirectory : Bool) : pwdNamed Touch.clear namesDirectory = Pwd.absent := by cases namesDirectory <;> decide
