# Formal coverage

`zig build formal -Dtla2tools=/path/to/tla2tools.jar` runs every check on this page.
It needs `lean` from elan and `java`.
`-Dtla2tools=/path/to/tla2tools.jar` names `tla2tools.jar`.
`formal/lean-toolchain` pins `leanprover/lean4:v4.34.1`.
elan reads that pin from `formal/`.
The first Lean run needs the network to install that toolchain.
The Lean 4 file `formal/SiteCheck.lean` covers `gate` and `countFits` in `zig/sitetools.zig`.
A missing revision is invalid.
An older revision is behind.
A revision that meets the minimum is ok.
A found revision with an absent minimum is ok.
An absent count fits.
A count past a signed 64-bit integer exceeds that bound.
`exitOf` is 0, 1, or 2 for ok, behind, and invalid.
The Temporal Logic of Actions model `formal/SiteCheck.tla` covers `runMountImpl` and `finishMount` in `zig/sitetools.zig`.
`OneJsonLine` requires the JSON report to be one line.
A missing site or software-stack input is a usage error under `MissingInputIsUsage`.
`TableNeedsInputs` allows the mount table to be read only after both inputs are present.
`formal/SiteCheck.cfg` assigns the values those functions use.
`formal/SiteCheck-broken.cfg` writes two JSON lines.
On that config the model checker must report a violation of `OneJsonLine`.
`formal/SiteCheck-broken-usage.cfg` reports a missing input as success.
That run must report a violation of `MissingInputIsUsage`.
`formal/SiteCheck-broken-table.cfg` reads the mount table with an input missing.
The checker must then report a violation of `TableNeedsInputs`.
Nine files in `formal/broken` each state one theorem from `formal/SiteCheck.lean` the wrong way.
`formal/broken/CountFitsIff.lean` refuses a count of `i64Max`, and `countFits_iff` fails.
`lean` must reject each of them.
Each Lean command runs in `formal/`.
One `lean --version` run in that directory finishes before the other Lean checks.
That run must report Lean 4.34.1.
Each broken Lean file must say that its claim is false.
Each broken Temporal Logic of Actions config must name the invariant it violates.

`formal/EnvRuleLine.lean` covers `applyEnvRules` in `zig/main.zig` and `render` in `zig/envmap.zig`.
A prolog export of 4094 bytes, newline included, is kept.
A prolog export of 4095 bytes is left out.
An unset line uses the same two bounds.
An earlier published length stays when a later length is left out.
The Temporal Logic of Actions model `formal/EnvRuleLine.tla` covers the same two functions.

Max stands for the Slurm 17.11 read of 4094 bytes.
`formal/EnvRuleLine.cfg` sets Max to 4.
The queue is the lengths 1, Max, and Max + 1.
Lean uses 4094 itself.
A length equal to the limit is kept.
`zig build formal` runs that config.
The same step runs Lean in `formal/`, so `formal/lean-toolchain` selects Lean 4.34.1.
One `lean --version` run finishes before any Lean file is checked.

`formal/EnvRuleLine-broken-exact.cfg` sets `RefuseAtLimit = TRUE`.
A length equal to Max is left out.
The model checker reports a violation of `ExactKept`.
`OverSkipped` and `EarlierStays` hold on that run.
The published queue is the length 1.

`formal/EnvRuleLine-broken-over.cfg` sets `AcceptOver = TRUE`.
The length Max + 1 is published.
The model checker reports a violation of `OverSkipped`.
`ExactKept` and `EarlierStays` hold on that run.
The published queue is 1, Max, and Max + 1.

`formal/EnvRuleLine-broken-earlier.cfg` sets `DropEarlier = TRUE`.
The length Max + 1 clears the earlier length 1 and is not itself published.
The model checker reports a violation of `EarlierStays`.
`ExactKept` and `OverSkipped` hold on that run.
The published queue is Max.

