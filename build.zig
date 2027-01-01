const std = @import("std");

fn addScoutLean(b: *std.Build, step: *std.Build.Step, pin: *std.Build.Step, file: []const u8, broken: bool) void {
    const run = b.addSystemCommand(&.{ "lean", file });
    run.setCwd(b.path("formal"));
    run.has_side_effects = true;
    run.step.dependOn(pin);
    if (broken) {
        run.expectExitCode(1);
        run.expectStdOutMatch("Tactic `decide` proved that the proposition");
    }
    step.dependOn(&run.step);
}

fn addScoutTlc(
    b: *std.Build,
    step: *std.Build.Step,
    jar: []const u8,
    model: []const u8,
    config: []const u8,
    metadir: []const u8,
    exit_code: u8,
    violation: []const u8,
) void {
    const run = b.addSystemCommand(&.{
        "java",
        "-cp",
        jar,
        "tlc2.TLC",
        "-workers",
        "1",
        "-nowarning",
        "-noGenerateSpecTE",
        "-metadir",
        metadir,
        "-config",
        config,
        model,
    });
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    run.expectExitCode(exit_code);
    if (violation.len != 0) run.expectStdOutMatch(violation);
    step.dependOn(&run.step);
}

// FuzzInputs and SyslogHost import ComparatorChallenges.Model.
// lake lean builds that import. Plain lean does not search the package.
fn addLakeLean(b: *std.Build, step: *std.Build.Step, pin: *std.Build.Step, file: []const u8) void {
    const run = b.addSystemCommand(&.{ "lake", "lean", file });
    run.setCwd(b.path("formal"));
    run.has_side_effects = true;
    run.step.dependOn(pin);
    run.expectExitCode(0);
    step.dependOn(&run.step);
}

/// Make every run that `step` starts, directly or through another named
/// step, wait for `gate`.
fn gateRuns(step: *std.Build.Step, gate: *std.Build.Step) void {
    for (step.dependencies.items) |dep| {
        if (dep == gate) continue;
        switch (dep.tag) {
            .top_level => gateRuns(dep, gate),
            .run => dep.dependOn(gate),
            else => {},
        }
    }
}

fn guardModule(
    b: *std.Build,
    root: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    strip: bool,
    options_mod: *std.Build.Module,
) *std.Build.Module {
    const common = b.dependency("zig_common", .{ .target = target, .optimize = optimize });
    return b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "zig_common", .module = common.module("zig_common") },
            .{ .name = "build_options", .module = options_mod },
        },
    });
}

const zon = @import("build.zig.zon");

