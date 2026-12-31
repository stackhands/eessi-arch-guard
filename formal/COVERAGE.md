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
`formal/StatxWait.lean` covers `recvFd`, `takeStatx`, `collectPipes`, `waitRanBound` and `runTermOnStat` in `tests/native_cases.zig`.
`recv_blocks_when_idle` states that `recvmsg` with flags 0 blocks when nothing is queued, and that an idle poll skips the receive.
`hung_listener_drops` states that HUP, ERR or NVAL without POLLIN skips the receive.
`ready_receives` states that POLLIN is the receive, and that a queued `recvmsg` returns.
`wait_stays_in_bound` states that a collect wait of 18 seconds is capped at 15.
`handoff_ends_without_fd` states that the listener-fd handoff is done at five seconds without an fd, and not done at four.
`reap_ends_after_kill` states that a child still alive after the reap is collected at six seconds, and that an exited child is capped at five.
`watched_stat_signals` states that the watched stat of a `--compare-config` file is signaled.
`compare_match_exits_two` states that a SIGTERM at that stat exits 2.
`plain_other_dies_by_term` states that a SIGTERM at the first stat of a decision without `--compare-config` is signal 15.
`compare_other_stays_quiet` states that an unmatched stat during `--compare-config` sends no signal.
`watched_closes_listener` states that the listener is closed after the watched statx and stays open before it.
`missing_listener_is_already_killed` states that a collect past 15 seconds kills no live child when the listener is missing, and kills a live watched child.
`formal/broken/RecvBlocks.lean` keeps `recv_blocks_when_idle` word for word and makes an idle receive return.
Lean rejects that claim.
`formal/broken/HungDrops.lean` keeps `hung_listener_drops` word for word and treats HUP as a receive.
Lean rejects that claim.
`formal/broken/ReadyReceives.lean` keeps `ready_receives` word for word and skips a POLLIN receive.
Lean rejects that claim.
`formal/broken/WaitBound.lean` keeps `wait_stays_in_bound` word for word and leaves the wait at the elapsed time.
Lean rejects that claim.
`formal/broken/HandoffBlocks.lean` keeps `handoff_ends_without_fd` word for word and ends the handoff only when an fd arrives.
Lean rejects that claim.
`formal/broken/ReapBlocks.lean` keeps `reap_ends_after_kill` word for word and leaves the reap at the elapsed time.
Lean rejects that claim.
`formal/broken/WatchedSignals.lean` keeps `watched_stat_signals` word for word and leaves the watched stat unsignaled.
Lean rejects that claim.
`formal/broken/CompareExits2.lean` keeps `compare_match_exits_two` word for word and reports signal 15 for that stat.
Lean rejects that claim.
`formal/broken/PlainDiesByTerm.lean` keeps `plain_other_dies_by_term` word for word and reports exit 2 for that stat.
Lean rejects that claim.
`formal/broken/UnmatchedQuiet.lean` keeps `compare_other_stays_quiet` word for word and signals an unmatched stat.
Lean rejects that claim.
`formal/broken/WatchedCloses.lean` keeps `watched_closes_listener` word for word and keeps the listener open after the watched statx.
Lean rejects that claim.
`formal/broken/MissingKilled.lean` keeps `missing_listener_is_already_killed` word for word and treats a child with no listener as live.
Lean rejects that claim.
The Temporal Logic of Actions specification `formal/StatxWait.tla` covers `recvFd`, `takeStatx`, `collectPipes`, `waitRanBound` and `runTermOnStat`.
`TypeOK` requires every variable to stay in its declared set.
`RecvOnlyWhenReady` requires a receive to run only while a notification is waiting.
`WaitBounded` requires the supervisor clock to stay within `Bound`.
`WatchedStatSignals` requires a consumed watched stat to have sent SIGTERM.
`CompareExits2` requires a signaled `--compare-config` child to be at exit 2.
`PlainDiesByTerm` requires a SIGTERM before that handler to leave the child dead by SIGTERM.
`UnmatchedStaysQuiet` requires an unmatched stat during `--compare-config` to send no signal.
`HandoffBounded` requires the listener-fd handoff clock to stay within `Handoff`.
`ReapBounded` requires the reap clock to stay within `Reap`.
`HangDropsListener` requires a listener that reports HUP, ERR or NVAL without POLLIN to be dropped without a receive.
`ClosedAfterSignal` requires the listener to be closed once the watched statx has sent SIGTERM.
`formal/StatxWait.cfg` sets `Bound`, `Max`, `Handoff` and `Reap` to 2 and sets `RecvWhenIdle`, `IgnoreDeadline`, `SkipSignal`, `CompareAsSignal`, `PlainAsExit`, `SignalOther`, `IgnoreHandoff`, `IgnoreReap`, `ReadHangup`, `KeepAfterSignal` and `CorruptType` to `FALSE`.
The model checker finds no error.
`formal/StatxWait-broken-recv.cfg` sets `RecvWhenIdle` to `TRUE`.
The model checker reports a violation of `RecvOnlyWhenReady`.
`TypeOK`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-bound.cfg` sets `IgnoreDeadline` to `TRUE` and `Max` to 3.
The model checker reports a violation of `WaitBounded`.
`TypeOK`, `RecvOnlyWhenReady`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-signal.cfg` sets `SkipSignal` to `TRUE`.
The model checker reports a violation of `WatchedStatSignals`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-compare.cfg` sets `CompareAsSignal` to `TRUE`.
The model checker reports a violation of `CompareExits2`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-plain.cfg` sets `PlainAsExit` to `TRUE`.
The model checker reports a violation of `PlainDiesByTerm`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-other.cfg` sets `SignalOther` to `TRUE`.
The model checker reports a violation of `UnmatchedStaysQuiet`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-handoff.cfg` sets `IgnoreHandoff` to `TRUE` and `Max` to 3.
The model checker reports a violation of `HandoffBounded`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-reap.cfg` sets `IgnoreReap` to `TRUE` and `Max` to 3.
The model checker reports a violation of `ReapBounded`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-hang.cfg` sets `ReadHangup` to `TRUE`.
The model checker reports a violation of `HangDropsListener`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded` and `ClosedAfterSignal` hold on that run.
`formal/StatxWait-broken-close.cfg` sets `KeepAfterSignal` to `TRUE`.
The model checker reports a violation of `ClosedAfterSignal`.
`TypeOK`, `RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded` and `HangDropsListener` hold on that run.
`formal/StatxWait-broken-type.cfg` sets `CorruptType` to `TRUE`.
The model checker reports a violation of `TypeOK`.
`RecvOnlyWhenReady`, `WaitBounded`, `WatchedStatSignals`, `CompareExits2`, `PlainDiesByTerm`, `UnmatchedStaysQuiet`, `HandoffBounded`, `ReapBounded`, `HangDropsListener` and `ClosedAfterSignal` hold on that run.

`formal/FuzzInputs.lean` covers the `fuzz` and `unit-debug` steps in `build.zig`.
It also covers `confinedDir`, `cgroupCpusFrom` and `parseCpuSpec` in `zig/guard.zig`.
`cpu_ids_below_max` says every accepted CPU id is below `cpu_id_max`.
A hex mask whose bits include `cpu_id_max` is refused by `parseCpuSpec`.
A structured mask draw that leaves out a bit past `cpu_id_max` keeps the in-range bits.
The oracle refuses the piece when either draw is even and at or past `cpu_id_max`.
`formal/FuzzInputs.lean` covers `parseTimeout`, `parseArgs` and `parseConfigBytes` in `zig/main.zig`.
It covers `parseTarget` and `parsePen` in `zig/syslog.zig`.
It covers `compactJsonLine` and `pythonJsonCommas` in `zig/jsonline.zig`.
It covers `fromEnvp` in `zig/envmap.zig`, `splitLines` in `zig/text.zig` and `lower` in `zig/pylower.zig`.
The shared model is `formal/ComparatorChallenges/Model.lean`.
`formal/ComparatorChallenges/` states each of the 16 theorems in `formal/FuzzInputs.lean` as a challenge.
Sixteen files in `formal/broken` each change that model and keep one theorem as it is.
`lean` must reject each of them.
The Temporal Logic of Actions model `formal/FuzzInputs.tla` covers the same steps and parsers.
Each probe chooses one bounded input and computes that parser's result from the input.
`TypeOK` lists the values each variable takes.
`formal/FuzzInputs.cfg` generates 1173 states and finds 587 distinct states.
Each of its 16 properties has a broken config that changes the modeled step and violates that property.
`zig/fuzz_gate.zig` fails `zig build fuzz` when Zig 0.17.1 prints a fuzz crash and still exits 0.

`formal/SyslogHost.lean` covers `splitHostPort` and `formatTarget` in `zig/syslog.zig`.
`reversible_host` says `acceptHost` holds exactly when the host is not `both`.
`both` is a host that contains `:` and `]`.
`formatTarget` wraps a host that contains `:` in brackets, and the first `]` ends that host.
`formal/ComparatorChallenges/SyslogHost.lean` states `reversible_host` as a challenge against `formal/SyslogHost.lean`.
`formal/broken/ReversibleHost.lean` keeps `reversible_host` word for word and accepts `both`.
Lean rejects that claim.
The Temporal Logic of Actions model `formal/SyslogHost.tla` covers the same two functions.
`TypeOK` requires every variable to stay in its declared set.
`HostReversible` requires the host `both` to be refused and every other host to be accepted.
`formal/SyslogHost.cfg` sets `KeepBoth` and `TypeBroken` to `FALSE`.
The model checker generates 9 states and finds 5 distinct states.
It finds no error.
`formal/SyslogHost-broken-keep.cfg` sets `KeepBoth` to `TRUE`.
The host `both` is then labeled `accepted`.
The model checker reports a violation of `HostReversible`.
`formal/SyslogHost-broken-type.cfg` sets `TypeBroken` to `TRUE`.
The initial phase is `lost`.
The model checker reports a violation of `TypeOK`.

`formal/CheckConfig.lean` covers `knownKey`, `checkConfigBytes` and `exitStatus` in `zig/checkconfig.zig`.
It also covers `runCheckConfig` in `zig/main.zig`.
`findings_name_real_lines` says each finding of any file names a line between 1 and the length of that file.
`clean_file_has_no_findings` says a file of valid lines has no finding.
`site_package_keys_accepted` says `knownKey` accepts `hide_toolchains`, `warn_accel_mismatch` and `usage_tracking`.
`exit_status_follows_findings` says the exit status is 0 with no finding and 1 otherwise.
`bad_lines_are_reported` says a missing `=`, an unknown key and an invalid value are reported.
The same theorem says an invalid or protected variable is reported.
Five files in `formal/broken` each change that model and keep one theorem word for word.
`lean` must reject each of them.
The Temporal Logic of Actions model `formal/CheckConfig.tla` covers the same functions on files of one to three lines.
`TypeOK` requires every variable to stay in its declared set.
`RealLines` requires each finding to name a line of the file.
`CleanHasNone` requires a clean file to have no finding.
`SiteAccepted` requires a file of site package keys to have no finding.
`BadReported` requires at least one finding for each bad line.
`ExitFollowsFindings` requires the exit status to follow the findings.
`NoStateWrite` requires the check to write no state.
`formal/CheckConfig.cfg` generates 79 states and finds 40 distinct states.
Each of its seven properties has a broken config that violates that property.
`formal/ComparatorChallenges/CheckConfig.lean` states the five theorems of `formal/CheckConfig.lean` as a challenge.
`EnvRuleLine`, `Explain` and `GuardLaunch` now import their definitions from `formal/ComparatorChallenges/`.
The challenges of the same names in that directory state their 18 theorems.
`zig build formal` checks those files with `lake lean`.

`formal/BashNumber.lean` covers `bashNumber`, `bashReleaseIn`, `hostBashRelease` and `hostShlvlAfter` in `zig/guard.zig`.
`bash52_rejects_trailing_newline` says Bash 5.2 refuses a trailing newline and skips a trailing space and tab.
`bash53_skips_trailing_space` says Bash 5.3 skips a trailing newline, carriage return, vertical tab and form feed.
`trailing_word_is_unreadable` says neither release reads a level with a word after the digits.
`release_follows_version` says 5.3 and later releases use the Bash 5.3 parser and earlier releases use the Bash 5.2 parser.
`unknown_host_is_bash52` says a host without a readable version uses the Bash 5.2 parser.
`host_read_only_on_difference` says the host is read only when the two parsers disagree, and the result follows that host.
Six files in `formal/broken` each change that model and keep one theorem word for word.
`lean` must reject each of them.
The Temporal Logic of Actions model `formal/BashNumber.tla` covers the same functions for three hosts and four tails.
`TypeOK` requires every variable to stay in its declared set.
`OldRejectsNewline` requires a Bash 5.2 host to refuse a trailing newline.
`NewSkipsNewline` requires a Bash 5.3 host to read a level with a trailing newline.
`WordUnreadable` requires every host to refuse a trailing word.
`ReleaseFollowsHost` requires the chosen release to follow the host.
`UnknownHostIsOld` requires an unknown host to refuse a trailing newline.
`ReadOnlyOnDifference` requires the host to be read only for a trailing newline.
`formal/BashNumber.cfg` generates 48 states and finds 36 distinct states.
Each of its seven properties has a broken config that violates that property.
`formal/ComparatorChallenges/BashNumber.lean` states the six theorems of `formal/BashNumber.lean` as a challenge.
`ShellBook` and `CpuFlagsTail` now import their definitions from `formal/ComparatorChallenges/`.
The challenges of the same names in that directory state their 18 theorems.
`zig build formal` checks those files with `lake lean`.

`formal/FuzzSeeds.lean` covers `seed`, `draws`, `whole`, `replay`, `checkFile` and `checkDir` in `zig/fuzz_corpus.zig` and the corpus check in `build.zig`.
`moved_seed_keeps_bytes` says a seed moved from a corpus file into source keeps its bytes.
`moved_seed_is_in_source` says the moved seed is stored in source.
`draws_frame_as_smith_reads` says `draws` writes each value the way `std.testing.Smith` reads it.
`seed_is_read_whole` says a slice longer than its buffer and a seed with unread bytes are refused.
`binary_name_refused` says `checkFile` refuses a binary name.
`binary_content_refused` says `checkFile` refuses binary content.
`plain_or_absent_corpus_accepted` says `checkDir` accepts an absent directory, an empty one and plain-text files.
`every_step_waits_for_corpus` says no test step starts when a corpus file is refused.
Eight files in `formal/broken` each change that model and keep one theorem word for word.
`lean` must reject each of them.
The Temporal Logic of Actions model `formal/FuzzSeeds.tla` covers the seed move, the scan of up to two corpus files and the start of two test steps.
`TypeOK` requires every variable to stay in its declared set.
`SeedKept` requires the stored seed to equal the original seed.
`SeedReadWhole` requires a started test step to read the whole seed.
`BinaryNameRefused` requires the scan to refuse a corpus with a binary name.
`BinaryContentRefused` requires the scan to refuse a corpus with binary content.
`EveryStepGated` requires every test step to start only after a clean scan.
`formal/FuzzSeeds.cfg` generates 156 states and finds 106 distinct states.
The depth of that search is 7.
Each of its six properties has a broken config that violates that property.
`formal/ComparatorChallenges/FuzzSeeds.lean` states the eight theorems of `formal/FuzzSeeds.lean` as a challenge.
`CompareConfig` and `SiteCheck` now import their definitions from `formal/ComparatorChallenges/`.
The challenges of the same names in that directory state their 22 theorems.
`zig build formal` checks those files with `lake lean`.

`StatxWait` now imports its definitions from `formal/ComparatorChallenges/StatxWaitModel.lean`.
`formal/ComparatorChallenges/StatxWait.lean` states the 12 theorems of `formal/StatxWait.lean` as a challenge and carries their proofs.
`zig build formal` checks those files with `lake lean`.
The challenges `BashNumber`, `CpuFlagsTail` and `ShellBook` in `formal/ComparatorChallenges/` now carry the proofs of their 24 theorems in place of `sorry`.
Every theorem in the Lean 4 files directly under `formal/` has a challenge, and every challenge carries its proofs.
`formal/StatxWait.tla` and its configs stay unchanged.
`formal/StatxWait.cfg` generates 614 states and finds 324 distinct states.
The depth of that search is 12.

`formal/ChallengeDiscovery.lean` has seven theorems over Lean 4 definitions written after `challengeJson`, `challengeLean`, `challengePaths`, `requireConfigs` and `main` in `formal/comparator_check.zig`.
Each theorem checks fixed sample values with `decide`.
The functions `discover` and `runAll` in the following lines are Lean 4 definitions in `formal/ComparatorChallenges/ChallengeDiscoveryModel.lean`.
Each directory entry has a number and a kind, the number orders entries as file names do, and a JSON entry names the challenge module with the same number.
The model leaves out the contents of the JSON files, the choice between Comparator and the fallback, and failed builds.
`every_json_found` states that `discover` returns all three JSON entries of a sample directory.
`other_entries_skipped` states that `discover` skips a hidden JSON entry, a subdirectory, an unrelated entry and a vocabulary entry, and returns the one JSON entry beside them.
`found_in_name_order` states that `discover` returns the same result for two orderings of three entries, and returns those entries in ascending order for a third ordering.
`empty_set_refused` states that `discover` refuses an empty directory and a sample directory without a JSON entry.
`unnamed_challenge_refused` states that `discover` refuses a sample directory with a challenge module that no JSON entry names, and accepts it when that entry is a vocabulary module.
`checked_equals_found` states that `runAll` checks each of the three JSON entries of the sample directory once, in ascending order.
`build_before_check` states that `runAll` builds and then checks each of two entries in turn, and every check in the run over the sample directory follows a build of the same entry.
`formal/ComparatorChallenges/ChallengeDiscoveryModel.lean` defines the vocabulary of `formal/ChallengeDiscovery.lean`.
`formal/ComparatorChallenges/ChallengeDiscovery.lean` states its seven theorems as a challenge and carries their proofs.
`zig build formal` checks those files with `lake lean`.

`formal/broken/EveryJsonFound.lean` keeps `every_json_found` with a model that keeps only the first entry it finds.
`formal/broken/OtherEntriesSkipped.lean` keeps `other_entries_skipped` with a model that accepts a hidden JSON entry.
`formal/broken/FoundInNameOrder.lean` keeps `found_in_name_order` with a model that puts each entry in front without sorting.
`formal/broken/EmptySetRefused.lean` keeps `empty_set_refused` with a model that accepts an empty result.
`formal/broken/UnnamedChallengeRefused.lean` keeps `unnamed_challenge_refused` with a model that ignores challenge modules.
`formal/broken/CheckedEqualsFound.lean` keeps `checked_equals_found` with a model that stops after the first entry.
`formal/broken/BuildBeforeCheck.lean` keeps `build_before_check` with a model that checks each entry before building it.
Lean rejects each of those seven files.

`formal/ChallengeDiscovery.tla` is the Temporal Logic of Actions model of one run of the checker over a directory of three entries.
Each entry is a JSON file, a JSON file with its challenge module, a challenge module without a JSON file, or an unrelated file, which gives 64 directories.
The run scans the entries and validates what it found.
When validation accepts the directory, the run then builds and checks each entry found.
A directory is valid when it has at least one JSON entry and no challenge module without one.
`EveryChallengeFound` states that once the scan is over, every JSON entry on disk is among the entries found.
`OnlyChallengesFound` states that every entry found is a JSON entry on disk.
`EmptyRefused` states that once the scan is over, a directory without a JSON entry is refused.
`OrphanRefused` states that once the scan is over, a directory with a challenge module that no JSON entry names is refused.
`CheckedEqualsDisk` states that every checked entry is a JSON entry on disk, a valid directory is not refused once the scan is over, and a finished run has checked exactly the JSON entries on disk.
`BuiltBeforeCheck` states that the entry about to be checked is already built, and so is every checked entry.
`formal/ChallengeDiscovery.cfg` satisfies `TypeOK`, `EveryChallengeFound`, `OnlyChallengesFound`, `EmptyRefused`, `OrphanRefused`, `CheckedEqualsDisk` and `BuiltBeforeCheck`.
`formal/ChallengeDiscovery.cfg` generates 578 states and finds 478 distinct states.
The depth of that search is 12.
`formal/ChallengeDiscovery-broken-found.cfg` sets `FindAll` false and violates `EveryChallengeFound`.
`formal/ChallengeDiscovery-broken-others.cfg` sets `SkipOthers` false and violates `OnlyChallengesFound`.
`formal/ChallengeDiscovery-broken-empty.cfg` sets `RefuseEmpty` false and violates `EmptyRefused`.
`formal/ChallengeDiscovery-broken-orphan.cfg` sets `NeedConfig` false and violates `OrphanRefused`.
`formal/ChallengeDiscovery-broken-checked.cfg` sets `CheckAll` false and violates `CheckedEqualsDisk`.
`formal/ChallengeDiscovery-broken-build.cfg` sets `BuildFirst` false and violates `BuiltBeforeCheck`.
`formal/ChallengeDiscovery-broken-type.cfg` sets `LoseType` true and violates `TypeOK`.