`formal/broken/ExactKept.lean` claims the 4094-byte export is refused.
Lean rejects that claim.
`formal/broken/OverSkipped.lean` claims the 4095-byte export fits.
Lean rejects that claim.
`formal/broken/EarlierStays.lean` claims the earlier length is dropped.
Lean rejects that claim.
`formal/broken/ExactUnset.lean` claims the 4094-byte unset is refused.
Lean rejects that claim.
`formal/broken/OverUnset.lean` claims the 4095-byte unset fits.
Lean rejects that claim.
The `formal` build step requires each broken variant to fail on its intended property.

`formal/CpuFlagsTail.lean` covers `readCpuFlags` in `zig/guard.zig`.
The read keeps at most 16777216 bytes, which is 16 MiB.
A file no longer than that cap keeps every flags line, including a last line with no newline.
A read that goes past the cap drops the bytes after the last newline.
A flags line that ends on a newline at the cap is kept.
Past the cap, a flags line cut before its newline is left out.
The Temporal Logic of Actions model `formal/CpuFlagsTail.tla` covers the same function.

Max stands for the 16 MiB cap.
`formal/CpuFlagsTail.cfg` sets Max to 4.
The cut file is one byte longer than Max, and its second flags line is the truncated tail.
The exact file is Max bytes and its last line has no newline.
The read step keeps at most Max bytes and records whether another byte follows the cap.
The safe config finds 5 distinct states.
Lean uses 16777216 itself for the cap, and the same trim on a four-byte sample.
`zig build formal` runs this config with the prolog-line config.
The same step runs Lean in `formal/`, so `formal/lean-toolchain` selects Lean 4.34.1.

`formal/CpuFlagsTail-broken-tail.cfg` sets `KeepCutTail = TRUE`.
The truncated tail is parsed.
The model checker reports a violation of `TailDropped`.
`CompleteKept` and `ExactKept` hold on that run.
The parsed lines are the complete line, the tail, and the exact file.

`formal/CpuFlagsTail-broken-complete.cfg` sets `DropComplete = TRUE`.
The complete line ahead of the cut is left out.
The model checker reports a violation of `CompleteKept`.
`TailDropped` and `ExactKept` hold on that run.
The parsed line is the exact file.

`formal/CpuFlagsTail-broken-exact.cfg` sets `TreatExactAsCut = TRUE`.
The file that ends at Max is treated as a cut tail.
The model checker reports a violation of `ExactKept`.
`TailDropped` and `CompleteKept` hold on that run.
The parsed line is the complete line.

`formal/broken/FlagTailDropped.lean` claims the cut tail byte is kept.
Lean rejects that claim.
`formal/broken/FlagCompleteKept.lean` claims the complete line is dropped.
Lean rejects that claim.
`formal/broken/FlagExactKept.lean` claims the file that ends at the cap loses its flags line.
Lean rejects that claim.
`formal/broken/CpuinfoReadMax.lean` claims the read keeps 16777215 bytes.
Lean rejects that claim.
`formal/broken/NewlineAtCap.lean` claims a flags line that ends on a newline at the cap is dropped.
Lean rejects that claim.
`formal/broken/CutWithoutNewline.lean` claims a cut read with no newline keeps its bytes.
Lean rejects that claim.
`formal/broken/ShortFile.lean` claims a short file is dropped.
Lean rejects that claim.
The `formal` build step requires each broken variant to fail on its intended property.

The Lean 4 file `formal/GuardLaunch.lean` covers `runArchdetect` and `applyLmod` in `zig/guard.zig`.
An executable external `eessi_archdetect.sh` is executed as itself.
A file this user may not execute is handed to `bash`.
Lmod is asked for `python` output.
A later set wins, an unset removes, and an untouched name stays.
`formal/broken/ArchdetectDirect.lean`, `formal/broken/ArchdetectPlain.lean`, `formal/broken/LmodPython.lean`, `formal/broken/LaterSetWins.lean`, `formal/broken/UnsetRemoves.lean` and `formal/broken/UntouchedStays.lean` each keep one of those theorems and mutate the model.
`lean` must reject each of them.
The Temporal Logic of Actions model `formal/GuardLaunch.tla` covers the order of those launches.
`executable` is TRUE or FALSE, so both branches of `runArchdetect` are in the model.
`ExecutableArchdetectIsDirect` requires an executable archdetect to run directly.
`PlainArchdetectGoesToBash` requires a file this user may not execute to be handed to `bash`.
`LmodIsPython` requires Lmod to be asked for `python` output.
`NoApplyScript` requires that the helper write no apply script.
`formal/GuardLaunch.cfg` assigns the values those functions use.
The safe config finds 8 distinct states.