/// The static binary, stripped unless built for debugging, with the
/// commit -Dcommit names; and the steps docs, test and suite.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{ .abi = .musl, .cpu_model = .baseline } });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    // Debug info carries absolute build paths; a release binary leaves it
    // out so two builds of one commit are byte-identical.
    const strip = b.option(bool, "strip", "Leave out debug info (default: on for release builds)") orelse (optimize != .debug);
    const commit = b.option([]const u8, "commit", "Commit the binary is built from") orelse "unknown";

    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);
    options.addOption([]const u8, "commit", commit);

    const common = b.dependency("zig_common", .{ .target = target, .optimize = optimize });
    const mod = b.createModule(.{
        .root_source_file = b.path("zig/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "zig_common", .module = common.module("zig_common") },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    const exe = b.addExecutable(.{ .name = "eessi-arch-guard", .root_module = mod, .linkage = .static });
    b.installArtifact(exe);

    // The Zig autodoc site, into <prefix>/docs (pixi task autodoc). A compile
    // of its own: asking the installed one for docs would add -femit-docs to
    // every build of the binary.
    const doc_exe = b.addExecutable(.{ .name = "eessi-arch-guard", .root_module = mod });
    const docs = b.addInstallDirectory(.{
        .source_dir = doc_exe.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    b.step("docs", "Generate the API reference").dependOn(&docs.step);

    const unit = b.addTest(.{ .root_module = mod });
    const formal = b.step("formal", "Check the Lean 4 proofs and the Temporal Logic of Actions models in formal/");
    const formal_dir = b.path("formal");
    // elan reads formal/lean-toolchain from the working directory.
    const lean_pin = b.addSystemCommand(&.{ "lean", "--version" });
    lean_pin.setCwd(formal_dir);
    lean_pin.has_side_effects = true;
    lean_pin.expectExitCode(0);
    lean_pin.expectStdOutMatch("version 4.34.1,");
    formal.dependOn(&lean_pin.step);
    const broken_lean = [_][]const u8{
        "broken/CountFitsBound.lean",
        "broken/CountFitsPast.lean",
        "broken/MissingRevision.lean",
        "broken/OlderRevision.lean",
        "broken/CurrentRevision.lean",
        "broken/ExitCodes.lean",
        "broken/CountFitsAbsent.lean",
        "broken/NoMinimum.lean",
        "broken/CountFitsIff.lean",
    };
    for (broken_lean) |file| {
        const run = b.addSystemCommand(&.{ "lean", file });
        run.setCwd(formal_dir);
        run.step.dependOn(&lean_pin.step);
        run.expectExitCode(1);
        run.expectStdOutMatch("is false");
        run.has_side_effects = true;
        formal.dependOn(&run.step);
    }
    const tla_jar = b.option([]const u8, "tla2tools", "Path to tla2tools.jar") orelse "tla2tools.jar";
    const tla_runs = [_]struct { cfg: []const u8, meta: []const u8, code: u8, mark: []const u8 }{
        .{ .cfg = "formal/SiteCheck.cfg", .meta = ".zig-cache/tlc-good", .code = 0, .mark = "No error has been found." },
        .{ .cfg = "formal/SiteCheck-broken.cfg", .meta = ".zig-cache/tlc-broken", .code = 12, .mark = "Invariant OneJsonLine is violated." },
        .{ .cfg = "formal/SiteCheck-broken-usage.cfg", .meta = ".zig-cache/tlc-broken-usage", .code = 12, .mark = "Invariant MissingInputIsUsage is violated." },
        .{ .cfg = "formal/SiteCheck-broken-table.cfg", .meta = ".zig-cache/tlc-broken-table", .code = 12, .mark = "Invariant TableNeedsInputs is violated." },
    };
    for (tla_runs) |item| {
        const run = b.addSystemCommand(&.{
            "java",
            "-XX:+UseParallelGC",
            "-cp",
            tla_jar,
            "tlc2.TLC",
            "-nowarning",
            "-workers",
            "1",
            "-noGenerateSpecTE",
            "-metadir",
            item.meta,
            "-config",
            item.cfg,
            "formal/SiteCheck.tla",
        });
        run.setCwd(b.path("."));
        // The model checker exits 12 when an invariant fails.
        run.expectExitCode(item.code);
        run.expectStdOutMatch(item.mark);
        run.has_side_effects = true;
        formal.dependOn(&run.step);
    }

    addScoutLean(b, formal, &lean_pin.step, "broken/ExactKept.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/OverSkipped.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/EarlierStays.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ExactUnset.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/OverUnset.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/EnvRuleLine.tla", "formal/EnvRuleLine.cfg", ".zig-cache/tlc-env-rule", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/EnvRuleLine.tla", "formal/EnvRuleLine-broken-exact.cfg", ".zig-cache/tlc-env-rule-exact", 12, "Invariant ExactKept is violated");
    addScoutTlc(b, formal, tla_jar, "formal/EnvRuleLine.tla", "formal/EnvRuleLine-broken-over.cfg", ".zig-cache/tlc-env-rule-over", 12, "Invariant OverSkipped is violated");
    addScoutTlc(b, formal, tla_jar, "formal/EnvRuleLine.tla", "formal/EnvRuleLine-broken-earlier.cfg", ".zig-cache/tlc-env-rule-earlier", 12, "Invariant EarlierStays is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/FlagTailDropped.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/FlagCompleteKept.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/FlagExactKept.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CpuinfoReadMax.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/NewlineAtCap.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CutWithoutNewline.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ShortFile.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/CpuFlagsTail.tla", "formal/CpuFlagsTail.cfg", ".zig-cache/tlc-cpu-flags", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/CpuFlagsTail.tla", "formal/CpuFlagsTail-broken-tail.cfg", ".zig-cache/tlc-cpu-flags-tail", 12, "Invariant TailDropped is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CpuFlagsTail.tla", "formal/CpuFlagsTail-broken-complete.cfg", ".zig-cache/tlc-cpu-flags-complete", 12, "Invariant CompleteKept is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CpuFlagsTail.tla", "formal/CpuFlagsTail-broken-exact.cfg", ".zig-cache/tlc-cpu-flags-exact", 12, "Invariant ExactKept is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/ArchdetectDirect.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ArchdetectPlain.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/LmodPython.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/LaterSetWins.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/UnsetRemoves.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/UntouchedStays.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/GuardLaunch.tla", "formal/GuardLaunch.cfg", ".zig-cache/tlc-guard-launch", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/GuardLaunch.tla", "formal/GuardLaunch-broken-arch.cfg", ".zig-cache/tlc-guard-launch-arch", 12, "Invariant ExecutableArchdetectIsDirect is violated");
    addScoutTlc(b, formal, tla_jar, "formal/GuardLaunch.tla", "formal/GuardLaunch-broken-lmod.cfg", ".zig-cache/tlc-guard-launch-lmod", 12, "Invariant LmodIsPython is violated");
    addScoutTlc(b, formal, tla_jar, "formal/GuardLaunch.tla", "formal/GuardLaunch-broken-apply.cfg", ".zig-cache/tlc-guard-launch-apply", 12, "Invariant NoApplyScript is violated");
    addScoutTlc(b, formal, tla_jar, "formal/GuardLaunch.tla", "formal/GuardLaunch-broken-plain.cfg", ".zig-cache/tlc-guard-launch-plain", 12, "Invariant PlainArchdetectGoesToBash is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/UntouchedLevel.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/HighLevel.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/SourcedLevel.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ClearedLevel.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/UntouchedPwd.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/SetPwd.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ClearedPwd.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/LogicalPwd.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/Fragment1001.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/FragmentHighBit.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/FragmentPastHighBit.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook.cfg", ".zig-cache/tlc-shell-book", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-untouched.cfg", ".zig-cache/tlc-shell-book-untouched", 12, "Invariant UntouchedLevelReturns is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-sourced.cfg", ".zig-cache/tlc-shell-book-sourced", 12, "Invariant SourcedLevelDrops is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-cap.cfg", ".zig-cache/tlc-shell-book-cap", 12, "Invariant HighLevelResets is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-pwd.cfg", ".zig-cache/tlc-shell-book-pwd", 12, "Invariant SetPwdStays is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-cwd.cfg", ".zig-cache/tlc-shell-book-cwd", 12, "Invariant PwdBecomesCwd is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-logical.cfg", ".zig-cache/tlc-shell-book-logical", 12, "Invariant PwdBecomesCwd is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-clear.cfg", ".zig-cache/tlc-shell-book-clear", 12, "Invariant ClearedPwdAbsent is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-named-set.cfg", ".zig-cache/tlc-shell-book-named-set", 12, "Invariant SetPwdStays is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ShellBook.tla", "formal/ShellBook-broken-named-clear.cfg", ".zig-cache/tlc-shell-book-named-clear", 12, "Invariant ClearedPwdAbsent is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/ExplainDecision.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ExplainStrict.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ExplainRecorded.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/Explain.tla", "formal/Explain.cfg", ".zig-cache/tlc-explain", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/Explain.tla", "formal/Explain-broken-write.cfg", ".zig-cache/tlc-explain-write", 12, "Invariant WritesNoState is violated");
    addScoutTlc(b, formal, tla_jar, "formal/Explain.tla", "formal/Explain-broken-decision.cfg", ".zig-cache/tlc-explain-decision", 12, "Invariant ExplainedIsGuard is violated");
    addScoutTlc(b, formal, tla_jar, "formal/Explain.tla", "formal/Explain-broken-strict.cfg", ".zig-cache/tlc-explain-strict", 12, "Invariant StrictFailedIs78 is violated");
    addScoutTlc(b, formal, tla_jar, "formal/Explain.tla", "formal/Explain-broken-modes.cfg", ".zig-cache/tlc-explain-modes", 12, "Invariant ExplainReplacesModes is violated");
    addScoutLean(b, formal, &lean_pin.step, "broken/IdenticalConfigs.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/SymlinkRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/NonRegularRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/MissingFileUsage.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CompareNeedsFile.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/EnvUnsetValue.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/TerminatedUsage.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig.cfg", ".zig-cache/tlc-compare-config", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-write.cfg", ".zig-cache/tlc-compare-config-write", 12, "Invariant NoStateWrite is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-identical.cfg", ".zig-cache/tlc-compare-config-identical", 12, "Invariant IdenticalNoDiff is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-symlink.cfg", ".zig-cache/tlc-compare-config-symlink", 12, "Invariant SymlinkRefused is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-nonregular.cfg", ".zig-cache/tlc-compare-config-nonregular", 12, "Invariant NonRegularRefused is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-missing.cfg", ".zig-cache/tlc-compare-config-missing", 12, "Invariant MissingIsUsage is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-none.cfg", ".zig-cache/tlc-compare-config-none", 12, "Invariant NoFileIsUsage is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-terminated.cfg", ".zig-cache/tlc-compare-config-terminated", 12, "Invariant TerminatedIsUsage is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CompareConfig.tla", "formal/CompareConfig-broken-env.cfg", ".zig-cache/tlc-compare-config-env", 12, "Invariant StoredEnvCompared is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/RecvBlocks.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/HungDrops.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ReadyReceives.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/WaitBound.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/HandoffBlocks.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ReapBlocks.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/WatchedSignals.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CompareExits2.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/PlainDiesByTerm.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/UnmatchedQuiet.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/WatchedCloses.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/MissingKilled.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait.cfg", ".zig-cache/tlc-statx-wait", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-recv.cfg", ".zig-cache/tlc-statx-wait-recv", 12, "Invariant RecvOnlyWhenReady is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-bound.cfg", ".zig-cache/tlc-statx-wait-bound", 12, "Invariant WaitBounded is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-signal.cfg", ".zig-cache/tlc-statx-wait-signal", 12, "Invariant WatchedStatSignals is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-compare.cfg", ".zig-cache/tlc-statx-wait-compare", 12, "Invariant CompareExits2 is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-plain.cfg", ".zig-cache/tlc-statx-wait-plain", 12, "Invariant PlainDiesByTerm is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-other.cfg", ".zig-cache/tlc-statx-wait-other", 12, "Invariant UnmatchedStaysQuiet is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-handoff.cfg", ".zig-cache/tlc-statx-wait-handoff", 12, "Invariant HandoffBounded is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-reap.cfg", ".zig-cache/tlc-statx-wait-reap", 12, "Invariant ReapBounded is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-hang.cfg", ".zig-cache/tlc-statx-wait-hang", 12, "Invariant HangDropsListener is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-close.cfg", ".zig-cache/tlc-statx-wait-close", 12, "Invariant ClosedAfterSignal is violated");
    addScoutTlc(b, formal, tla_jar, "formal/StatxWait.tla", "formal/StatxWait-broken-type.cfg", ".zig-cache/tlc-statx-wait-type", 12, "Invariant TypeOK is violated");

    for ([_][]const u8{ "FuzzInputs.lean", "ComparatorChallenges/Model.lean", "ComparatorChallenges/FuzzStep.lean", "ComparatorChallenges/Cgroup.lean", "ComparatorChallenges/Config.lean", "ComparatorChallenges/Syslog.lean", "ComparatorChallenges/Text.lean", "SyslogHost.lean", "ComparatorChallenges/SyslogHost.lean" }) |file| {
        addLakeLean(b, formal, &lean_pin.step, file);
    }
    addScoutLean(b, formal, &lean_pin.step, "broken/FuzzStepSafe.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/FuzzStepBounded.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/DebugLaneTraces.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CgroupEscapeRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CgroupInsideClimb.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CpuIdsBelowMax.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/TimeoutInRange.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ArgsLastValue.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ConfigStopsAtSection.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/SyslogRoundTrip.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/PenCanonical.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CompactIdempotent.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CommasThenCompact.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/EnvFirstWins.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/LinesHaveNoEnd.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/LowerIdempotent.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs.cfg", ".zig-cache/tlc-fuzz-inputs", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-type.cfg", ".zig-cache/tlc-fuzz-inputs-type", 12, "Invariant TypeOK is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-safe.cfg", ".zig-cache/tlc-fuzz-inputs-safe", 12, "Invariant FuzzUsesSafe is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-bound.cfg", ".zig-cache/tlc-fuzz-inputs-bound", 12, "Invariant FuzzBounded is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-debug.cfg", ".zig-cache/tlc-fuzz-inputs-debug", 12, "Invariant DebugLaneTraced is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-escape.cfg", ".zig-cache/tlc-fuzz-inputs-escape", 12, "Invariant CgroupStaysInside is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-climb.cfg", ".zig-cache/tlc-fuzz-inputs-climb", 12, "Invariant CgroupClimbKept is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-cpu.cfg", ".zig-cache/tlc-fuzz-inputs-cpu", 12, "Invariant CpuIdsBounded is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-timeout.cfg", ".zig-cache/tlc-fuzz-inputs-timeout", 12, "Invariant TimeoutPositive is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-args.cfg", ".zig-cache/tlc-fuzz-inputs-args", 12, "Invariant ArgsLastWins is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-config.cfg", ".zig-cache/tlc-fuzz-inputs-config", 12, "Invariant ConfigStops is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-syslog.cfg", ".zig-cache/tlc-fuzz-inputs-syslog", 12, "Invariant SyslogRoundTrips is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-pen.cfg", ".zig-cache/tlc-fuzz-inputs-pen", 12, "Invariant PenCanonical is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-json.cfg", ".zig-cache/tlc-fuzz-inputs-json", 12, "Invariant JsonCompact is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-env.cfg", ".zig-cache/tlc-fuzz-inputs-env", 12, "Invariant EnvFirstWins is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-lines.cfg", ".zig-cache/tlc-fuzz-inputs-lines", 12, "Invariant LinesSplit is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzInputs.tla", "formal/FuzzInputs-broken-lower.cfg", ".zig-cache/tlc-fuzz-inputs-lower", 12, "Invariant LowerMaps is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/ReversibleHost.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/SyslogHost.tla", "formal/SyslogHost.cfg", ".zig-cache/tlc-syslog-host", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/SyslogHost.tla", "formal/SyslogHost-broken-keep.cfg", ".zig-cache/tlc-syslog-host-keep", 12, "Invariant HostReversible is violated");
    addScoutTlc(b, formal, tla_jar, "formal/SyslogHost.tla", "formal/SyslogHost-broken-type.cfg", ".zig-cache/tlc-syslog-host-type", 12, "Invariant TypeOK is violated");

    for ([_][]const u8{
        "EnvRuleLine.lean",
        "ComparatorChallenges/EnvRuleLineModel.lean",
        "ComparatorChallenges/EnvRuleLine.lean",
        "Explain.lean",
        "ComparatorChallenges/ExplainModel.lean",
        "ComparatorChallenges/Explain.lean",
        "GuardLaunch.lean",
        "ComparatorChallenges/GuardLaunchModel.lean",
        "ComparatorChallenges/GuardLaunch.lean",
        "CheckConfig.lean",
        "ComparatorChallenges/CheckConfigModel.lean",
        "ComparatorChallenges/CheckConfig.lean",
        "ShellBook.lean",
        "ComparatorChallenges/ShellBookModel.lean",
        "ComparatorChallenges/ShellBook.lean",
        "CpuFlagsTail.lean",
        "ComparatorChallenges/CpuFlagsTailModel.lean",
        "ComparatorChallenges/CpuFlagsTail.lean",
        "BashNumber.lean",
        "ComparatorChallenges/BashNumberModel.lean",
        "ComparatorChallenges/BashNumber.lean",
        "CompareConfig.lean",
        "ComparatorChallenges/CompareConfigModel.lean",
        "ComparatorChallenges/CompareConfig.lean",
        "SiteCheck.lean",
        "ComparatorChallenges/SiteCheckModel.lean",
        "ComparatorChallenges/SiteCheck.lean",
        "FuzzSeeds.lean",
        "ComparatorChallenges/FuzzSeedsModel.lean",
        "ComparatorChallenges/FuzzSeeds.lean",
        "StatxWait.lean",
        "ComparatorChallenges/StatxWaitModel.lean",
        "ComparatorChallenges/StatxWait.lean",
        "ChallengeDiscovery.lean",
        "ComparatorChallenges/ChallengeDiscoveryModel.lean",
        "ComparatorChallenges/ChallengeDiscovery.lean",
    }) |file| {
        addLakeLean(b, formal, &lean_pin.step, file);
    }
    addScoutLean(b, formal, &lean_pin.step, "broken/FindingsNameRealLines.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CleanFileNoFindings.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/SitePackageKeysAccepted.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ExitFollowsFindings.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/BadLinesReported.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig.cfg", ".zig-cache/tlc-check-config", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-line.cfg", ".zig-cache/tlc-check-config-line", 12, "Invariant RealLines is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-clean.cfg", ".zig-cache/tlc-check-config-clean", 12, "Invariant CleanHasNone is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-site.cfg", ".zig-cache/tlc-check-config-site", 12, "Invariant SiteAccepted is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-bad.cfg", ".zig-cache/tlc-check-config-bad", 12, "Invariant BadReported is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-exit.cfg", ".zig-cache/tlc-check-config-exit", 12, "Invariant ExitFollowsFindings is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-write.cfg", ".zig-cache/tlc-check-config-write", 12, "Invariant NoStateWrite is violated");
    addScoutTlc(b, formal, tla_jar, "formal/CheckConfig.tla", "formal/CheckConfig-broken-type.cfg", ".zig-cache/tlc-check-config-type", 12, "Invariant TypeOK is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/Bash52RejectsNewline.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/Bash53SkipsSpace.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/TrailingWordUnreadable.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/ReleaseFollowsVersion.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/UnknownHostIsBash52.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/HostReadOnlyOnDifference.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber.cfg", ".zig-cache/tlc-bash-number", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-old.cfg", ".zig-cache/tlc-bash-number-old", 12, "Invariant OldRejectsNewline is violated");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-new.cfg", ".zig-cache/tlc-bash-number-new", 12, "Invariant NewSkipsNewline is violated");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-word.cfg", ".zig-cache/tlc-bash-number-word", 12, "Invariant WordUnreadable is violated");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-release.cfg", ".zig-cache/tlc-bash-number-release", 12, "Invariant ReleaseFollowsHost is violated");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-unknown.cfg", ".zig-cache/tlc-bash-number-unknown", 12, "Invariant UnknownHostIsOld is violated");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-read.cfg", ".zig-cache/tlc-bash-number-read", 12, "Invariant ReadOnlyOnDifference is violated");
    addScoutTlc(b, formal, tla_jar, "formal/BashNumber.tla", "formal/BashNumber-broken-type.cfg", ".zig-cache/tlc-bash-number-type", 12, "Invariant TypeOK is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/MovedSeedKeepsBytes.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/MovedSeedIsInSource.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/DrawsFrameAsSmithReads.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/SeedIsReadWhole.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/BinaryNameRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/BinaryContentRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/PlainOrAbsentCorpusAccepted.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/EveryStepWaitsForCorpus.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds.cfg", ".zig-cache/tlc-fuzz-seeds", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds-broken-bytes.cfg", ".zig-cache/tlc-fuzz-seeds-bytes", 12, "Invariant SeedKept is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds-broken-read.cfg", ".zig-cache/tlc-fuzz-seeds-read", 12, "Invariant SeedReadWhole is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds-broken-name.cfg", ".zig-cache/tlc-fuzz-seeds-name", 12, "Invariant BinaryNameRefused is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds-broken-content.cfg", ".zig-cache/tlc-fuzz-seeds-content", 12, "Invariant BinaryContentRefused is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds-broken-gate.cfg", ".zig-cache/tlc-fuzz-seeds-gate", 12, "Invariant EveryStepGated is violated");
    addScoutTlc(b, formal, tla_jar, "formal/FuzzSeeds.tla", "formal/FuzzSeeds-broken-type.cfg", ".zig-cache/tlc-fuzz-seeds-type", 12, "Invariant TypeOK is violated");

    addScoutLean(b, formal, &lean_pin.step, "broken/EveryJsonFound.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/OtherEntriesSkipped.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/FoundInNameOrder.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/EmptySetRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/UnnamedChallengeRefused.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/CheckedEqualsFound.lean", true);
    addScoutLean(b, formal, &lean_pin.step, "broken/BuildBeforeCheck.lean", true);
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery.cfg", ".zig-cache/tlc-challenge-discovery", 0, "No error has been found.");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-found.cfg", ".zig-cache/tlc-challenge-discovery-found", 12, "Invariant EveryChallengeFound is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-others.cfg", ".zig-cache/tlc-challenge-discovery-others", 12, "Invariant OnlyChallengesFound is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-empty.cfg", ".zig-cache/tlc-challenge-discovery-empty", 12, "Invariant EmptyRefused is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-orphan.cfg", ".zig-cache/tlc-challenge-discovery-orphan", 12, "Invariant OrphanRefused is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-checked.cfg", ".zig-cache/tlc-challenge-discovery-checked", 12, "Invariant CheckedEqualsDisk is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-build.cfg", ".zig-cache/tlc-challenge-discovery-build", 12, "Invariant BuiltBeforeCheck is violated");
    addScoutTlc(b, formal, tla_jar, "formal/ChallengeDiscovery.tla", "formal/ChallengeDiscovery-broken-type.cfg", ".zig-cache/tlc-challenge-discovery-type", 12, "Invariant TypeOK is violated");

    const comparator_mode = b.option([]const u8, "comparator-mode", "auto, comparator or fallback") orelse "auto";
    if (!std.mem.eql(u8, comparator_mode, "auto") and !std.mem.eql(u8, comparator_mode, "comparator") and !std.mem.eql(u8, comparator_mode, "fallback")) {
        std.debug.print("-Dcomparator-mode must be auto, comparator or fallback, found {s}\n", .{comparator_mode});
        std.process.exit(1);
    }
    const comparator_mod = b.createModule(.{
        .root_source_file = b.path("formal/comparator_check.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const comparator_exe = b.addExecutable(.{ .name = "comparator-check", .root_module = comparator_mod });
    const comparator_run = b.addRunArtifact(comparator_exe);
    comparator_run.addArg(comparator_mode);
    comparator_run.setCwd(b.path("formal"));
    comparator_run.has_side_effects = true;
    comparator_run.expectExitCode(0);
    comparator_run.step.dependOn(&lean_pin.step);
    const comparator_unit = b.addRunArtifact(b.addTest(.{ .root_module = comparator_mod }));
    const comparator = b.step("comparator", "Check the Lean 4 solutions against formal/ComparatorChallenges/");
    comparator.dependOn(&comparator_unit.step);
    comparator.dependOn(&comparator_run.step);
    formal.dependOn(comparator);

    const corpus_mod = b.createModule(.{
        .root_source_file = b.path("zig/fuzz_corpus_check.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const corpus_run = b.addRunArtifact(b.addExecutable(.{ .name = "fuzz-corpus-check", .root_module = corpus_mod }));
    corpus_run.setCwd(b.path("."));
    corpus_run.has_side_effects = true;
    corpus_run.expectExitCode(0);
    b.step("fuzz-corpus-check", "Refuse a binary file, a .bin or .gz name in any letter case, a directory or a symlink in zig/fuzz_corpus/").dependOn(&corpus_run.step);

    const fuzz_replay = b.addTest(.{ .root_module = guardModule(b, "zig/fuzz_test.zig", target, optimize, strip, options.createModule()) });

    // Debug mode in Zig 0.17.1 can stop the fuzzer with "pcs_len was zero",
    // so the fuzz tests are compiled in safe optimization.
    const fuzz_tests = b.addTest(.{ .root_module = guardModule(b, "zig/fuzz_test.zig", target, .ReleaseSafe, false, options.createModule()) });
    const run_fuzz_tests = b.addRunArtifact(fuzz_tests);
    run_fuzz_tests.step.dependOn(&corpus_run.step);
    b.step("fuzz-tests", "Run the fuzz tests in safe optimization, fuzzing under --fuzz").dependOn(&run_fuzz_tests.step);

    const fuzz_limit = b.option(u32, "fuzz-limit", "Iterations of zig build fuzz, from 1 to 1000000") orelse 1000;
    if (fuzz_limit == 0 or fuzz_limit > 1_000_000) {
        std.debug.print("-Dfuzz-limit must be from 1 to 1000000, found {d}\n", .{fuzz_limit});
        std.process.exit(1);
    }
    // Zig 0.17.1 hides -Doptimize when preferred_optimize_mode is set.
    // --release=safe selects that preferred mode, which is safe.
    // The same compiler prints a fuzz crash and still exits 0, so fuzz-gate
    // watches the command output.
    const gate_mod = b.createModule(.{
        .root_source_file = b.path("zig/fuzz_gate.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    const fuzz_run = b.addRunArtifact(b.addExecutable(.{ .name = "fuzz-gate", .root_module = gate_mod }));
    fuzz_run.addArg(b.graph.zig_exe);
    fuzz_run.addArg("build");
    fuzz_run.addArg("fuzz-tests");
    fuzz_run.addArg("--release=safe");
    fuzz_run.addArg(b.fmt("--fuzz={d}", .{fuzz_limit}));
    fuzz_run.addArg("--summary");
    fuzz_run.addArg("all");
    if (!target.query.isNative()) {
        const triple = target.result.zigTriple(b.allocator) catch @panic("out of memory");
        fuzz_run.addArg(b.fmt("-Dtarget={s}", .{triple}));
    }
    fuzz_run.setCwd(b.path("."));
    fuzz_run.has_side_effects = true;
    fuzz_run.expectExitCode(0);
    const fuzz = b.step("fuzz", "Fuzz the eessi-arch-guard parsers in safe optimization with a bounded --fuzz limit");
    fuzz.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = gate_mod })).step);
    fuzz.dependOn(&fuzz_run.step);
    gateRuns(fuzz, &corpus_run.step);

    // Error return traces and SafeAllocator allocation traces are kept
    // only in an unstripped Debug build.
    const debug_unit = b.addTest(.{ .root_module = guardModule(b, "zig/main.zig", target, .debug, false, options.createModule()) });
    const unit_debug = b.step("unit-debug", "Run the Zig unit tests in an unstripped Debug build that keeps error and allocation traces");
    unit_debug.dependOn(&b.addRunArtifact(debug_unit).step);

    const test_step = b.step("test", "Run the Zig unit tests and the mount and revision checks");
    test_step.dependOn(&b.addRunArtifact(unit).step);
    test_step.dependOn(&b.addRunArtifact(fuzz_replay).step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = gate_mod })).step);
    test_step.dependOn(unit_debug);
    addCheckJson(b, exe, test_step);
    addHelpQuote(b, target, optimize, exe, test_step);

    // The Python test suite against this binary, run in the build root:
    // -s tests is relative, and zig build may be started in a subdirectory.
    const arch_double = addDouble(b, target, "eessi-archdetect-double", "tests/stubs/archdetect.zig");
    const smi_double = addDouble(b, target, "nvidia-smi-double", "tests/stubs/nvidia_smi.zig");
    const lmod_double = addDouble(b, target, "lmod-double", "tests/stubs/lmod.zig");
    const suite_launch = addDouble(b, target, "suite-launch", "tests/suite_launch.zig");
    const build_version = addDouble(b, target, "build-version", "tests/build_version.zig");
    const native_cases = addDouble(b, target, "native-cases", "tests/native_cases.zig");
    const verify_harness = addDouble(b, target, "verify-harness", "tests/verify_harness.zig");
    const pwd_named = addDouble(b, target, "pwd-named", "tests/pwd_named.zig");
    const claim_check = addDouble(b, target, "claim-check", "tests/claim_check.zig");

    const native = b.addRunArtifact(native_cases);
    native.addArtifactArg(exe);
    native.addArtifactArg(arch_double);
    native.addArtifactArg(smi_double);
    native.addArtifactArg(lmod_double);
    native.setCwd(b.path("."));
    native.expectExitCode(0);
    native.has_side_effects = true;
    const native_step = b.step("native-cases", "Run the Zig cases of the guard's archdetect and Lmod launches");
    native_step.dependOn(&native.step);
    test_step.dependOn(native_step);

    const verify = b.addRunArtifact(verify_harness);
    verify.addArtifactArg(lmod_double);
    verify.setCwd(b.path("."));
    verify.expectExitCode(0);
    verify.has_side_effects = true;
    const verify_step = b.step("verify-harness", "Check Bash's shell level and logical PWD, and the Lmod double");
    verify_step.dependOn(&verify.step);
    test_step.dependOn(verify_step);

    const pwd = b.addRunArtifact(pwd_named);
    pwd.addArtifactArg(exe);
    pwd.addArtifactArg(lmod_double);
    pwd.setCwd(b.path("."));
    pwd.expectExitCode(0);
    pwd.has_side_effects = true;
    const pwd_step = b.step("pwd-named", "Check a set or cleared PWD when the old PWD names the working directory");
    pwd_step.dependOn(&pwd.step);
    test_step.dependOn(pwd_step);

    const claim = b.addRunArtifact(claim_check);
    claim.addArtifactArg(exe);
    claim.addArtifactArg(lmod_double);
    claim.setCwd(b.path("."));
    claim.expectExitCode(0);
    claim.has_side_effects = true;
    const claim_step = b.step("claim-check", "Check the restore helper against Lmod's python launch and Bash");
    claim_step.dependOn(&claim.step);
    test_step.dependOn(claim_step);

    const suite = b.addRunArtifact(suite_launch);
    suite.addArtifactArg(exe);
    suite.addArtifactArg(arch_double);
    suite.addArtifactArg(smi_double);
    suite.addArtifactArg(lmod_double);
    suite.setCwd(b.path("."));
    suite.expectExitCode(0);
    // The cache hashes the binary, not the Python files the suite reads.
    suite.has_side_effects = true;
    // test_utf8_output_decodes_with_utf8_mode_off clears TOOL_BIN and reads
    // zig-out/bin/eessi-arch-guard.
    suite.step.dependOn(b.getInstallStep());
    suite.step.dependOn(&corpus_run.step);
    const suite_step = b.step("suite", "Run the Python test suite against the binary");
    suite_step.dependOn(&suite.step);
    suite_step.dependOn(b.getInstallStep());

    const version_check = b.addRunArtifact(build_version);
    version_check.addDirectoryArg(b.path("."));
    version_check.addArg(b.graph.zig_exe);
    version_check.setCwd(b.path("."));
    version_check.expectExitCode(0);
    version_check.has_side_effects = true;
    b.step("build-version", "Check that --version carries build.zig.zon's version and -Dcommit").dependOn(&version_check.step);
    test_step.dependOn(&version_check.step);

    const stubs = b.step("stubs", "Install the Zig test doubles of eessi_archdetect.sh, nvidia-smi and Lmod");
    stubs.dependOn(&b.addInstallArtifact(arch_double, .{}).step);
    stubs.dependOn(&b.addInstallArtifact(smi_double, .{}).step);
    stubs.dependOn(&b.addInstallArtifact(lmod_double, .{}).step);
    stubs.dependOn(&b.addInstallArtifact(suite_launch, .{}).step);
    stubs.dependOn(&b.addInstallArtifact(native_cases, .{}).step);
    b.getInstallStep().dependOn(stubs);
    test_step.dependOn(stubs);
    gateRuns(test_step, &corpus_run.step);
}

fn addDouble(b: *std.Build, target: std.Build.ResolvedTarget, name: []const u8, source: []const u8) *std.Build.Step.Compile {
    const double_mod = b.createModule(.{
        .root_source_file = b.path(source),
        .target = target,
        .optimize = .ReleaseSafe,
    });
    return b.addExecutable(.{ .name = name, .root_module = double_mod, .linkage = .static });
}

const site_modules = "/opt/site/modules/all";
const eessi_modules = "/cvmfs/software.eessi.io/versions/2026.06/software/linux/x86_64/amd/zen4/modules/all";
const wide_count = "18446744073709551615";
const signed_max = "9223372036854775807";
const signed_past = "9223372036854775808";
const unsigned_past = "18446744073709551616";

const CheckJson = struct {
    name: []const u8,
    args: []const []const u8,
    code: u8,
    stdout: []const u8,
    stderr: []const u8,
};

fn addCheckJson(b: *std.Build, exe: *std.Build.Step.Compile, test_step: *std.Build.Step) void {
    const files = b.addWriteFiles();
    _ = files.add("mount-cvmfs", "36 35 0:36 / / rw,relatime - ext4 /dev/sda1 rw\n" ++
        "47 36 0:47 / /cvmfs/software.eessi.io rw,nosuid,nodev - fuse.cvmfs software.eessi.io rw\n");
    _ = files.add("mount-plain", "36 35 0:36 / / rw - ext4 /dev/sda1 rw\n");
    _ = files.add("mount-empty", "");
    _ = files.add("rev42", "Revision: 42\n");
    _ = files.add("rev-none", "Connected via proxy DIRECT\n");
    _ = files.add("rev-wide", "Revision: " ++ wide_count ++ "\n");
    _ = files.add("rev-signed", "Revision: " ++ signed_max ++ "\n");
    _ = files.add("rev-past", "Revision: " ++ signed_past ++ "\n");
    _ = files.add("rev-over", "Revision: " ++ unsigned_past ++ "\n");
    _ = files.add("same.conf", "timeout = 60\n");
    _ = files.add("draft.conf", "hide_toolchains = 1\ncolour = blue\ntimeout = 0\n[[env]]\ntarget = x86_64/*\n");
    _ = files.add("rules.conf", "timeout = 15\n\n[[env]]\nset.UCX_TLS = rc,sm,self\n");
    _ = files.add("empty.conf", "");
    _ = files.add("lines.conf", "timeout 60\ncolour = blue\ntimeout = 30\ntimeout = 20\n[[env]]\nset.1BAD = x\nset.SLURM_JOB_ID = 1\n[[env]]\n");
    const root = files.getDirectory();
    const site_first = site_modules ++ ":" ++ eessi_modules;
    const eessi_first = eessi_modules ++ ":" ++ site_modules;
    const mount_text = "ok   /cvmfs/software.eessi.io is on a cvmfs mount (fuse.cvmfs)\n" ++
        "ok   site modules " ++ site_modules ++ " precede " ++ eessi_modules ++ "\n";
    const behind_wide = "behind revision 42 is older than " ++ wide_count ++ "\n";
    const checks = [_]CheckJson{
        .{
            .name = "check-mount json replaces a passing report",
            .args = &.{ "--check-mount", "--site", site_modules, "--eessi", eessi_modules, "--modulepath", site_first, "--mountinfo", "mount-cvmfs", "--json" },
            .code = 0,
            .stdout = "{\"eessi\": \"" ++ eessi_modules ++ "\", \"exit\": 0, \"exit_semantic\": \"ok\", \"fstype\": \"fuse.cvmfs\", \"kind\": \"check-mount\", \"message\": null, \"mount\": \"cvmfs\", \"order\": \"site_first\", \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"" ++ site_modules ++ "\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-mount json names eessi-first",
            .args = &.{ "--check-mount", "--site", site_modules, "--eessi", eessi_modules, "--modulepath", eessi_first, "--mountinfo", "mount-cvmfs", "--json" },
            .code = 1,
            .stdout = "{\"eessi\": \"" ++ eessi_modules ++ "\", \"exit\": 1, \"exit_semantic\": \"failed\", \"fstype\": \"fuse.cvmfs\", \"kind\": \"check-mount\", \"message\": null, \"mount\": \"cvmfs\", \"order\": \"eessi_first\", \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"" ++ site_modules ++ "\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-mount json names another filesystem",
            .args = &.{ "--check-mount", "--site", site_modules, "--eessi", eessi_modules, "--modulepath", site_first, "--mountinfo", "mount-plain", "--json" },
            .code = 1,
            .stdout = "{\"eessi\": \"" ++ eessi_modules ++ "\", \"exit\": 1, \"exit_semantic\": \"failed\", \"fstype\": \"ext4\", \"kind\": \"check-mount\", \"message\": null, \"mount\": \"other\", \"order\": \"site_first\", \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"" ++ site_modules ++ "\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-mount json names a missing mount",
            .args = &.{ "--check-mount", "--site", site_modules, "--eessi", eessi_modules, "--modulepath", site_first, "--mountinfo", "mount-empty", "--json" },
            .code = 1,
            .stdout = "{\"eessi\": \"" ++ eessi_modules ++ "\", \"exit\": 1, \"exit_semantic\": \"failed\", \"fstype\": null, \"kind\": \"check-mount\", \"message\": null, \"mount\": \"absent\", \"order\": \"site_first\", \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"" ++ site_modules ++ "\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-mount json keeps a usage error on stderr",
            .args = &.{ "--check-mount", "--json", "--mountinfo", "mount-cvmfs" },
            .code = 2,
            .stdout = "{\"eessi\": null, \"exit\": 2, \"exit_semantic\": \"invalid\", \"fstype\": null, \"kind\": \"check-mount\", \"message\": \"--check-mount needs --site and --eessi, or EESSI_SITE_SOFTWARE_PATH and EESSI_SOFTWARE_PATH\", \"mount\": null, \"order\": null, \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": null}\n",
            .stderr = "eessi-arch-guard: --check-mount needs --site and --eessi, or EESSI_SITE_SOFTWARE_PATH and EESSI_SOFTWARE_PATH\n",
        },
        .{
            .name = "check-mount json keeps a given usage-error path as given",
            .args = &.{ "--check-mount", "--json", "--eessi", "/cvmfs/software.eessi.io/versions/2026.06/software/linux/x86_64/amd/zen4/", "--mountinfo", "mount-cvmfs" },
            .code = 2,
            .stdout = "{\"eessi\": \"/cvmfs/software.eessi.io/versions/2026.06/software/linux/x86_64/amd/zen4\", \"exit\": 2, \"exit_semantic\": \"invalid\", \"fstype\": null, \"kind\": \"check-mount\", \"message\": \"--check-mount needs --site and --eessi, or EESSI_SITE_SOFTWARE_PATH and EESSI_SOFTWARE_PATH\", \"mount\": null, \"order\": null, \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": null}\n",
            .stderr = "eessi-arch-guard: --check-mount needs --site and --eessi, or EESSI_SITE_SOFTWARE_PATH and EESSI_SOFTWARE_PATH\n",
        },
        .{
            .name = "check-mount json names a missing mount table",
            .args = &.{ "--check-mount", "--json", "--site", site_modules, "--eessi", eessi_modules, "--mountinfo", "absent" },
            .code = 2,
            .stdout = "{\"eessi\": \"" ++ eessi_modules ++ "\", \"exit\": 2, \"exit_semantic\": \"invalid\", \"fstype\": null, \"kind\": \"check-mount\", \"message\": \"cannot read absent: [Errno 2] No such file or directory\", \"mount\": null, \"order\": null, \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"" ++ site_modules ++ "\"}\n",
            .stderr = "eessi-arch-guard: cannot read absent: [Errno 2] No such file or directory\n",
        },
        .{
            .name = "check-mount text report stays without json",
            .args = &.{ "--check-mount", "--site", site_modules, "--eessi", eessi_modules, "--modulepath", site_first, "--mountinfo", "mount-cvmfs" },
            .code = 0,
            .stdout = mount_text,
            .stderr = "",
        },
        .{
            .name = "check-revision json reports the revision",
            .args = &.{ "--check-revision", "--stat", "rev42", "--json" },
            .code = 0,
            .stdout = "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": null, \"minimum\": null, \"revision\": 42, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-revision json names a revision that is behind",
            .args = &.{ "--check-revision", "--stat", "rev42", "--min", "50", "--json" },
            .code = 1,
            .stdout = "{\"exit\": 1, \"exit_semantic\": \"behind\", \"kind\": \"check-revision\", \"message\": null, \"minimum\": 50, \"revision\": 42, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "behind revision 42 is older than 50\n",
        },
        .{
            .name = "check-revision json names a missing revision",
            .args = &.{ "--check-revision", "--stat", "rev-none", "--min", "50", "--json" },
            .code = 2,
            .stdout = "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": \"no revision in the stat output\", \"minimum\": 50, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "eessi-arch-guard: no revision in the stat output\n",
        },
        .{
            .name = "check-revision json names a missing stat argument",
            .args = &.{ "--check-revision", "--json" },
            .code = 2,
            .stdout = "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": \"--check-revision needs --stat FILE\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": null}\n",
            .stderr = "eessi-arch-guard: --check-revision needs --stat FILE\n",
        },
        .{
            .name = "check-revision json names a bad minimum",
            .args = &.{ "--check-revision", "--stat", "rev42", "--min", "many", "--json" },
            .code = 2,
            .stdout = "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": \"--min needs an integer, got 'many'\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "eessi-arch-guard: --min needs an integer, got 'many'\n",
        },
        .{
            .name = "check-revision json names a minimum past signed 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev42", "--min", wide_count, "--json" },
            .code = 1,
            .stdout = "{\"exit\": 1, \"exit_semantic\": \"behind\", \"kind\": \"check-revision\", \"message\": \"behind revision 42 is older than " ++ wide_count ++ "\", \"minimum\": null, \"revision\": 42, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = behind_wide,
        },
        .{
            .name = "check-revision text prints a minimum past signed 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev42", "--min", wide_count },
            .code = 1,
            .stdout = "",
            .stderr = behind_wide,
        },
        .{
            .name = "check-revision json names a revision past signed 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev-wide", "--json" },
            .code = 0,
            .stdout = "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": \"revision " ++ wide_count ++ "\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-revision text prints a revision past signed 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev-wide" },
            .code = 0,
            .stdout = "revision " ++ wide_count ++ "\n",
            .stderr = "",
        },
        .{
            .name = "check-revision json keeps the largest signed count",
            .args = &.{ "--check-revision", "--stat", "rev-signed", "--json" },
            .code = 0,
            .stdout = "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": null, \"minimum\": null, \"revision\": " ++ signed_max ++ ", \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-revision json names one past the signed count",
            .args = &.{ "--check-revision", "--stat", "rev-past", "--json" },
            .code = 0,
            .stdout = "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": \"revision " ++ signed_past ++ "\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-revision json names both counts past signed 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev-wide", "--min", wide_count, "--json" },
            .code = 0,
            .stdout = "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": \"revision " ++ wide_count ++ " is at least " ++ wide_count ++ "\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "",
        },
        .{
            .name = "check-revision text prints a revision that meets a wide minimum",
            .args = &.{ "--check-revision", "--stat", "rev-wide", "--min", wide_count },
            .code = 0,
            .stdout = "revision " ++ wide_count ++ "\n",
            .stderr = "",
        },
        .{
            .name = "check-revision json keeps the error when the minimum is past signed 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev-none", "--min", wide_count, "--json" },
            .code = 2,
            .stdout = "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": \"no revision in the stat output\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "eessi-arch-guard: no revision in the stat output\n",
        },
        .{
            .name = "check-revision json rejects a count past 64 bits",
            .args = &.{ "--check-revision", "--stat", "rev-over", "--json" },
            .code = 2,
            .stdout = "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": \"no revision in the stat output\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
            .stderr = "eessi-arch-guard: no revision in the stat output\n",
        },
        .{
            .name = "compare-config agrees when the decision does not change",
            .args = &.{ "--compare-config", "same.conf" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "compare-config json is one document when the decisions agree",
            .args = &.{ "--compare-config", "same.conf", "--json" },
            .code = 0,
            .stdout = "{\"diffs\": [], \"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"compare-config\", \"message\": null, \"schema_version\": 1}\n",
            .stderr = "",
        },
        .{
            .name = "compare-config ignores env rules when the decision skips",
            .args = &.{ "--compare-config", "rules.conf" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "compare-config json names a missing file",
            .args = &.{ "--compare-config", "absent.conf", "--json" },
            .code = 2,
            .stdout = "{\"diffs\": [], \"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"compare-config\", \"message\": \"cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\", \"schema_version\": 1}\n",
            .stderr = "eessi-arch-guard: cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\n",
        },
        .{
            .name = "compare-config text names a missing file on stderr",
            .args = &.{ "--compare-config", "absent.conf" },
            .code = 2,
            .stdout = "",
            .stderr = "eessi-arch-guard: cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\n",
        },
        .{
            .name = "compare-config json needs a file",
            .args = &.{ "--compare-config", "--json" },
            .code = 2,
            .stdout = "{\"diffs\": [], \"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"compare-config\", \"message\": \"--compare-config needs one configuration file\", \"schema_version\": 1}\n",
            .stderr = "eessi-arch-guard: --compare-config needs one configuration file\n",
        },
        .{
            .name = "check-config prints nothing for a clean file",
            .args = &.{ "--check-config", "rules.conf" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "check-config names each reported line",
            .args = &.{ "--check-config", "draft.conf" },
            .code = 1,
            .stdout = "line 2: unknown key\nline 3: invalid value\nline 4: empty [[env]] block\n",
            .stderr = "",
        },
        .{
            .name = "check-config json is one document",
            .args = &.{ "--check-config=draft.conf", "--json" },
            .code = 1,
            .stdout = "{\"exit\": 1, \"exit_semantic\": \"findings\", \"findings\": [{\"line\": 2, \"reason\": \"unknown key\"}, {\"line\": 3, \"reason\": \"invalid value\"}, {\"line\": 4, \"reason\": \"empty [[env]] block\"}], \"kind\": \"check-config\", \"message\": null, \"schema_version\": 1}\n",
            .stderr = "",
        },
        .{
            .name = "check-config runs no chain and sends no syslog event",
            .args = &.{ "--check-config", "same.conf", "--chain", "/bin/false", "--syslog", "udp://127.0.0.1:9" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "check-config names a missing file on stderr",
            .args = &.{ "--check-config", "absent.conf" },
            .code = 2,
            .stdout = "",
            .stderr = "eessi-arch-guard: cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\n",
        },
        .{
            .name = "check-config json names a missing file",
            .args = &.{ "--check-config", "absent.conf", "--json" },
            .code = 2,
            .stdout = "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"findings\": [], \"kind\": \"check-config\", \"message\": \"cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\", \"schema_version\": 1}\n",
            .stderr = "eessi-arch-guard: cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\n",
        },
        .{
            .name = "check-config names a missing equals, a duplicate key, a bad variable and an empty block",
            .args = &.{ "--check-config", "lines.conf" },
            .code = 1,
            .stdout = "line 1: no equals sign on this line\nline 2: unknown key\nline 4: duplicate key\nline 6: invalid variable name\nline 7: protected variable\nline 8: empty [[env]] block\n",
            .stderr = "",
        },
        .{
            .name = "check-config json names those lines",
            .args = &.{ "--json", "--check-config", "lines.conf" },
            .code = 1,
            .stdout = "{\"exit\": 1, \"exit_semantic\": \"findings\", \"findings\": [{\"line\": 1, \"reason\": \"no equals sign on this line\"}, {\"line\": 2, \"reason\": \"unknown key\"}, {\"line\": 4, \"reason\": \"duplicate key\"}, {\"line\": 6, \"reason\": \"invalid variable name\"}, {\"line\": 7, \"reason\": \"protected variable\"}, {\"line\": 8, \"reason\": \"empty [[env]] block\"}], \"kind\": \"check-config\", \"message\": null, \"schema_version\": 1}\n",
            .stderr = "",
        },
        .{
            .name = "check-config keeps the last file",
            .args = &.{ "--check-config", "rules.conf", "--check-config", "draft.conf" },
            .code = 1,
            .stdout = "line 2: unknown key\nline 3: invalid value\nline 4: empty [[env]] block\n",
            .stderr = "",
        },
        .{
            .name = "check-config equals form keeps the last file",
            .args = &.{ "--check-config=draft.conf", "--check-config=rules.conf" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "check-config prints nothing for an empty file",
            .args = &.{ "--check-config", "empty.conf" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "check-config json is empty when the file is clean",
            .args = &.{ "--check-config=rules.conf", "--json" },
            .code = 0,
            .stdout = "{\"exit\": 0, \"exit_semantic\": \"ok\", \"findings\": [], \"kind\": \"check-config\", \"message\": null, \"schema_version\": 1}\n",
            .stderr = "",
        },
        .{
            .name = "check-config refuses a directory",
            .args = &.{ "--check-config", "." },
            .code = 2,
            .stdout = "",
            .stderr = "eessi-arch-guard: . is not a regular file\n",
        },
        .{
            .name = "check-config reports a bad timeout after it reads the file",
            .args = &.{ "--check-config", "rules.conf", "--timeout=0" },
            .code = 0,
            .stdout = "",
            .stderr = "eessi-arch-guard: --timeout is not a positive number of seconds at most 2147483.647\n",
        },
        .{
            .name = "check-config reports a bad timeout when the file is missing",
            .args = &.{ "--check-config", "absent.conf", "--timeout", "0" },
            .code = 2,
            .stdout = "",
            .stderr = "eessi-arch-guard: --timeout is not a positive number of seconds at most 2147483.647\n" ++
                "eessi-arch-guard: cannot read absent.conf: [Errno 2] No such file or directory: 'absent.conf'\n",
        },
        .{
            .name = "compare-config runs before check-config",
            .args = &.{ "--compare-config", "same.conf", "--check-config", "draft.conf" },
            .code = 0,
            .stdout = "",
            .stderr = "",
        },
        .{
            .name = "compare-config json runs before check-config",
            .args = &.{ "--check-config", "draft.conf", "--compare-config", "same.conf", "--json" },
            .code = 0,
            .stdout = "{\"diffs\": [], \"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"compare-config\", \"message\": null, \"schema_version\": 1}\n",
            .stderr = "",
        },
        .{
            .name = "check-mount runs before check-config",
            .args = &.{ "--check-mount", "--site", site_modules, "--eessi", eessi_modules, "--modulepath", site_first, "--mountinfo", "mount-cvmfs", "--check-config", "draft.conf" },
            .code = 0,
            .stdout = mount_text,
            .stderr = "",
        },
        .{
            .name = "check-revision runs before check-config",
            .args = &.{ "--check-revision", "--stat", "rev42", "--check-config", "draft.conf" },
            .code = 0,
            .stdout = "revision 42\n",
            .stderr = "",
        },
    };
    for (checks) |check| {
        const run = b.addRunArtifact(exe);
        run.setName(check.name);
        run.setCwd(root);
        run.clearEnvironment();
        run.setEnvironmentVariable("LANG", "C");
        run.setEnvironmentVariable("LC_ALL", "C");
        run.addArgs(check.args);
        run.expectExitCode(check.code);
        run.expectStdOutEqual(check.stdout);
        run.expectStdErrEqual(check.stderr);
        test_step.dependOn(&run.step);
    }
}

fn addHelpQuote(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    exe: *std.Build.Step.Compile,
    test_step: *std.Build.Step,
) void {
    const mod = b.createModule(.{
        .root_source_file = b.path("zig/quote_check.zig"),
        .target = target,
        .optimize = optimize,
    });
    const checker = b.addExecutable(.{ .name = "quote-check", .root_module = mod });
    const run = b.addRunArtifact(checker);
    run.setName("help page quotes the command text");
    run.addArtifactArg(exe);
    run.addFileArg(b.path("docs/orgmode/reference/cli.org"));
    run.addFileArg(b.path("tests/golden/cli-output.txt"));
    run.addFileArg(b.path("share/cvmfsrev.py"));
    run.expectExitCode(0);
    test_step.dependOn(&run.step);
}