`formal/GuardLaunch-broken-arch.cfg` sets `BashForExecutable = TRUE`.
An executable archdetect is handed to `bash`.
The model checker reports a violation of `ExecutableArchdetectIsDirect`.
`executable` is TRUE and `archMode` is `bash` at phase `archdetect`.
`PlainArchdetectGoesToBash`, `LmodIsPython` and `NoApplyScript` hold on that run.

`formal/GuardLaunch-broken-plain.cfg` sets `DirectForPlain = TRUE`.
A file this user may not execute is executed as itself.
The model checker reports a violation of `PlainArchdetectGoesToBash`.
`executable` is FALSE and `archMode` is `direct` at phase `archdetect`.
`ExecutableArchdetectIsDirect`, `LmodIsPython` and `NoApplyScript` hold on that run.

`formal/GuardLaunch-broken-lmod.cfg` sets `BashLmod = TRUE`.
Lmod is asked for `bash` output.
The model checker reports a violation of `LmodIsPython`.
`lmodMode` is `bash` at phase `purge`.
`ExecutableArchdetectIsDirect`, `PlainArchdetectGoesToBash` and `NoApplyScript` hold on that run.

`formal/GuardLaunch-broken-apply.cfg` sets `ApplyScript = TRUE`.
The helper writes an apply script.
The model checker reports a violation of `NoApplyScript`.
`applied` is TRUE at phase `purge`.
`ExecutableArchdetectIsDirect`, `PlainArchdetectGoesToBash` and `LmodIsPython` hold on that run.

The Lean 4 file `formal/ShellBook.lean` covers the SHLVL and PWD bookkeeping of `applyLmod`, `adjustLevel` and `namesWorkingDirectory` in `zig/guard.zig`.
`adjust` takes the low 32 bits of the level, adds +1 at startup and -1 at exec with 32-bit wrap, maps a negative sum to 0, and maps a sum of 1000 or more to 1.
An untouched level returns, a startup level of 1000 or more ends at 0, a sourced level drops by one, and a cleared level ends at 0.
A sourced level of 1001 ends at 1, a sourced level of 2147483648 ends at 1, and a sourced level of 2147483649 ends at 0.
An untouched logical PWD that names the working directory stays.
An untouched PWD that does not name the working directory becomes the working directory.
A set PWD stays and a cleared PWD is absent, whether or not the old PWD names the working directory.
`formal/broken/UntouchedLevel.lean`, `formal/broken/HighLevel.lean`, `formal/broken/SourcedLevel.lean`, `formal/broken/ClearedLevel.lean`, `formal/broken/Fragment1001.lean`, `formal/broken/FragmentHighBit.lean`, `formal/broken/FragmentPastHighBit.lean`, `formal/broken/UntouchedPwd.lean`, `formal/broken/LogicalPwd.lean`, `formal/broken/SetPwd.lean` and `formal/broken/ClearedPwd.lean` each keep one of those theorems and mutate the model.
`formal/broken/Fragment1001.lean` drops the ceiling on exec, so a sourced level of 1001 ends at 1000.
`formal/broken/FragmentHighBit.lean` and `formal/broken/FragmentPastHighBit.lean` add the delta without the 32-bit wrap.
`formal/broken/LogicalPwd.lean` replaces an untouched logical PWD with the working directory.
`lean` must reject each of them.
The Temporal Logic of Actions model `formal/ShellBook.tla` covers the order of that bookkeeping.
`Adjust` is the same shell-level adjustment.
`UntouchedLevelReturns` requires startup and the exec decrement for a level the fragment leaves alone.
`SourcedLevelDrops` requires the exec decrement after the fragment sets the level.
`HighLevelResets` requires a fragment level of 1001 and a fragment level of 2147483648 to end at 1.
`SetPwdStays` requires a PWD the fragment sets to survive, whether or not the old PWD names the working directory.
`ClearedPwdAbsent` requires a PWD the fragment clears to stay absent, whether or not the old PWD names the working directory.
`PwdBecomesCwd` requires an untouched PWD that does not name the working directory to become the working directory.
`PwdBecomesCwd` also requires an untouched logical PWD that names the working directory to stay.
`formal/ShellBook.cfg` assigns the values `applyLmod` uses.
The safe config finds 50 distinct states.

`formal/ShellBook-broken-untouched.cfg` sets `WrongUntouched = TRUE`.
Startup leaves the level alone.
The model checker reports a violation of `UntouchedLevelReturns`.
Scenario `untouched` finishes at phase `done` with `shlvl` 4.
The other five invariants hold on that run.

`formal/ShellBook-broken-sourced.cfg` sets `WrongSourced = TRUE`.
Exec leaves a sourced level alone.
The model checker reports a violation of `SourcedLevelDrops`.
Scenario `sourced` finishes at phase `done` with `shlvl` 7.
The other five invariants hold on that run.

`formal/ShellBook-broken-cap.cfg` sets `WrongCap = TRUE`.
A sum of 1000 or more stays.
The model checker reports a violation of `HighLevelResets`.
Scenario `capped` finishes at phase `done` with `shlvl` 1000.
The other five invariants hold on that run.

`formal/ShellBook-broken-pwd.cfg` sets `WrongPwd = TRUE`.
A PWD the fragment sets becomes the working directory.
The model checker reports a violation of `SetPwdStays`.
Scenario `pwd_set` finishes at phase `done` with `pwd` `cwd`.
The other five invariants hold on that run.

`formal/ShellBook-broken-clear.cfg` sets `WrongCleared = TRUE`.
A PWD the fragment clears becomes the working directory.
The model checker reports a violation of `ClearedPwdAbsent`.
Scenario `pwd_clear` finishes at phase `done` with `pwd` `cwd`.
The other five invariants hold on that run.

`formal/ShellBook-broken-logical.cfg` sets `WrongLogical = TRUE`.
An untouched logical PWD that names the working directory becomes the working directory.
The model checker reports a violation of `PwdBecomesCwd`.
Scenario `pwd_logical` finishes at phase `done` with `pwd` `cwd`.
The other five invariants hold on that run.

`formal/ShellBook-broken-cwd.cfg` sets `WrongCwd = TRUE`.
An untouched PWD that does not name the working directory stays.
The model checker reports a violation of `PwdBecomesCwd`.
Scenario `pwd_cwd` finishes at phase `done` with `pwd` `old`.
The other five invariants hold on that run.

`formal/ShellBook-broken-named-set.cfg` sets `WrongNamedSet = TRUE`.
A PWD the fragment sets becomes the logical PWD when the old PWD names the working directory.
The model checker reports a violation of `SetPwdStays`.
Scenario `pwd_set_named` finishes at phase `done` with `pwd` `logical`.
The other five invariants hold on that run.

`formal/ShellBook-broken-named-clear.cfg` sets `WrongNamedClear = TRUE`.
A PWD the fragment clears becomes the logical PWD when the old PWD names the working directory.
The model checker reports a violation of `ClearedPwdAbsent`.
Scenario `pwd_clear_named` finishes at phase `done` with `pwd` `logical`.
The other five invariants hold on that run.

`formal/Explain.lean` covers `explainAction`, `guardAction`, `explainExit` and `viewOf` in `zig/explain.zig`.
The explained decision is the decision the guard reaches.
`explained_decision_is_guard_decision_any` states that equality for any inputs.
A differing target whose restore can be carried out is a reload.
A matching target is kept.
A differing target whose restore cannot be carried out is kept.
`strictStatus` models `explainExit` and is 78 when the decision failed and `--strict` is set.
It is 0 for every other pair of those two inputs.
`--explain` and `--dry-run` share that status.
The Temporal Logic of Actions model `formal/Explain.tla` covers `explainAction`, `guardAction` and `explainExit`.
`WritesNoState` says the explanation writes no cache and no state.
`formal/Explain.cfg` sets `WritesDuringExplain`, `RunShell`, `RunDry` and `RunSubmit` to false.
The model checker finds no error.
`formal/Explain-broken-write.cfg` sets `WritesDuringExplain` to true.
The model checker reports a violation of `WritesNoState`.
`ExplainedIsGuard` says the explained action is the action the guard reaches.
`formal/Explain-broken-decision.cfg` sets `FlipExplain` to true.
The model checker reports a violation of `ExplainedIsGuard`.
`StrictFailedIs78` says a failed decision with strict set exits 78 and every other decision exits 0.
`formal/Explain-broken-strict.cfg` sets `WrongStrictExit` to true.
The model checker reports a violation of `StrictFailedIs78`.
`ExplainReplacesModes` says `--explain` prints no shell text, no dry-run report and no check-submit result.
`formal/Explain-broken-modes.cfg` sets `RunShell`, `RunDry` and `RunSubmit` to true.
The model checker reports a violation of `ExplainReplacesModes`.
`formal/broken/ExplainDecision.lean` keeps every differing target.
The theorem text is the same as in `formal/Explain.lean`.
Lean rejects that claim.
`formal/broken/ExplainStrict.lean` keeps `explain_strict_failed_exits_78` and `explain_strict_status_any` word for word and returns 0 for a failed strict decision.
Lean rejects that claim.
`recordedField` models the source of `recorded` and `recorded_accel` in `viewOf`.
A non-empty field from the decision is kept.
An empty field uses the environment value, `EESSI_SOFTWARE_SUBDIR` or `EESSI_ACCEL_SUBDIR`.
`recorded_field_any` states that choice for either emptiness.
`formal/broken/ExplainRecorded.lean` keeps `empty_recorded_field_is_environment`, `present_recorded_field_is_decision` and `recorded_field_any` word for word and swaps the two sources.
Lean rejects that claim.
`formal/CompareConfig.lean` covers `diffDecision`, `envSame` and `terminated` in `zig/compare.zig` and `loadCompareFile` and `runCompare` in `zig/main.zig`.
`identical_configs_no_diff` states that two configurations with the same timeout and the same rule produce no differing field.
`identical_fields_no_diff` states that every list of fields with equal values produces no differing field.
`symlink_refused` states that a symlink is a usage error.
`nonregular_refused` states that a file that is not regular is a usage error.
`missing_file_usage` states that a missing file is a usage error.
`compare_needs_file` states that `--compare-config` without a file is a usage error.
`unset_value_differs_from_removal` and `removal_differs_from_unset_value` state that a stored value of unset and a removal are different changes in either order.
`unset_value_agrees` states that two stored values of unset are the same change.
`removal_agrees` states that two removals are the same change.
`removal_renders_unset` states that a removal is rendered as the word unset.
`terminated_is_usage` states that a comparison a SIGTERM stopped exits 2.
`terminated_no_diff` states that a comparison a SIGTERM stopped reports no differing field.
`formal/broken/IdenticalConfigs.lean` keeps `identical_configs_no_diff` word for word.
Its model reports a differing field when the two configurations are equal.
`lean` must reject that file.
`formal/broken/SymlinkRefused.lean` keeps `symlink_refused` word for word.
Its model accepts a symlink.
`lean` must reject that file.
`formal/broken/NonRegularRefused.lean` keeps `nonregular_refused` word for word.
Its model accepts a file that is not regular.
`lean` must reject that file.
`formal/broken/MissingFileUsage.lean` keeps `missing_file_usage` word for word.
Its model treats a missing file as success.
`lean` must reject that file.
`formal/broken/CompareNeedsFile.lean` keeps `compare_needs_file` word for word.
Its model treats a missing argument as success.
`lean` must reject that file.
`formal/broken/EnvUnsetValue.lean` keeps `unset_value_differs_from_removal` word for word.
Its model compares the rendered words of two environment changes.
`lean` must reject that file.
`formal/broken/TerminatedUsage.lean` keeps `terminated_is_usage` word for word.
Its model exits 1 when a SIGTERM stopped the comparison.
`lean` must reject that file.
The Temporal Logic of Actions model `formal/CompareConfig.tla` covers `diffDecision`, `envSame` and `terminated` in `zig/compare.zig`, and `loadCompareFile` and `runCompare` in `zig/main.zig`.
`NoStateWrite` requires the comparison to write no cache and no state.
`IdenticalNoDiff` requires identical decisions to report no differing field.
`NoFileIsUsage` requires a missing argument to be a usage error.
`MissingIsUsage` requires a missing file to be a usage error.
`SymlinkRefused` requires a symlink to be refused.
`NonRegularRefused` requires a file that is not regular to be refused.
`TerminatedIsUsage` requires a comparison that a SIGTERM stopped to exit 2 with no differing field.
`StoredEnvCompared` requires an environment variable to be reported as differing exactly when its stored changes differ, and a removal to be rendered as unset.
`formal/CompareConfig.cfg` sets `WriteState`, `ReportSame`, `ReportTerminated` and `CompareRendered` to `FALSE`.
That config also refuses a symlink, a file that is not regular, a missing file, and a missing argument.
`formal/CompareConfig-broken-write.cfg` sets `WriteState` to `TRUE`.
The model checker must report a violation of `NoStateWrite`.
`IdenticalNoDiff`, `NoFileIsUsage`, `MissingIsUsage`, `SymlinkRefused`, `NonRegularRefused`, `TerminatedIsUsage` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-identical.cfg` sets `ReportSame` to `TRUE`.
The model checker must report a violation of `IdenticalNoDiff`.
`NoStateWrite`, `NoFileIsUsage`, `MissingIsUsage`, `SymlinkRefused`, `NonRegularRefused`, `TerminatedIsUsage` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-symlink.cfg` sets `AcceptSymlink` to `TRUE`.
The model checker must report a violation of `SymlinkRefused`.
`NoStateWrite`, `IdenticalNoDiff`, `NoFileIsUsage`, `MissingIsUsage`, `NonRegularRefused`, `TerminatedIsUsage` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-nonregular.cfg` sets `AcceptNonRegular` to `TRUE`.
The model checker must report a violation of `NonRegularRefused`.
`NoStateWrite`, `IdenticalNoDiff`, `NoFileIsUsage`, `MissingIsUsage`, `SymlinkRefused`, `TerminatedIsUsage` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-missing.cfg` sets `AcceptMissing` to `TRUE`.
The model checker must report a violation of `MissingIsUsage`.
`NoStateWrite`, `IdenticalNoDiff`, `NoFileIsUsage`, `SymlinkRefused`, `NonRegularRefused`, `TerminatedIsUsage` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-none.cfg` sets `AcceptNone` to `TRUE`.
The model checker must report a violation of `NoFileIsUsage`.
`NoStateWrite`, `IdenticalNoDiff`, `MissingIsUsage`, `SymlinkRefused`, `NonRegularRefused`, `TerminatedIsUsage` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-terminated.cfg` sets `ReportTerminated` to `TRUE`.
The model checker must report a violation of `TerminatedIsUsage`.
`NoStateWrite`, `IdenticalNoDiff`, `NoFileIsUsage`, `MissingIsUsage`, `SymlinkRefused`, `NonRegularRefused` and `StoredEnvCompared` hold on that run.
`formal/CompareConfig-broken-env.cfg` sets `CompareRendered` to `TRUE`.
The model checker must report a violation of `StoredEnvCompared`.
`NoStateWrite`, `IdenticalNoDiff`, `NoFileIsUsage`, `MissingIsUsage`, `SymlinkRefused`, `NonRegularRefused` and `TerminatedIsUsage` hold on that run.
