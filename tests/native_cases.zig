//! Black-box cases for the guard's archdetect and Lmod launches.
//! argv: native-cases GUARD ARCHDETECT NVIDIA_SMI LMOD

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Env = *std.process.Environ.Map;

const zen2 = "x86_64/amd/zen2";
const zen4 = "x86_64/amd/zen4";

const Ran = struct {
    code: u8,
    /// Signal number when the process died by a signal, otherwise 0.
    term_sig: u8 = 0,
    stdout: []const u8,
    stderr: []const u8,
    /// Extra text from a watched run, empty for an ordinary run.
    note: []const u8 = "",
    /// Successful listener reads.
    saw: usize = 0,
    /// Last listener-read errno. Zero is success.
    recv_err: u16 = 0,
};

const Site = struct {
    root: []const u8,
    prefix: []const u8,
    init: []const u8,
    bindir: []const u8,
    lmod: []const u8,
    cpuinfo: []const u8,
    tmp: []const u8,
};

const Driver = struct {
    a: Allocator,
    io: std.Io,
    guard: []const u8,
    arch: []const u8,
    smi: []const u8,
    lmod: []const u8,
    base: []const u8,
    require_native: bool,
    failures: u32 = 0,
    count: u32 = 0,
    serial: u32 = 0,
    /// A develop binary. When set, a SIGTERM without `--compare-config` is
    /// compared with it byte for byte.
    baseline: ?[]const u8 = null,

    fn unavailable(d: *Driver, reason: []const u8) void {
        if (d.require_native) {
            d.fail("required native check unavailable", reason);
        } else {
            std.debug.print("skip {s}\n", .{reason});
        }
    }

    fn fail(d: *Driver, name: []const u8, detail: []const u8) void {
        d.failures += 1;
        std.debug.print("FAIL {s}: {s}\n", .{ name, detail });
    }

    fn pass(d: *Driver, name: []const u8) void {
        d.count += 1;
        std.debug.print("ok {s}\n", .{name});
    }

    fn expect(d: *Driver, name: []const u8, ok: bool, detail: []const u8) void {
        if (ok) d.pass(name) else d.fail(name, detail);
    }

    fn site(d: *Driver) !Site {
        d.serial += 1;
        const root = try std.fmt.allocPrint(d.a, "{s}/site-{d}", .{ d.base, d.serial });
        const prefix = try join(d.a, &.{ root, "prefix" });
        const init = try join(d.a, &.{ prefix, "init" });
        const bindir = try join(d.a, &.{ root, "bin" });
        const tmp = try join(d.a, &.{ root, "temp" });
        try mkdir(d.io, init);
        try mkdir(d.io, bindir);
        try mkdir(d.io, tmp);
        chmod(d.a, tmp, 0o700);
        const s: Site = .{
            .root = root,
            .prefix = prefix,
            .init = init,
            .bindir = bindir,
            .lmod = try join(d.a, &.{ bindir, "lmod" }),
            .cpuinfo = try join(d.a, &.{ root, "cpuinfo" }),
            .tmp = tmp,
        };
        try copyExe(d.a, d.io, d.arch, try join(d.a, &.{ init, "eessi_archdetect.sh" }));
        try copyExe(d.a, d.io, d.smi, try join(d.a, &.{ bindir, "nvidia-smi" }));
        try copyExe(d.a, d.io, d.lmod, s.lmod);
        for ([_][]const u8{ zen2, zen4 }) |cpu| {
            try addCpu(d.a, d.io, s, cpu);
            try addModule(d.a, d.io, s, cpu, "R/4.4.2");
        }
        try write(d.io, s.cpuinfo, "eessi_arch_matches: x86_64/amd/zen2:x86_64/generic\n");
        return s;
    }

    fn env(d: *Driver, s: Site) !std.process.Environ.Map {
        var m: std.process.Environ.Map = .init(d.a);
        const modules = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/modules/all", .{ s.prefix, zen4 });
        const soft = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/software/R/4.4.2", .{ s.prefix, zen4 });
        const cpu_bin = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/bin", .{ s.prefix, zen4 });
        const path = try std.fmt.allocPrint(d.a, "{s}:{s}/bin:{s}:/usr/bin:/bin", .{ s.bindir, soft, cpu_bin });
        try m.put("PATH", path);
        try m.put("HOME", s.tmp);
        try m.put("TMPDIR", s.tmp);
        try m.put("USER", "tester");
        try m.put("LANG", "C");
        try m.put("LC_ALL", "C");
        try m.put("EESSI_PREFIX", s.prefix);
        try m.put("EESSI_OS_TYPE", "linux");
        try m.put("EESSI_INIT_PREFIX", s.init);
        try m.put("EESSI_VERSION", "2025.06");
        try m.put("EESSI_SOFTWARE_SUBDIR", zen4);
        try m.put("EESSI_PROC_CPUINFO", s.cpuinfo);
        try m.put("LOADEDMODULES", "EESSI/2025.06:R/4.4.2");
        try m.put("MODULEPATH", modules);
        try m.put("LMOD_CMD", s.lmod);
        try m.put("EESSI_TEST_GPU", "none");
        try m.put("EESSI_TEST_NVIDIA_SMI", try join(d.a, &.{ s.bindir, "nvidia-smi" }));
        try m.put("EESSI_TEST_GPU_CC", "9.0");
        try m.put("EESSI_TEST_BASE_PATH", try std.fmt.allocPrint(d.a, "{s}:/usr/bin:/bin", .{s.bindir}));
        try m.put("_ModuleTable001_", "table-for-x86_64-amd-zen4");
        try m.put("EBROOTR", soft);
        try m.put("EBVERSIONR", "4.4.2");
        return m;
    }
};

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 5) {
        std.debug.print("usage: native-cases GUARD ARCHDETECT NVIDIA_SMI LMOD\n", .{});
        return 2;
    }
    const tmp = init.environ_map.get("TMPDIR") orelse "/tmp";
    const base = try std.fmt.allocPrint(a, "{s}/eag-native.{d}", .{ tmp, linux.getpid() });
    try mkdir(init.io, base);
    chmod(a, base, 0o700);
    var d: Driver = .{
        .a = a,
        .io = init.io,
        .guard = args[1],
        .arch = args[2],
        .smi = args[3],
        .lmod = args[4],
        .base = base,
        .require_native = std.mem.eql(u8, init.environ_map.get("EESSI_GUARD_REQUIRE_NATIVE") orelse "", "1"),
        .baseline = blk: {
            const path = init.environ_map.get("EESSI_GUARD_BASELINE") orelse break :blk null;
            break :blk if (path.len == 0) null else path;
        },
    };
    try reloadThroughPythonLmod(&d);
    try executableArchdetectIgnoresBash(&d);
    try plainArchdetectUsesBash(&d);
    try lmodExecErrno(&d);
    try helperWithoutScratch(&d);
    try helperUnderFileSizeLimit(&d);
    try applyScriptBookkeeping(&d);
    try applyScriptClose(&d);
    try workspaceSelection(&d);
    try mismatchRefusals(&d);
    try archdetectDoubleHooks(&d);
    try cpuFamilyFallback(&d);
    try excludedFamilyCpu(&d);
    try scopedCpuinfoUsesTmpdir(&d);
    try stubContracts(&d);
    try compareConfigTerm(&d);
    boundChildWait(&d);
    try compareUnsetValueAgainstRemoval(&d);
    try realLmod(&d);
    try explainTargets(&d);
    try explainStrict(&d);
    std.debug.print("{d} passed, {d} failed\n", .{ d.count, d.failures });
    return if (d.failures == 0) 0 else 1;
}

fn dirNames(a: Allocator, io: std.Io, path: []const u8) ![]const u8 {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var list: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |ent| try list.append(a, try a.dupe(u8, ent.name));
    std.mem.sort([]const u8, list.items, {}, struct {
        fn less(_: void, left: []const u8, right: []const u8) bool {
            return std.mem.order(u8, left, right) == .lt;
        }
    }.less);
    return std.mem.join(a, "\n", list.items);
}

fn explainTargets(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const before = try dirNames(d.a, d.io, s.tmp);
    const ran = try run(d, &.{ d.guard, "--explain" }, &e, null, null);
    const after = try dirNames(d.a, d.io, s.tmp);
    const text_ok = ran.code == 0 and ran.stderr.len == 0 and contains(ran.stdout, "recorded: " ++ zen4) and contains(ran.stdout, "detected: " ++ zen2) and contains(ran.stdout, "stack: reload\n");
    d.expect("explain names the recorded and detected targets", text_ok, ran.stdout);
    d.expect("explain writes no file in the private temporary directory", std.mem.eql(u8, before, after), after);

    try e.put("EESSI_SOFTWARE_SUBDIR", zen2);
    const kept = try run(d, &.{ d.guard, "--explain" }, &e, null, null);
    const kept_ok = kept.code == 0 and contains(kept.stdout, "recorded: " ++ zen2) and contains(kept.stdout, "detected: " ++ zen2) and contains(kept.stdout, "stack: keep\n");
    d.expect("explain keeps a stack that already matches this node", kept_ok, kept.stdout);

    const js = try run(d, &.{ d.guard, "--explain", "--json" }, &e, null, null);
    const one = std.mem.count(u8, js.stdout, "\n") == 1 and std.mem.endsWith(u8, js.stdout, "\n");
    const json_ok = js.code == 0 and js.stderr.len == 0 and one and contains(js.stdout, "\"schema_version\": 1") and contains(js.stdout, "\"kind\": \"explain\"") and contains(js.stdout, "\"stack\": \"keep\"") and contains(js.stdout, "\"recorded\": \"" ++ zen2 ++ "\"") and contains(js.stdout, "\"detected\": \"" ++ zen2 ++ "\"");
    d.expect("explain json is one document", json_ok, js.stdout);

    try e.put("EESSI_ARCH_GUARD", "0");
    try e.put("EESSI_ACCEL_SUBDIR", "nvidia/cc80");
    const off = try run(d, &.{ d.guard, "--explain" }, &e, null, null);
    const off_ok = off.code == 0 and off.stderr.len == 0 and contains(off.stdout, "recorded: " ++ zen2 ++ "\n") and contains(off.stdout, "recorded_accel: nvidia/cc80\n") and contains(off.stdout, "detected: none\n") and contains(off.stdout, "detected_accel: none\n") and contains(off.stdout, "stack: keep\n");
    d.expect("explain reports the recorded accelerator when the guard is off", off_ok, off.stdout);
    const off_js = try run(d, &.{ d.guard, "--explain", "--json" }, &e, null, null);
    const off_json_ok = off_js.code == 0 and off_js.stderr.len == 0 and contains(off_js.stdout, "\"recorded_accel\": \"nvidia/cc80\"") and contains(off_js.stdout, "\"detected_accel\": null");
    d.expect("explain json reports the recorded accelerator when the guard is off", off_json_ok, off_js.stdout);

    var plain = try d.env(s);
    const usual = try run(d, &.{ d.guard, "--json" }, &plain, null, null);
    d.expect("a run without explain still reloads", usual.code == 0 and contains(usual.stdout, "\"decision\": \"reloaded\"") and !contains(usual.stdout, "\"kind\": \"explain\""), usual.stdout);
}

fn explainStrict(d: *Driver) !void {
    const s = try d.site();
    var failed = try d.env(s);
    try failed.put("LMOD_CMD", "/no/such/lmod");
    const before = try dirNames(d.a, d.io, s.tmp);
    const loose = try run(d, &.{ d.guard, "--explain" }, &failed, null, null);
    const facts = contains(loose.stdout, "recorded: " ++ zen4) and contains(loose.stdout, "detected: " ++ zen2) and contains(loose.stdout, "stack: keep\n");
    d.expect("explain keeps a failed decision at status 0", loose.code == 0 and loose.stderr.len == 0 and facts and !contains(loose.stdout, "export "), loose.stdout);

    const strict = try run(d, &.{ d.guard, "--explain", "--strict" }, &failed, null, null);
    d.expect("explain --strict exits 78 when the decision is failed", strict.code == 78 and strict.stderr.len == 0 and std.mem.eql(u8, strict.stdout, loose.stdout), strict.stdout);

    const with_shell = try run(d, &.{ d.guard, "--explain", "--shell", "--strict" }, &failed, null, null);
    d.expect("explain --shell --strict still prints the explanation and exits 78", with_shell.code == 78 and with_shell.stderr.len == 0 and std.mem.eql(u8, with_shell.stdout, loose.stdout), with_shell.stdout);

    const with_dry = try run(d, &.{ d.guard, "--explain", "--dry-run", "--strict" }, &failed, null, null);
    d.expect("explain --dry-run --strict still prints the explanation and exits 78", with_dry.code == 78 and with_dry.stderr.len == 0 and std.mem.eql(u8, with_dry.stdout, loose.stdout) and !contains(with_dry.stdout, "mode: ") and !contains(with_dry.stdout, "decision: "), with_dry.stdout);

    const with_check = try run(d, &.{ d.guard, "--explain", "--check-submit", "--strict" }, &failed, null, null);
    d.expect("explain --check-submit --strict still prints the explanation and exits 78", with_check.code == 78 and with_check.stderr.len == 0 and std.mem.eql(u8, with_check.stdout, loose.stdout) and !contains(with_check.stdout, "check-submit") and !contains(with_check.stderr, "check-submit"), with_check.stdout);

    const js = try run(d, &.{ d.guard, "--explain", "--json", "--strict", "--shell", "--dry-run", "--check-submit" }, &failed, null, null);
    const one = std.mem.count(u8, js.stdout, "\n") == 1 and std.mem.endsWith(u8, js.stdout, "\n");
    const json_ok = js.code == 78 and js.stderr.len == 0 and one and contains(js.stdout, "\"schema_version\": 1") and contains(js.stdout, "\"kind\": \"explain\"") and contains(js.stdout, "\"stack\": \"keep\"") and !contains(js.stdout, "\"decision\"");
    d.expect("explain --json --strict exits 78 with one explanation document", json_ok, js.stdout);

    var ready = try d.env(s);
    const kept = try run(d, &.{ d.guard, "--explain", "--strict", "--shell" }, &ready, null, null);
    d.expect("explain --strict --shell exits 0 when the decision is not failed", kept.code == 0 and kept.stderr.len == 0 and contains(kept.stdout, "stack: reload\n") and !contains(kept.stdout, "export "), kept.stdout);
    const dry_keep = try run(d, &.{ d.guard, "--explain", "--dry-run" }, &ready, null, null);
    d.expect("explain --dry-run exits 0 and omits the dry-run report", dry_keep.code == 0 and contains(dry_keep.stdout, "stack: reload\n") and !contains(dry_keep.stdout, "mode: "), dry_keep.stdout);
    const check_keep = try run(d, &.{ d.guard, "--explain", "--check-submit", "--partition", "cpu" }, &ready, null, null);
    d.expect("explain --check-submit exits 0 and skips the submit check", check_keep.code == 0 and contains(check_keep.stdout, "recorded: ") and !contains(check_keep.stdout, "check-submit") and !contains(check_keep.stderr, "check-submit"), check_keep.stdout);

    const marker = try join(d.a, &.{ s.root, "chain-ran" });
    const script = try join(d.a, &.{ s.root, "chain.sh" });
    const body = try std.fmt.allocPrint(d.a, "#!/bin/sh\necho ran > {s}\nexit 9\n", .{marker});
    try write(d.io, script, body);
    chmod(d.a, script, 0o755);
    const chained = try run(d, &.{ d.guard, "--explain", "--chain", script }, &ready, null, null);
    d.expect("explain does not run --chain", chained.code == 0 and contains(chained.stdout, "stack: reload\n") and !contains(chained.stdout, "ran") and !exists(d.a, marker), chained.stdout);
    const all = try run(d, &.{ d.guard, "--explain", "--shell", "--dry-run", "--check-submit", "--chain", script, "--strict" }, &ready, null, null);
    d.expect("explain with --shell, --dry-run and --check-submit prints that explanation", all.code == 0 and std.mem.eql(u8, all.stdout, kept.stdout) and !exists(d.a, marker), all.stdout);

    const after = try dirNames(d.a, d.io, s.tmp);
    d.expect("explain --strict writes no file in the private temporary directory", std.mem.eql(u8, before, after), after);

    const dry = try run(d, &.{ d.guard, "--dry-run", "--strict" }, &failed, null, null);
    d.expect("dry-run --strict still exits 78 on a failed decision", dry.code == 78 and contains(dry.stdout, "decision: failed\n"), dry.stdout);
}

fn reloadThroughPythonLmod(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const record = try join(d.a, &.{ s.root, "lmod.record" });
    try e.put("EESSI_TEST_LMOD_RECORD", record);
    const ran = try run(d, &.{ d.guard, "--json" }, &e, null, null);
    const ok = ran.code == 0 and contains(ran.stdout, "\"decision\": \"reloaded\"") and contains(ran.stdout, zen2);
    d.expect("reload through Lmod", ok, ran.stdout);
    const seen = read(d.a, d.io, record) catch "";
    d.expect("Lmod is asked for python output", contains(seen, "MODE=python") and !contains(seen, "MODE=bash"), seen);
}

fn executableArchdetectIgnoresBash(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const bad = try join(d.a, &.{ s.root, "badbash" });
    try mkdir(d.io, bad);
    try write(d.io, try join(d.a, &.{ bad, "bash" }), "\x01\x02not a program\n");
    chmod(d.a, try join(d.a, &.{ bad, "bash" }), 0o755);
    try e.put("PATH", bad);
    const ran = try run(d, &.{ d.guard, "--dry-run", "--json" }, &e, null, null);
    const ok = ran.code == 0 and !contains(ran.stdout, "could not run archdetect") and contains(ran.stdout, zen2);
    d.expect("an executable archdetect runs without bash on PATH", ok, ran.stdout);
}

fn plainArchdetectUsesBash(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const script = try join(d.a, &.{ s.init, "eessi_archdetect.sh" });
    try write(d.io, script, "#!/bin/bash\nif [ \"$2\" = cpupath ]; then echo x86_64/amd/zen2:x86_64/generic; fi\n");
    chmod(d.a, script, 0o644);
    const ran = try run(d, &.{ d.guard, "--dry-run", "--json" }, &e, null, null);
    d.expect("a non-executable archdetect is handed to bash", ran.code == 0 and contains(ran.stdout, zen2) and !contains(ran.stdout, "could not run archdetect"), ran.stdout);

    const loaded = try run(d, &.{ d.guard, "--json" }, &e, null, null);
    d.expect("a non-executable archdetect reloads through Lmod", loaded.code == 0 and contains(loaded.stdout, "\"decision\": \"reloaded\"") and contains(loaded.stdout, zen2) and !contains(loaded.stdout, "could not run archdetect") and !contains(loaded.stdout, "Software directory check failed") and !contains(loaded.stderr, "Software directory check failed"), loaded.stdout);

    const bad = try join(d.a, &.{ s.root, "badbash" });
    try mkdir(d.io, bad);
    try write(d.io, try join(d.a, &.{ bad, "bash" }), "\x01\x02not a program\n");
    chmod(d.a, try join(d.a, &.{ bad, "bash" }), 0o755);
    try e.put("PATH", bad);
    const failed = try run(d, &.{ d.guard, "--dry-run", "--json" }, &e, null, null);
    d.expect("a bad bash for a non-executable archdetect is reported", contains(failed.stdout, "could not run archdetect: [Errno 8] Exec format error: 'bash'"), failed.stdout);

    const shebang = try join(d.a, &.{ s.root, "shebang" });
    try mkdir(d.io, shebang);
    try write(d.io, try join(d.a, &.{ shebang, "bash" }), "#!/nonexistent-eessi-arch-guard-interpreter\n");
    chmod(d.a, try join(d.a, &.{ shebang, "bash" }), 0o755);
    try e.put("PATH", try std.fmt.allocPrint(d.a, "{s}:/usr/bin:/bin", .{shebang}));
    const later = try run(d, &.{ d.guard, "--dry-run", "--json" }, &e, null, null);
    d.expect("PATH falls through a bad bash to a working bash", later.code == 0 and !contains(later.stdout, "could not run archdetect") and contains(later.stdout, zen2), later.stdout);
}

fn lmodExecErrno(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const garbage = try join(d.a, &.{ s.root, "garbage-lmod" });
    try write(d.io, garbage, "\x01\x02not a program\n");
    chmod(d.a, garbage, 0o755);
    try e.put("LMOD_CMD", garbage);
    const ran = try run(d, &.{ d.guard, "--json" }, &e, null, null);
    const want = try std.fmt.allocPrint(d.a, "[Errno 8] Exec format error: '{s}'", .{garbage});
    d.expect("a bad Lmod executable is reported", contains(ran.stdout, want), ran.stdout);

    const missing = try join(d.a, &.{ s.root, "shebang-lmod" });
    try write(d.io, missing, "#!/nonexistent-eessi-arch-guard-interpreter\n");
    chmod(d.a, missing, 0o755);
    try e.put("LMOD_CMD", missing);
    const gone = try run(d, &.{ d.guard, "--json" }, &e, null, null);
    const want_missing = try std.fmt.allocPrint(d.a, "[Errno 2] No such file or directory: '{s}'", .{missing});
    d.expect("a missing Lmod interpreter is reported", contains(gone.stdout, want_missing), gone.stdout);
}

fn helperWithoutScratch(d: *Driver) !void {
    if (linux.geteuid() == 0) {
        d.unavailable("restore workspace: root can write to a read-only directory");
        return;
    }
    const s = try d.site();
    var e = try d.env(s);
    const locked = try join(d.a, &.{ s.root, "locked" });
    try mkdir(d.io, locked);
    chmod(d.a, locked, 0o500);
    try e.put("TMPDIR", locked);
    const request = try restoreRequest(d.a, &e, s.lmod);
    const ran = try run(d, &.{ d.guard, "--restore" }, &e, request, null);
    chmod(d.a, locked, 0o700);
    d.expect("the restore helper needs no scratch directory", ran.code == 0 and contains(ran.stdout, "\"ok\": true") and contains(ran.stdout, zen2), ran.stderr);

    var guarded = try d.env(s);
    try guarded.put("TMPDIR", locked);
    chmod(d.a, locked, 0o500);
    const parent = try run(d, &.{ d.guard, "--json" }, &guarded, null, null);
    chmod(d.a, locked, 0o700);
    d.expect("the guard still reports a restore workspace it cannot make", contains(parent.stdout, "restore workspace unavailable"), parent.stdout);
}

fn helperUnderFileSizeLimit(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const request = try restoreRequest(d.a, &e, s.lmod);
    const ran = try run(d, &.{ d.guard, "--restore" }, &e, request, 0);
    d.expect("the restore helper writes no apply script", ran.code == 0 and contains(ran.stdout, "\"ok\": true"), ran.stderr);

    var limited = try d.env(s);
    const whole = try run(d, &.{ d.guard, "--json" }, &limited, null, 100);
    d.expect("a file-size limit does not cut an apply script", whole.code == 0 and contains(whole.stdout, "\"decision\": \"reloaded\""), whole.stdout);
}

fn workspaceSelection(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const work = try join(d.a, &.{ s.root, "work" });
    try mkdir(d.io, work);
    chmod(d.a, work, 0o700);
    const record = try join(d.a, &.{ s.root, "workspace.record" });
    try e.put("EESSI_TEST_LMOD_RECORD", record);
    try e.put("EESSI_ARCH_GUARD_WORKDIR", work);
    try e.put("TMPDIR", try join(d.a, &.{ s.root, "absent" }));
    const ran = try run(d, &.{ d.guard, "--json" }, &e, null, null);
    const seen = read(d.a, d.io, record) catch "";
    const prefix = try std.fmt.allocPrint(d.a, "EESSI_ARCH_GUARD_WORKDIR={s}/eessi-arch-guard-", .{work});
    d.expect("an explicit workspace holds the helper", ran.code == 0 and contains(ran.stdout, "\"decision\": \"reloaded\"") and contains(seen, prefix), seen);

    var refused = try d.env(s);
    try refused.put("EESSI_ARCH_GUARD_WORKDIR", try join(d.a, &.{ s.root, "missing-work" }));
    const no = try run(d, &.{ d.guard, "--json" }, &refused, null, null);
    d.expect("an untrusted explicit workspace is refused", contains(no.stdout, "restore workspace unavailable"), no.stdout);
}

fn mismatchRefusals(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    try e.put("EESSI_TEST_LMOD_SET", "EESSI_SOFTWARE_SUBDIR=x86_64/amd/zen4");
    const ran = try run(d, &.{ d.guard, "--json" }, &e, null, null);
    d.expect("a reload that selects another CPU is refused", contains(ran.stdout, "reload did not select this node's CPU target"), ran.stdout);

    var app = try d.env(s);
    try app.put("EESSI_TEST_LMOD_SET", "LOADEDMODULES=EESSI/2025.06");
    const dropped = try run(d, &.{ d.guard, "--json" }, &app, null, null);
    d.expect("a reload that drops an application module is refused", contains(dropped.stdout, "reload did not load R/4.4.2"), dropped.stdout);
}

fn archdetectDoubleHooks(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const record = try join(d.a, &.{ s.root, "cpuinfo.seen" });
    try e.put("EESSI_TEST_RECORD_CPUINFO", record);
    const ran = try run(d, &.{ d.guard, "--dry-run", "--json" }, &e, null, null);
    const seen = read(d.a, d.io, record) catch "";
    d.expect("the archdetect double records the cpuinfo it reads", ran.code == 0 and seen.len > 0, seen);

    for ([_][]const u8{ "", "../../oops", zen4 ++ ":x86_64/generic" }) |value| {
        var over = try d.env(s);
        try over.put("EESSI_TEST_HONOR_OVERRIDE", "1");
        try over.put("EESSI_SOFTWARE_SUBDIR_OVERRIDE", value);
        const pinned = try run(d, &.{d.guard}, &over, null, null);
        const ok = pinned.code == 0 and prologIs(pinned.stdout, "EESSI_SOFTWARE_SUBDIR", zen2) and contains(pinned.stdout, "export EESSI_ARCH_GUARD_RELOADED=");
        d.expect("an unsafe software override does not replace the detected CPU", ok, pinned.stdout);
        const dry = try run(d, &.{ d.guard, "--dry-run", "--json" }, &over, null, null);
        const dry_ok = dry.code == 0 and contains(dry.stdout, "\"decision\": \"reloaded\"") and contains(dry.stdout, "\"now\": \"" ++ zen2 ++ "\"");
        d.expect("an unsafe software override leaves the dry-run on the detected CPU", dry_ok, dry.stdout);
    }
}

const FamilyRow = struct {
    cpuinfo: []const u8,
    rewrite: bool = false,
    trees: []const []const u8,
    modules: []const []const u8,
    loaded: []const u8,
    expect: ?[]const u8,
    offered_prefix: ?[]const u8 = null,
    offered_contains: ?[]const u8 = null,
    override: ?[]const u8 = null,
    archdetect: ?[]const u8 = null,
    reloaded: []const []const u8 = &.{},
    printed: bool = false,
    source_excludes: ?[]const u8 = null,
};

const spr = "x86_64/intel/sapphirerapids";
const icelake = "x86_64/intel/icelake";
const skylake = "x86_64/intel/skylake_avx512";
const gnr = "x86_64/intel/graniterapids";
const kvm_cpuinfo = @embedFile("fixtures/cpuinfo/sapphirerapids-kvm-no-waitpkg.cpuinfo");
const spr_cpuinfo = @embedFile("fixtures/cpuinfo/sapphirerapids-8488C.cpuinfo");

// The guard reads the inherited affinity mask even when cpuinfo is a fixture.
fn assignedProcessor() !usize {
    var mask: [4096 / 8]u8 = @splat(0);
    const rc = linux.syscall3(.sched_getaffinity, 0, mask.len, @intFromPtr(&mask));
    const size: isize = @bitCast(rc);
    if (size <= 0 or size > mask.len) return error.UnavailableAffinity;
    for (mask[0..@intCast(size)], 0..) |byte, index| {
        if (byte != 0) return index * 8 + @ctz(byte);
    }
    return error.EmptyAffinity;
}

fn processorInfo(a: Allocator, fixture: []const u8, id: usize) ![]const u8 {
    const first = "processor       : 0\n";
    if (!std.mem.startsWith(u8, fixture, first)) return error.UnexpectedCpuinfo;
    return std.fmt.allocPrint(a, "processor       : {d}\n{s}", .{ id, fixture[first.len..] });
}

fn excludedFamilyCpu(d: *Driver) !void {
    const cpu = try assignedProcessor();
    const s = try d.site();
    try addCpu(d.a, d.io, s, spr);
    try addModule(d.a, d.io, s, spr, "R/4.4.2");
    var e = try envFor(d, s, spr);
    try e.put("SLURM_CPU_BIND_LIST", try std.fmt.allocPrint(d.a, "cpu[{d}]", .{cpu}));
    // A lone processor zero can represent a renumbered one-CPU container.
    const other = if (cpu == 1) @as(usize, 2) else 1;
    try write(d.io, s.cpuinfo, try processorInfo(d.a, spr_cpuinfo, other));
    const ran = try run(d, &.{ d.guard, "--strict", "--json" }, &e, null, null);
    const excluded = ran.code == 78 and contains(ran.stdout, "\"cause\": \"no-software-dir\"") and
        contains(ran.stdout, "\"decision\": \"failed\"") and contains(ran.stdout, "\"now\": null");
    d.expect("an excluded processor cannot select a software tree", excluded, ran.stdout);
}

fn cpuFamilyFallback(d: *Driver) !void {
    const cpu = try assignedProcessor();
    const rows = [_]FamilyRow{
        .{
            .cpuinfo = kvm_cpuinfo,
            .trees = &.{ spr, icelake },
            .modules = &.{ spr, icelake },
            .loaded = spr,
            .expect = icelake,
            .offered_prefix = spr ++ ":",
            .offered_contains = icelake,
            .override = icelake,
            .archdetect = icelake,
            .reloaded = &.{ spr, icelake },
            .printed = true,
            .source_excludes = icelake,
        },
        .{
            .cpuinfo = kvm_cpuinfo,
            .trees = &.{ spr, skylake },
            .modules = &.{skylake},
            .loaded = spr,
            .expect = skylake,
            .override = skylake,
            .source_excludes = skylake,
        },
        .{
            .cpuinfo = spr_cpuinfo,
            .trees = &.{spr},
            .modules = &.{spr},
            .loaded = spr,
            .expect = null,
            .offered_prefix = spr ++ ":",
            .offered_contains = icelake ++ ":",
        },
        .{
            .cpuinfo = kvm_cpuinfo,
            .rewrite = true,
            .trees = &.{ gnr, spr, icelake },
            .modules = &.{icelake},
            .loaded = gnr,
            .expect = icelake,
            .offered_prefix = gnr ++ ":" ++ spr ++ ":",
            .override = icelake,
        },
    };
    const program = try read(d.a, d.io, d.guard);
    for (rows) |row| {
        const s = try d.site();
        for (row.trees) |tree| try addCpu(d.a, d.io, s, tree);
        for (row.modules) |tree| try addModule(d.a, d.io, s, tree, "R/4.4.2");
        var info = try processorInfo(d.a, row.cpuinfo, cpu);
        if (row.rewrite) {
            info = try std.mem.replaceOwned(u8, d.a, info, "model           : 143", "model           : 173");
        }
        try write(d.io, s.cpuinfo, info);
        var e = try envFor(d, s, row.loaded);
        const script = try join(d.a, &.{ s.init, "eessi_archdetect.sh" });
        const stub = try run(d, &.{ script, "-a", "cpupath" }, &e, null, null);
        const offered = std.mem.trim(u8, stub.stdout, " \n\r\t");
        var ok = stub.code == 0;
        if (row.offered_prefix) |prefix| ok = ok and std.mem.startsWith(u8, offered, prefix);
        if (row.offered_contains) |part| ok = ok and contains(offered, part);
        d.expect("the archdetect double offers the family chain", ok, offered);

        const ran = try run(d, &.{d.guard}, &e, null, null);
        var good = ran.code == 0 and prologShape(ran.stdout);
        if (row.expect) |want| {
            good = good and prologIs(ran.stdout, "EESSI_SOFTWARE_SUBDIR", want);
            if (row.override) |want_override| good = good and prologIs(ran.stdout, "EESSI_SOFTWARE_SUBDIR_OVERRIDE", want_override);
            if (row.archdetect) |want_arch| good = good and prologIs(ran.stdout, "EESSI_ARCHDETECT_OPTIONS", want_arch);
            const reloaded = prologValue(ran.stdout, "EESSI_ARCH_GUARD_RELOADED") orelse "";
            for (row.reloaded) |part| good = good and contains(reloaded, part);
            if (row.printed) good = good and contains(ran.stdout, "print ");
            if (row.source_excludes) |absent| good = good and !contains(program, absent);
        } else {
            good = good and ran.stdout.len == 0;
        }
        d.expect("the CPU family fallback follows the installed tree", good, ran.stdout);
    }
}

fn scopedCpuinfoUsesTmpdir(d: *Driver) !void {
    const s = try d.site();
    try addCpu(d.a, d.io, s, spr);
    try addModule(d.a, d.io, s, spr, "R/4.4.2");
    try write(d.io, s.cpuinfo,
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma
        \\
        \\processor : 1
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma avx512f waitpkg
        \\
    );
    var e = try envFor(d, s, spr);
    const record = try join(d.a, &.{ s.tmp, "seen.txt" });
    try e.put("EESSI_TEST_RECORD_CPUINFO", record);
    try e.put("TMPDIR", s.tmp);
    try e.put("SLURM_CPU_BIND_LIST", "cpu[1]");
    const ran = try run(d, &.{d.guard}, &e, null, null);
    const seen = std.mem.trim(u8, read(d.a, d.io, record) catch "", " \n");
    const parent = std.fs.path.dirname(seen) orelse "";
    const base = std.fs.path.basename(seen);
    const ok = ran.code == 0 and std.mem.eql(u8, parent, s.tmp) and std.mem.startsWith(u8, base, "eessi-arch-guard-cpu-") and !exists(d.a, seen);
    d.expect("the scoped cpuinfo copy is under TMPDIR", ok, seen);
}

fn envFor(d: *Driver, s: Site, cpu: []const u8) !std.process.Environ.Map {
    var m = try d.env(s);
    const modules = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/modules/all", .{ s.prefix, cpu });
    const soft = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/software/R/4.4.2", .{ s.prefix, cpu });
    const cpu_bin = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/bin", .{ s.prefix, cpu });
    const path = try std.fmt.allocPrint(d.a, "{s}:{s}/bin:{s}:/usr/bin:/bin", .{ s.bindir, soft, cpu_bin });
    try m.put("PATH", path);
    try m.put("EESSI_SOFTWARE_SUBDIR", cpu);
    try m.put("MODULEPATH", modules);
    try m.put("EBROOTR", soft);
    const table = try std.fmt.allocPrint(d.a, "table-for-{s}", .{cpu});
    for (table) |*ch| if (ch.* == '/') {
        ch.* = '-';
    };
    try m.put("_ModuleTable001_", table);
    return m;
}

fn prologShape(text: []const u8) bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (!std.mem.startsWith(u8, line, "export ") and !std.mem.startsWith(u8, line, "unset ") and !std.mem.startsWith(u8, line, "print ")) return false;
    }
    return true;
}

fn prologValue(text: []const u8, name: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "export ")) continue;
        const body = line["export ".len..];
        const eq = std.mem.indexOfScalar(u8, body, '=') orelse continue;
        if (!std.mem.eql(u8, body[0..eq], name)) continue;
        found = body[eq + 1 ..];
    }
    return found;
}

fn prologIs(text: []const u8, name: []const u8, value: []const u8) bool {
    const got = prologValue(text, name) orelse return false;
    return std.mem.eql(u8, got, value);
}

fn stubContracts(d: *Driver) !void {
    const s = try d.site();
    var e = try d.env(s);
    const script = try join(d.a, &.{ s.init, "eessi_archdetect.sh" });
    const cpu = try run(d, &.{ script, "-a", "cpupath" }, &e, null, null);
    d.expect("the archdetect double prints cpupath", cpu.code == 0 and contains(cpu.stdout, zen2), cpu.stdout);

    const smi = try join(d.a, &.{ s.bindir, "nvidia-smi" });
    const none = try run(d, &.{smi}, &e, null, null);
    d.expect("the nvidia-smi double reports no GPU", none.code == 6 and contains(none.stderr, "No devices were found"), none.stderr);

    try e.put("EESSI_TEST_GPU", "1");
    try e.put("EESSI_TEST_GPU_CC", "8.0");
    const gpu = try run(d, &.{smi}, &e, null, null);
    d.expect("the nvidia-smi double prints its CSV line", gpu.code == 0 and contains(gpu.stdout, "Test GPU, 1, 1.0, 8.0"), gpu.stdout);

    const accel = try run(d, &.{ script, "accelpath" }, &e, null, null);
    d.expect("the archdetect double reads nvidia-smi", accel.code == 0 and contains(accel.stdout, "accel/nvidia/cc80"), accel.stdout);

    const lmod = try run(d, &.{ s.lmod, "python", "--force", "purge" }, &e, null, null);
    d.expect("the Lmod double writes python output", lmod.code == 0 and contains(lmod.stdout, "import os\n") and contains(lmod.stdout, "os.environ[\"LOADEDMODULES\"] = \"\""), lmod.stdout);

    try addModule(d.a, d.io, s, zen2, "EESSI-extend/2025.06");
    try e.put("LOADEDMODULES", "EESSI/2025.06");
    try e.put("EESSI_SOFTWARE_SUBDIR", zen2);
    try e.put("MODULEPATH", try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/modules/all", .{ s.prefix, zen2 }));
    const extend = try run(d, &.{ s.lmod, "python", "load", "EESSI-extend/2025.06" }, &e, null, null);
    d.expect("a load of EESSI-extend publishes EBROOTEESSIEXTEND", extend.code == 0 and contains(extend.stdout, "os.environ[\"EBROOTEESSIEXTEND\"]") and !contains(extend.stdout, "EBROOTEESSI_EXTEND"), extend.stdout);
    try e.put("LOADEDMODULES", "");

    try e.put("EESSI_TEST_BASE_PATH", "/opt/caf\xe9/bin");
    const bytes = try run(d, &.{ s.lmod, "python", "--force", "purge" }, &e, null, null);
    d.expect("the Lmod double keeps an environment byte", bytes.code == 0 and (contains(bytes.stdout, "caf\xe9") or contains(bytes.stdout, "caf\\233")), bytes.stdout);
}

// The configuration in use is read only when root owns it and group and others cannot write it.
fn installRootConfig(d: *Driver, path: []const u8) bool {
    const z = d.a.dupeSentinel(u8, path, 0) catch return false;
    if (linux.errno(linux.chmod(z.ptr, 0o644)) != .SUCCESS) return false;
    if (linux.errno(linux.chown(z.ptr, 0, 0)) != .SUCCESS) {
        const owned = std.process.run(d.a, d.io, .{
            .argv = &.{ "sudo", "-n", "chown", "0:0", path },
            .stdout_limit = .limited(4096),
            .stderr_limit = .limited(4096),
        }) catch return false;
        if (owned.term != .exited or owned.term.exited != 0) return false;
    }
    return rootConfigTrusted(d.a, path);
}

fn rootConfigTrusted(a: Allocator, path: []const u8) bool {
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    var x: linux.Statx = undefined;
    const mask: linux.STATX = .{ .TYPE = true, .MODE = true, .UID = true };
    const flags = linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT | linux.AT.STATX_DONT_SYNC;
    if (linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, flags, mask, &x)) != .SUCCESS) return false;
    if (!x.mask.TYPE or !x.mask.MODE or !x.mask.UID) return false;
    const fmt_bits = @as(u32, x.mode) & 0o170000;
    if (fmt_bits != 0o100000) return false;
    return x.uid == 0 and x.mode & 0o022 == 0;
}

fn compareUnsetValueAgainstRemoval(d: *Driver) !void {
    if (exists(d.a, "/etc/eessi-arch-guard.conf")) {
        d.unavailable("a value of unset against a removal: /etc/eessi-arch-guard.conf is already the configuration in use");
        return;
    }
    const s = try d.site();
    var e = try d.env(s);
    try e.put("EESSI_SOFTWARE_SUBDIR", zen2);
    try e.put("EESSI_ACCELERATOR_TARGET_OVERRIDE", "none");
    try e.put("ARCH_GUARD_MARK", "present");
    const set_dir = try join(d.a, &.{ s.bindir, "set-unset" });
    const remove_dir = try join(d.a, &.{ s.bindir, "remove" });
    try mkdir(d.io, set_dir);
    try mkdir(d.io, remove_dir);
    const set_guard = try join(d.a, &.{ set_dir, "eessi-arch-guard" });
    const remove_guard = try join(d.a, &.{ remove_dir, "eessi-arch-guard" });
    try copyExe(d.a, d.io, d.guard, set_guard);
    try copyExe(d.a, d.io, d.guard, remove_guard);
    const set_conf = try join(d.a, &.{ set_dir, "eessi-arch-guard.conf" });
    const remove_conf = try join(d.a, &.{ remove_dir, "eessi-arch-guard.conf" });
    const set_unset = "timeout = 60\n\n[[env]]\nset.ARCH_GUARD_MARK = unset\n";
    const remove = "timeout = 60\n\n[[env]]\nunset.ARCH_GUARD_MARK = true\n";
    try write(d.io, set_conf, set_unset);
    try write(d.io, remove_conf, remove);
    if (!installRootConfig(d, set_conf) or !installRootConfig(d, remove_conf)) {
        d.unavailable("a value of unset against a removal: the driver cannot install a root-owned configuration");
        return;
    }
    const forward = try run(d, &.{ set_guard, "--compare-config", remove_conf }, &e, null, null);
    const forward_detail = std.fmt.allocPrint(d.a, "code {d}\nstdout:\n{s}\nstderr:\n{s}", .{ forward.code, forward.stdout, forward.stderr }) catch forward.stdout;
    d.expect(
        "a stored value of unset differs from a removal",
        forward.code == 1 and std.mem.eql(u8, forward.stdout, "env.ARCH_GUARD_MARK: unset -> unset\n") and forward.stderr.len == 0,
        forward_detail,
    );
    const backward = try run(d, &.{ remove_guard, "--compare-config", set_conf }, &e, null, null);
    const backward_detail = std.fmt.allocPrint(d.a, "code {d}\nstdout:\n{s}\nstderr:\n{s}", .{ backward.code, backward.stdout, backward.stderr }) catch backward.stdout;
    d.expect(
        "a removal differs from a stored value of unset",
        backward.code == 1 and std.mem.eql(u8, backward.stdout, "env.ARCH_GUARD_MARK: unset -> unset\n") and backward.stderr.len == 0,
        backward_detail,
    );
}

fn compareConfigTerm(d: *Driver) !void {
    try compareTermEval(d, 1, false);
    try compareTermEval(d, 1, true);
    try compareTermEval(d, 2, false);
    try compareTermEval(d, 2, true);
    try compareTermOutside(d, false);
    try compareTermOutside(d, true);
    try compareTermPlain(d, false);
    try compareTermPlain(d, true);
    try compareTermPlainOutside(d);
}

/// SIGTERM while evaluation `which` of `--compare-config` is inside archdetect.
/// The double appends one `cpupath` line and then sleeps, and a held cpupath
/// that prints nothing is the only archdetect call of that evaluation.
fn compareTermEval(d: *Driver, which: usize, as_json: bool) !void {
    const s = try d.site();
    var e = try d.env(s);
    const conf = try join(d.a, &.{ s.root, "same.conf" });
    try write(d.io, conf, "timeout = 60\n");
    try e.put("EESSI_TEST_SETSID_HOLD", "5");
    const log = try std.fmt.allocPrint(d.a, "{s}/arch-{d}-{s}.log", .{ s.root, which, if (as_json) "json" else "text" });
    try e.put("EESSI_TEST_ARCH_LOG", log);
    const argv: []const []const u8 = if (as_json)
        &.{ d.guard, "--compare-config", conf, "--json" }
    else
        &.{ d.guard, "--compare-config", conf };
    const ran = try runWith(d, argv, &e, null, null, log, which);
    const body = read(d.a, d.io, log) catch "";
    const want_log = if (which == 1) "cpupath\n" else "cpupath\ncpupath\n";
    const name = if (which == 1 and as_json)
        "a SIGTERM during the first --compare-config --json evaluation writes nothing and exits 2"
    else if (which == 1)
        "a SIGTERM during the first --compare-config evaluation writes nothing and exits 2"
    else if (as_json)
        "a SIGTERM during the second --compare-config --json evaluation writes nothing and exits 2"
    else
        "a SIGTERM during the second --compare-config evaluation writes nothing and exits 2";
    const detail = try std.fmt.allocPrint(d.a, "code={d} sig={d} out={s} err={s} log={s}", .{ ran.code, ran.term_sig, ran.stdout, ran.stderr, body });
    d.expect(name, ran.code == 2 and ran.term_sig == 0 and ran.stdout.len == 0 and ran.stderr.len == 0 and std.mem.eql(u8, body, want_log), detail);
}

/// SIGTERM while `--compare-config` is stating FILE, before either evaluation.
fn compareTermOutside(d: *Driver, as_json: bool) !void {
    const s = try d.site();
    var e = try d.env(s);
    const conf = try join(d.a, &.{ s.root, "same.conf" });
    try write(d.io, conf, "timeout = 60\n");
    const log = try std.fmt.allocPrint(d.a, "{s}/arch-out-{s}.log", .{ s.root, if (as_json) "json" else "text" });
    try e.put("EESSI_TEST_ARCH_LOG", log);
    try e.put("EESSI_TEST_SETSID_HOLD", "5");
    const argv: []const []const u8 = if (as_json)
        &.{ d.guard, "--compare-config", conf, "--json" }
    else
        &.{ d.guard, "--compare-config", conf };
    const ran = runTermOnStat(d, argv, &e, conf) catch |err| {
        d.fail(if (as_json)
            "a SIGTERM outside both --compare-config --json evaluations writes nothing and exits 2"
        else
            "a SIGTERM outside both --compare-config evaluations writes nothing and exits 2", @errorName(err));
        return;
    };
    const name = if (as_json)
        "a SIGTERM outside both --compare-config --json evaluations writes nothing and exits 2"
    else
        "a SIGTERM outside both --compare-config evaluations writes nothing and exits 2";
    const detail = try std.fmt.allocPrint(d.a, "code={d} sig={d} out={s} err={s} note={s} log={s}", .{ ran.code, ran.term_sig, ran.stdout, ran.stderr, ran.note, if (exists(d.a, log)) "yes" else "no" });
    d.expect(name, ran.code == 2 and ran.term_sig == 0 and ran.stdout.len == 0 and ran.stderr.len == 0 and !exists(d.a, log), detail);
}

/// SIGTERM during a decision that is not `--compare-config`.
fn compareTermPlain(d: *Driver, as_json: bool) !void {
    const ran = try plainTerm(d, d.guard, as_json);
    const name = if (as_json)
        "a SIGTERM during a --json decision without --compare-config keeps the terminated report and exits 0"
    else
        "a SIGTERM during a decision without --compare-config keeps the terminated skip line and exits 0";
    const ok = if (as_json)
        ran.code == 0 and ran.term_sig == 0 and ran.stderr.len == 0 and contains(ran.stdout, "\"cause\": \"terminated\"") and contains(ran.stdout, "\"decision\": \"failed\"") and contains(ran.stdout, "decision was terminated")
    else
        std.mem.eql(u8, ran.stdout, "export EESSI_ARCH_GUARD_FAILED=" ++ zen4 ++ "->terminated\nprint eessi-arch-guard: decision was terminated; environment left as it was\n") and ran.code == 0 and ran.term_sig == 0 and ran.stderr.len == 0;
    const detail = try std.fmt.allocPrint(d.a, "code={d} sig={d} out={s} err={s}", .{ ran.code, ran.term_sig, ran.stdout, ran.stderr });
    d.expect(name, ok, detail);
    if (d.baseline) |other| {
        const old = try plainTerm(d, other, as_json);
        const same = ran.code == old.code and ran.term_sig == old.term_sig and std.mem.eql(u8, ran.stdout, old.stdout) and std.mem.eql(u8, ran.stderr, old.stderr);
        const cmp = try std.fmt.allocPrint(d.a, "new code={d} sig={d} out={s} err={s}; old code={d} sig={d} out={s} err={s}", .{ ran.code, ran.term_sig, ran.stdout, ran.stderr, old.code, old.term_sig, old.stdout, old.stderr });
        d.expect(if (as_json)
            "a SIGTERM during a --json decision without --compare-config matches the earlier bytes"
        else
            "a SIGTERM during a decision without --compare-config matches the earlier bytes", same, cmp);
    }
}

fn plainTerm(d: *Driver, guard: []const u8, as_json: bool) !Ran {
    const s = try d.site();
    var e = try d.env(s);
    try e.put("EESSI_TEST_SETSID_HOLD", "5");
    const log = try std.fmt.allocPrint(d.a, "{s}/plain-{s}.log", .{ s.root, if (as_json) "json" else "text" });
    try e.put("EESSI_TEST_ARCH_LOG", log);
    const argv: []const []const u8 = if (as_json)
        &.{ guard, "--json" }
    else
        &.{guard};
    return runWith(d, argv, &e, null, null, log, 1);
}

/// SIGTERM before the decision's handler is installed.
fn compareTermPlainOutside(d: *Driver) !void {
    const ran = plainOutside(d, d.guard) catch |err| {
        d.fail("a SIGTERM outside a decision without --compare-config still dies by SIGTERM and writes nothing", @errorName(err));
        return;
    };
    const detail = try std.fmt.allocPrint(d.a, "code={d} sig={d} out={s} err={s} note={s}", .{ ran.code, ran.term_sig, ran.stdout, ran.stderr, ran.note });
    d.expect("a SIGTERM outside a decision without --compare-config still dies by SIGTERM and writes nothing", ran.term_sig == @as(u8, @intCast(@backingInt(linux.SIG.TERM))) and ran.stdout.len == 0 and ran.stderr.len == 0, detail);
    if (d.baseline) |other| {
        const old = plainOutside(d, other) catch |err| {
            d.fail("a SIGTERM outside a decision without --compare-config matches the earlier bytes", @errorName(err));
            return;
        };
        const same = ran.code == old.code and ran.term_sig == old.term_sig and ran.stdout.len == old.stdout.len and ran.stderr.len == old.stderr.len and std.mem.eql(u8, ran.stdout, old.stdout) and std.mem.eql(u8, ran.stderr, old.stderr);
        const cmp = try std.fmt.allocPrint(d.a, "new code={d} sig={d} out={s} err={s}; old code={d} sig={d} out={s} err={s}", .{ ran.code, ran.term_sig, ran.stdout, ran.stderr, old.code, old.term_sig, old.stdout, old.stderr });
        d.expect("a SIGTERM outside a decision without --compare-config matches the earlier bytes", same, cmp);
    }
}

fn plainOutside(d: *Driver, guard: []const u8) !Ran {
    const s = try d.site();
    var e = try d.env(s);
    return runTermOnStat(d, &.{guard}, &e, null);
}

fn realLmod(d: *Driver) !void {
    const lmod = "/usr/share/lmod/lmod/libexec/lmod";
    if (!exists(d.a, lmod)) {
        d.unavailable("real Lmod: libexec/lmod is not installed");
        return;
    }
    const s = try d.site();
    var e = try d.env(s);
    const core = try join(d.a, &.{ s.root, "core" });
    const moddir = try join(d.a, &.{ core, "EESSI" });
    try mkdir(d.io, moddir);
    const lua =
        \\local init = os.getenv("EESSI_INIT_PREFIX")
        \\local prefix = os.getenv("EESSI_PREFIX")
        \\local line = capture(init .. "/eessi_archdetect.sh -a cpupath")
        \\local chosen = nil
        \\for cand in string.gmatch(line, "[^:%s]+") do
        \\  local dir = prefix .. "/software/linux/" .. cand .. "/software"
        \\  if isDir(dir) then chosen = cand break end
        \\end
        \\if not chosen then LmodError("no software directory") end
        \\setenv("EESSI_SOFTWARE_SUBDIR", chosen)
        \\setenv("EESSI_VERSION", "2025.06")
        \\setenv("EESSI_ACCEL_SUBDIR", "")
        \\prepend_path("MODULEPATH", prefix .. "/software/linux/" .. chosen .. "/modules/all")
        \\
    ;
    try write(d.io, try join(d.a, &.{ moddir, "2025.06.lua" }), lua);
    try write(d.io, try join(d.a, &.{ core, "2026.lua" }), "setenv(\"ARCH_GUARD_YEAR_TARGET\", os.getenv(\"EESSI_SOFTWARE_SUBDIR\"))\n");
    try e.put("LMOD_CMD", lmod);
    try e.put("MODULEPATH", core);
    for ([_][]const u8{ zen2, zen4 }) |cpu| {
        const soft = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/software/R/4.4.2", .{ s.prefix, cpu });
        const module = try std.fmt.allocPrint(d.a, "{s}/software/linux/{s}/modules/all/R/4.4.2.lua", .{ s.prefix, cpu });
        try write(d.io, module, try std.fmt.allocPrint(d.a, "setenv(\"EBROOTR\", \"{s}\")\n", .{soft}));
    }
    const loaded_before = "EESSI/2025.06:2026:R/4.4.2";
    try e.put("LOADEDMODULES", loaded_before);
    // The double's placeholder is not an encoded module table. A real
    // purge must refuse it without exporting a partial replacement.
    const broken = try run(d, &.{ d.guard, "--strict" }, &e, null, null);
    d.expect("real Lmod rejects an invalid table before restore", broken.code == 78 and contains(broken.stdout, "EESSI_ARCH_GUARD_FAILED") and !contains(broken.stdout, "EESSI_ARCH_GUARD_RELOADED"), broken.stdout);

    // Ask the installed Lmod to encode the starting module table. Its
    // fragments and search path must describe the old CPU at load time.
    try write(d.io, s.cpuinfo, "eessi_arch_matches: x86_64/amd/zen4:x86_64/generic\n");
    const setup =
        \\set -e
        \\unset _ModuleTable001_ LOADEDMODULES EBROOTR EBVERSIONR
        \\script=$("$LMOD_CMD" sh load EESSI/2025.06 2026 R/4.4.2)
        \\eval "$script"
        \\exec /usr/bin/env -0
    ;
    const initial = try run(d, &.{ "/bin/bash", "--noprofile", "--norc", "-c", setup }, &e, null, null);
    if (initial.code != 0) {
        d.expect("real Lmod loads the starting modules", false, initial.stderr);
        return;
    }
    var entries = std.mem.splitScalar(u8, initial.stdout, 0);
    var table = false;
    var modules_ok = false;
    var cpu_ok = false;
    while (entries.next()) |entry| {
        const eq = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
        const key = entry[0..eq];
        const val = entry[eq + 1 ..];
        if (std.mem.eql(u8, key, "LOADEDMODULES")) modules_ok = std.mem.eql(u8, val, loaded_before);
        if (std.mem.eql(u8, key, "EESSI_SOFTWARE_SUBDIR")) cpu_ok = std.mem.eql(u8, val, zen4);
        if (std.mem.eql(u8, key, "_ModuleTable001_")) table = val.len != 0;
        if (std.mem.startsWith(u8, key, "_ModuleTable") or std.mem.eql(u8, key, "_LMFILES_") or std.mem.eql(u8, key, "MODULEPATH")) {
            try e.put(key, val);
        }
    }
    d.expect("real Lmod records the starting CPU and modules", table and modules_ok and cpu_ok, initial.stderr);
    try write(d.io, s.cpuinfo, "eessi_arch_matches: x86_64/amd/zen2:x86_64/generic\n");
    const ran = try run(d, &.{ d.guard, "--strict" }, &e, null, null);
    const root_r = prologValue(ran.stdout, "EBROOTR") orelse "";
    const loaded = prologValue(ran.stdout, "LOADEDMODULES") orelse "EESSI/2025.06:2026:R/4.4.2";
    var year = false;
    var mods = std.mem.splitScalar(u8, loaded, ':');
    while (mods.next()) |mod| {
        if (std.mem.eql(u8, mod, "2026")) year = true;
    }
    const ok = ran.code == 0 and prologIs(ran.stdout, "EESSI_SOFTWARE_SUBDIR", zen2) and prologIs(ran.stdout, "ARCH_GUARD_YEAR_TARGET", zen2) and contains(root_r, zen2) and year and !contains(ran.stdout, "EESSI_ARCH_GUARD_FAILED");
    d.expect("real Lmod restores the year and versioned module on the new CPU", ok, ran.stdout);
}

fn applyScriptBookkeeping(d: *Driver) !void {
    try expectShlvl(d, null, "0", "an unset shell level ends at 0");
    try expectShlvl(d, "5", "5", "a shell level of 5 stays 5");
    try expectShlvl(d, "999", "0", "a shell level of 999 ends at 0");
    try expectShlvl(d, "08", "8", "a shell level of 08 ends at 8");

    const s = try d.site();
    var set_level = try d.env(s);
    try set_level.put("EESSI_TEST_LMOD_SET", "SHLVL=7");
    const set_req = try restoreRequest(d.a, &set_level, s.lmod);
    const set_ran = try run(d, &.{ d.guard, "--restore" }, &set_level, set_req, null);
    d.expect("a fragment shell level of 7 ends at 6", set_ran.code == 0 and contains(set_ran.stdout, "\"SHLVL\": \"6\""), set_ran.stdout);
    try expectFragmentLevel(d, "1001", "1", "a fragment shell level of 1001 ends at 1");
    try expectFragmentLevel(d, "2147483648", "1", "a fragment shell level of 2147483648 ends at 1");
    try expectFragmentLevel(d, "2147483649", "0", "a fragment shell level of 2147483649 ends at 0");

    var keep_pwd = try d.env(s);
    try keep_pwd.put("EESSI_TEST_LMOD_SET", "PWD=/keep-eessi-arch-guard");
    const keep_req = try restoreRequest(d.a, &keep_pwd, s.lmod);
    const kept = try run(d, &.{ d.guard, "--restore" }, &keep_pwd, keep_req, null);
    d.expect("a fragment PWD stays", kept.code == 0 and contains(kept.stdout, "\"PWD\": \"/keep-eessi-arch-guard\""), kept.stdout);

    var old_pwd = try d.env(s);
    try old_pwd.put("PWD", "/tmp/not-real");
    const old_req = try restoreRequest(d.a, &old_pwd, s.lmod);
    const replaced = try run(d, &.{ d.guard, "--restore" }, &old_pwd, old_req, null);
    var cwd_buf: [4096]u8 = undefined;
    const got = linux.getcwd(&cwd_buf, cwd_buf.len);
    if (linux.errno(got) != .SUCCESS) return error.Getcwd;
    const cwd = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&cwd_buf)), 0);
    const needle = try std.fmt.allocPrint(d.a, "\"PWD\": \"{s}\"", .{cwd});
    d.expect("an untouched PWD that does not name the working directory becomes the working directory", replaced.code == 0 and contains(replaced.stdout, needle) and !contains(replaced.stdout, "/tmp/not-real"), replaced.stdout);

    const link = try join(d.a, &.{ d.base, "cwd-link" });
    const ztarget = try d.a.dupeSentinel(u8, cwd, 0);
    const zlink = try d.a.dupeSentinel(u8, link, 0);
    if (linux.errno(linux.symlink(ztarget.ptr, zlink.ptr)) != .SUCCESS) return error.Symlink;
    try expectLogicalPwd(d, try std.fmt.allocPrint(d.a, "{s}/", .{cwd}), "an untouched PWD with a trailing slash stays");
    try expectLogicalPwd(d, try std.fmt.allocPrint(d.a, "{s}/./", .{cwd}), "an untouched PWD with /./ stays");
    try expectLogicalPwd(d, link, "an untouched symlink PWD stays");
}

fn expectFragmentLevel(d: *Driver, set: []const u8, want: []const u8, title: []const u8) !void {
    const s = try d.site();
    var e = try d.env(s);
    try e.put("EESSI_TEST_LMOD_SET", try std.fmt.allocPrint(d.a, "SHLVL={s}", .{set}));
    const request = try restoreRequest(d.a, &e, s.lmod);
    const ran = try run(d, &.{ d.guard, "--restore" }, &e, request, null);
    const needle = try std.fmt.allocPrint(d.a, "\"SHLVL\": \"{s}\"", .{want});
    d.expect(title, ran.code == 0 and contains(ran.stdout, needle), ran.stdout);
}

fn expectLogicalPwd(d: *Driver, path: []const u8, title: []const u8) !void {
    const s = try d.site();
    var e = try d.env(s);
    try e.put("PWD", path);
    const request = try restoreRequest(d.a, &e, s.lmod);
    const ran = try run(d, &.{ d.guard, "--restore" }, &e, request, null);
    const needle = try std.fmt.allocPrint(d.a, "\"PWD\": \"{s}\"", .{path});
    d.expect(title, ran.code == 0 and contains(ran.stdout, needle), ran.stdout);
}

fn expectShlvl(d: *Driver, incoming: ?[]const u8, want: []const u8, title: []const u8) !void {
    const s = try d.site();
    var e = try d.env(s);
    if (incoming) |value| try e.put("SHLVL", value);
    const request = try restoreRequest(d.a, &e, s.lmod);
    const ran = try run(d, &.{ d.guard, "--restore" }, &e, request, null);
    const needle = try std.fmt.allocPrint(d.a, "\"SHLVL\": \"{s}\"", .{want});
    d.expect(title, ran.code == 0 and contains(ran.stdout, needle), ran.stdout);
}

/// The helper writes no fragment.sh and no apply.sh, so a close of those
/// names is not a restore failure.
fn applyScriptClose(d: *Driver) !void {
    const tracer = compileTracer(d) orelse {
        d.unavailable("apply-script close: tests/fs_fail.c could not be built");
        return;
    };
    const names = [_][]const u8{ "fragment.sh", "apply.sh" };
    const errnos = [_]struct { n: []const u8, text: []const u8 }{
        .{ .n = "5", .text = "[Errno 5] Input/output error" },
        .{ .n = "4", .text = "[Errno 4] Interrupted system call" },
    };
    for (names) |name| {
        for (errnos) |err| {
            const s = try d.site();
            var e = try d.env(s);
            const request = try restoreRequest(d.a, &e, s.lmod);
            const ran = try run(d, &.{ tracer, err.n, "close", "1", name, "--", d.guard, "--restore" }, &e, request, null);
            const title = try std.fmt.allocPrint(d.a, "a close of {s} with errno {s} does not fail restore", .{ name, err.n });
            const reported = contains(ran.stdout, err.text) or contains(ran.stderr, err.text) or contains(ran.stderr, "restore failed");
            d.expect(title, ran.code == 0 and contains(ran.stdout, "\"ok\": true") and !reported, ran.stderr);
        }
    }
}

fn compileTracer(d: *Driver) ?[]const u8 {
    const out = join(d.a, &.{ d.base, "fs_fail" }) catch return null;
    const ran = std.process.run(d.a, d.io, .{
        .argv = &.{ "gcc", "-O2", "-Wall", "-Wextra", "-o", out, "tests/fs_fail.c" },
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 20),
    }) catch return null;
    if (ran.term != .exited or ran.term.exited != 0) return null;
    return out;
}

fn restoreRequest(a: Allocator, e: Env, lmod: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "{\"v\": 1, \"env\": {");
    var it = e.iterator();
    var first = true;
    while (it.next()) |entry| {
        if (!first) try out.appendSlice(a, ", ");
        first = false;
        try jsonString(a, &out, entry.key_ptr.*);
        try out.appendSlice(a, ": ");
        try jsonString(a, &out, entry.value_ptr.*);
    }
    try out.appendSlice(a, "}, \"eessi\": \"EESSI/2025.06\", \"modules\": [\"R/4.4.2\"], \"lmod\": ");
    try jsonString(a, &out, lmod);
    try out.appendSlice(a, ", \"pin\": \"\"}");
    return out.items;
}

fn jsonString(a: Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    try out.append(a, '"');
    for (text) |ch| {
        switch (ch) {
            '"' => try out.appendSlice(a, "\\\""),
            '\\' => try out.appendSlice(a, "\\\\"),
            '\n' => try out.appendSlice(a, "\\n"),
            else => try out.append(a, ch),
        }
    }
    try out.append(a, '"');
}

fn addCpu(a: Allocator, io: std.Io, s: Site, cpu: []const u8) !void {
    try mkdir(io, try std.fmt.allocPrint(a, "{s}/software/linux/{s}/software", .{ s.prefix, cpu }));
    try mkdir(io, try std.fmt.allocPrint(a, "{s}/software/linux/{s}/modules/all", .{ s.prefix, cpu }));
    try mkdir(io, try std.fmt.allocPrint(a, "{s}/software/linux/{s}/bin", .{ s.prefix, cpu }));
}

fn addModule(a: Allocator, io: std.Io, s: Site, cpu: []const u8, name: []const u8) !void {
    const path = try std.fmt.allocPrint(a, "{s}/software/linux/{s}/modules/all/{s}.lua", .{ s.prefix, cpu, name });
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return error.BadPath;
    try mkdir(io, path[0..slash]);
    try write(io, path, "-- module\n");
    const soft = try std.fmt.allocPrint(a, "{s}/software/linux/{s}/software/{s}/bin", .{ s.prefix, cpu, name });
    try mkdir(io, soft);
}

fn join(a: Allocator, parts: []const []const u8) ![]u8 {
    return std.fs.path.join(a, parts);
}

fn mkdir(io: std.Io, path: []const u8) !void {
    try std.Io.Dir.cwd().createDirPath(io, path);
}

fn write(io: std.Io, path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

fn read(a: Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(64 << 20));
}

fn chmod(a: Allocator, path: []const u8, mode: u32) void {
    const z = a.dupeSentinel(u8, path, 0) catch return;
    _ = linux.chmod(z.ptr, @intCast(mode));
}

fn exists(a: Allocator, path: []const u8) bool {
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    return linux.errno(linux.access(z.ptr, linux.F_OK)) == .SUCCESS;
}

fn copyExe(a: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const body = try read(a, io, src);
    const zdst = try a.dupeSentinel(u8, dst, 0);
    _ = linux.unlink(zdst.ptr);
    try write(io, dst, body);
    chmod(a, dst, 0o755);
}

fn contains(hay: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, hay, needle) != null;
}

fn run(d: *Driver, argv: []const []const u8, env: Env, stdin: ?[]const u8, fsize: ?u64) !Ran {
    return runWith(d, argv, env, stdin, fsize, null, 0);
}

/// `run`, and when `term_when` is set, send SIGTERM once that file holds
/// `term_lines` newlines, or after fifteen seconds.
fn runWith(d: *Driver, argv: []const []const u8, env: Env, stdin: ?[]const u8, fsize: ?u64, term_when: ?[]const u8, term_lines: usize) !Ran {
    const a = d.a;
    var argv_z = try a.allocSentinel(?[*:0]const u8, argv.len, null);
    for (argv, 0..) |arg, i| argv_z[i] = (try a.dupeSentinel(u8, arg, 0)).ptr;
    var env_z = try a.allocSentinel(?[*:0]const u8, env.count(), null);
    var it = env.iterator();
    var i: usize = 0;
    while (it.next()) |entry| : (i += 1) {
        const pair = try std.fmt.allocPrint(a, "{s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* });
        env_z[i] = (try a.dupeSentinel(u8, pair, 0)).ptr;
    }

    var in_pipe: [2]linux.fd_t = undefined;
    var out_pipe: [2]linux.fd_t = undefined;
    var err_pipe: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&in_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&out_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&err_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;

    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.Fork;
    if (pid == 0) {
        _ = linux.dup2(in_pipe[0], 0);
        _ = linux.dup2(out_pipe[1], 1);
        _ = linux.dup2(err_pipe[1], 2);
        if (fsize) |limit| {
            const ign: linux.Sigaction = .{
                .handler = .{ .handler = linux.SIG.IGN },
                .mask = linux.sigemptyset(),
                .flags = 0,
            };
            _ = linux.sigaction(.XFSZ, &ign, null);
            const lim: linux.rlimit = .{ .cur = limit, .max = limit };
            _ = linux.setrlimit(.FSIZE, &lim);
        }
        _ = linux.execve(argv_z[0].?, argv_z.ptr, env_z.ptr);
        linux.exit(127);
    }
    _ = linux.close(in_pipe[0]);
    _ = linux.close(out_pipe[1]);
    _ = linux.close(err_pipe[1]);
    if (stdin) |body| _ = linux.write(in_pipe[1], body.ptr, body.len);
    _ = linux.close(in_pipe[1]);
    if (term_when) |marker| {
        const need: usize = if (term_lines == 0) 1 else term_lines;
        var waited: u32 = 0;
        while (countNewlines(a, marker) < need and waited < 1500) : (waited += 1) {
            const ts: linux.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
            _ = linux.nanosleep(&ts, null);
        }
        _ = linux.kill(@intCast(pid), .TERM);
    }
    var stdout: std.ArrayList(u8) = .empty;
    var stderr: std.ArrayList(u8) = .empty;
    var fds = [_]linux.pollfd{
        .{ .fd = out_pipe[0], .events = linux.POLL.IN },
        .{ .fd = err_pipe[0], .events = linux.POLL.IN },
    };
    var open_fds: usize = 2;
    var buf: [4096]u8 = undefined;
    while (open_fds > 0) {
        const ready = linux.poll(&fds, 2, -1);
        if (linux.errno(ready) == .INTR) continue;
        if (linux.errno(ready) != .SUCCESS) break;
        for (&fds, 0..) |*item, idx| {
            if (item.fd < 0 or item.revents == 0) continue;
            const n = linux.read(item.fd, &buf, buf.len);
            switch (linux.errno(n)) {
                .SUCCESS => {
                    if (n == 0) {
                        _ = linux.close(item.fd);
                        item.fd = -1;
                        open_fds -= 1;
                    } else if (idx == 0) {
                        try stdout.appendSlice(a, buf[0..n]);
                    } else {
                        try stderr.appendSlice(a, buf[0..n]);
                    }
                },
                .INTR => {},
                else => {
                    _ = linux.close(item.fd);
                    item.fd = -1;
                    open_fds -= 1;
                },
            }
        }
    }
    return waitRan(pid, stdout, stderr, "");
}

fn ranFromStatus(status: i32, stdout: std.ArrayList(u8), stderr: std.ArrayList(u8), note: []const u8) Ran {
    const raw: u32 = @bitCast(status);
    const term_sig: u8 = if (linux.W.IFSIGNALED(raw)) @intCast(@backingInt(linux.W.TERMSIG(raw))) else 0;
    const code: u8 = if (linux.W.IFEXITED(raw)) linux.W.EXITSTATUS(raw) else 128;
    return .{ .code = code, .term_sig = term_sig, .stdout = stdout.items, .stderr = stderr.items, .note = note };
}

fn waitRan(pid: usize, stdout: std.ArrayList(u8), stderr: std.ArrayList(u8), note: []const u8) !Ran {
    var status: i32 = 0;
    while (true) {
        const wr = linux.waitpid(@intCast(pid), &status, 0);
        if (linux.errno(wr) == .INTR) continue;
        break;
    }
    return ranFromStatus(status, stdout, stderr, note);
}

/// Collect `pid` within five seconds.
/// A child that is still alive is killed and collected for one second.
fn waitRanBound(pid: usize, stdout: std.ArrayList(u8), stderr: std.ArrayList(u8), note: []const u8) Ran {
    const start = monoMs();
    while (monoMs() - start < 5_000) {
        var status: i32 = 0;
        const wr = linux.waitpid(@intCast(pid), &status, linux.W.NOHANG);
        const err = linux.errno(wr);
        if (err == .INTR) continue;
        if (err == .SUCCESS and wr == pid) return ranFromStatus(status, stdout, stderr, note);
        if (err != .SUCCESS) return .{ .code = 128, .stdout = stdout.items, .stderr = stderr.items, .note = "the child could not be collected" };
        var ts: linux.timespec = .{ .sec = 0, .nsec = 20 * 1000 * 1000 };
        _ = linux.nanosleep(&ts, null);
    }
    _ = linux.kill(@intCast(pid), .KILL);
    // Collect the child that outlived the deadline so the case does not leave a zombie.
    const killed = monoMs();
    while (monoMs() - killed < 1_000) {
        var status: i32 = 0;
        const wr = linux.waitpid(@intCast(pid), &status, linux.W.NOHANG);
        const err = linux.errno(wr);
        if (err == .INTR) continue;
        if (err != .SUCCESS or wr == pid) break;
        var ts: linux.timespec = .{ .sec = 0, .nsec = 20 * 1000 * 1000 };
        _ = linux.nanosleep(&ts, null);
    }
    return .{ .code = 128, .stdout = stdout.items, .stderr = stderr.items, .note = "the child did not exit after the seccomp listener closed" };
}

fn countNewlines(a: Allocator, path: []const u8) usize {
    const z = a.dupeSentinel(u8, path, 0) catch return 0;
    const fd = linux.open(z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd) != .SUCCESS) return 0;
    defer _ = linux.close(@intCast(fd));
    var n: usize = 0;
    var buf: [256]u8 = undefined;
    while (true) {
        const got = linux.read(@intCast(fd), &buf, buf.len);
        switch (linux.errno(got)) {
            .SUCCESS => {
                if (got == 0) break;
                n += std.mem.count(u8, buf[0..got], "\n");
            },
            .INTR => continue,
            else => break,
        }
    }
    return n;
}

const SockFilter = extern struct {
    code: u16,
    jt: u8,
    jf: u8,
    k: u32,
};

const SockFprog = extern struct {
    len: u16,
    filter: [*]const SockFilter,
};

fn monoMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

fn notifSizesMatch() bool {
    var sizes: linux.SECCOMP.notif_sizes = undefined;
    const rc = linux.seccomp(linux.SECCOMP.GET_NOTIF_SIZES, 0, &sizes);
    if (linux.errno(rc) != .SUCCESS) return false;
    return sizes.notif == @sizeOf(linux.SECCOMP.notif) and sizes.notif_resp == @sizeOf(linux.SECCOMP.notif_resp) and sizes.data == @sizeOf(linux.SECCOMP.data);
}

fn childNote(text: []const u8) void {
    _ = linux.write(2, text.ptr, text.len);
}

/// Install a statx notifier and pass its fd across `sock`.
/// An ordinary stat returns before the parent can deliver SIGTERM, so the
/// parent stops that stat in the kernel and signals there.
fn handListener(sock: linux.fd_t) bool {
    if (linux.errno(linux.prctl(@backingInt(linux.PR.SET_NO_NEW_PRIVS), 1, 0, 0, 0)) != .SUCCESS) {
        childNote("seccomp: no_new_privs\n");
        return false;
    }
    const filters = [_]SockFilter{
        .{ .code = 0x20, .jt = 0, .jf = 0, .k = 0 },
        .{ .code = 0x15, .jt = 0, .jf = 1, .k = @backingInt(linux.SYS.statx) },
        .{ .code = 0x06, .jt = 0, .jf = 0, .k = linux.SECCOMP.RET.USER_NOTIF },
        .{ .code = 0x06, .jt = 0, .jf = 0, .k = linux.SECCOMP.RET.ALLOW },
    };
    const prog = SockFprog{ .len = @intCast(filters.len), .filter = &filters };
    const fd = linux.seccomp(linux.SECCOMP.SET_MODE_FILTER, linux.SECCOMP.FILTER_FLAG.NEW_LISTENER, &prog);
    if (linux.errno(fd) != .SUCCESS) {
        childNote("seccomp: filter\n");
        return false;
    }
    if (!sendFd(sock, @intCast(fd))) {
        childNote("seccomp: send\n");
        return false;
    }
    _ = linux.close(@intCast(fd));
    return true;
}

fn sendFd(sock: linux.fd_t, fd: i32) bool {
    var byte = [_]u8{1};
    var iov = [_]std.posix.iovec_const{.{ .base = &byte, .len = 1 }};
    var cbuf: [64]u8 align(8) = undefined;
    @memset(&cbuf, 0);
    const hdr: *linux.cmsghdr = @ptrCast(&cbuf);
    const cmsg_len = @sizeOf(linux.cmsghdr) + @sizeOf(i32);
    hdr.* = .{ .len = cmsg_len, .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS };
    const fdp: *i32 = @ptrFromInt(@intFromPtr(&cbuf) + @sizeOf(linux.cmsghdr));
    fdp.* = fd;
    const space = std.mem.alignForward(usize, cmsg_len, @sizeOf(usize));
    var msg = linux.msghdr_const{
        .name = null,
        .namelen = 0,
        .iov = &iov,
        .iovlen = 1,
        .control = &cbuf,
        .controllen = space,
        .flags = 0,
    };
    const n = linux.sendmsg(sock, &msg, 0);
    return linux.errno(n) == .SUCCESS and n == 1;
}

/// Receive the listener fd from `sock`.
/// Returns null when no fd arrives within five seconds.
/// A peer that closes without `POLLIN` returns null immediately.
/// `EINTR` and `EAGAIN` use the time that is left.
fn recvFd(sock: linux.fd_t) ?i32 {
    const start = monoMs();
    while (true) {
        const left = 5_000 - (monoMs() - start);
        if (left <= 0) return null;
        var pfd = [_]linux.pollfd{.{ .fd = sock, .events = linux.POLL.IN, .revents = 0 }};
        const ready = linux.poll(&pfd, 1, @intCast(@min(left, @as(i64, 200))));
        const err = linux.errno(ready);
        if (err == .INTR) continue;
        if (err != .SUCCESS) return null;
        if (ready == 0) continue;
        if ((pfd[0].revents & @as(i16, linux.POLL.IN)) == 0) return null;
        var byte = [_]u8{0};
        var iov = [_]std.posix.iovec{.{ .base = &byte, .len = 1 }};
        var cbuf: [64]u8 align(8) = undefined;
        @memset(&cbuf, 0);
        var msg = linux.msghdr{
            .name = null,
            .namelen = 0,
            .iov = &iov,
            .iovlen = 1,
            .control = &cbuf,
            .controllen = cbuf.len,
            .flags = 0,
        };
        const n = linux.recvmsg(sock, &msg, linux.MSG.DONTWAIT);
        const rerr = linux.errno(n);
        if (rerr == .INTR or rerr == .AGAIN) continue;
        if (rerr != .SUCCESS or n != 1 or byte[0] != 1) return null;
        if (msg.controllen < @sizeOf(linux.cmsghdr) + @sizeOf(i32)) return null;
        const hdr: *linux.cmsghdr = @ptrCast(&cbuf);
        if (hdr.level != linux.SOL.SOCKET or hdr.type != linux.SCM.RIGHTS) return null;
        const fdp: *i32 = @ptrFromInt(@intFromPtr(&cbuf) + @sizeOf(linux.cmsghdr));
        return fdp.*;
    }
}

fn statxPath(pid: i32, addr: u64, buf: []u8) ?[]const u8 {
    if (addr == 0 or buf.len == 0) return null;
    var local = [_]std.posix.iovec{.{ .base = buf.ptr, .len = buf.len }};
    var remote = [_]std.posix.iovec_const{.{ .base = @as([*]const u8, @ptrFromInt(addr)), .len = buf.len }};
    const n = linux.process_vm_readv(pid, local[0..], remote[0..], 0);
    if (linux.errno(n) != .SUCCESS or n == 0) return null;
    const got = buf[0..n];
    const end = std.mem.indexOfScalar(u8, got, 0) orelse return null;
    return got[0..end];
}

/// Consume one queued statx notification and continue it.
/// SECCOMP_IOCTL_NOTIF_RECV is issued only when a zero-timeout poll reports POLLIN.
fn takeStatx(listener: i32, pid: i32, match: ?[]const u8, signaled: *bool, saw: *usize, last: []u8, last_len: *usize, errn: *linux.E) void {
    // SECCOMP_IOCTL_NOTIF_RECV waits while the queue is empty.
    // O_NONBLOCK does not change that wait.
    // Before Linux 6.11 the wait also stays blocked after the target has exited.
    var gate = [_]linux.pollfd{.{ .fd = listener, .events = linux.POLL.IN, .revents = 0 }};
    const ready = linux.poll(&gate, 1, 0);
    if (linux.errno(ready) != .SUCCESS) return;
    if ((gate[0].revents & @as(i16, linux.POLL.IN)) == 0) return;
    // The kernel rejects SECCOMP_IOCTL_NOTIF_RECV unless id, flags, and pid are zero.
    var note: linux.SECCOMP.notif = std.mem.zeroes(linux.SECCOMP.notif);
    const rc = linux.ioctl(listener, linux.SECCOMP.IOCTL_NOTIF.RECV, @intFromPtr(&note));
    errn.* = linux.errno(rc);
    if (errn.* != .SUCCESS) return;
    saw.* += 1;
    var path_buf: [4096]u8 = undefined;
    const path = statxPath(pid, note.data.arg1, &path_buf);
    if (path) |p| {
        const n = @min(p.len, last.len);
        @memcpy(last[0..n], p[0..n]);
        last_len.* = n;
    }
    const hit = if (match) |want| (if (path) |p| std.mem.eql(u8, p, want) else false) else true;
    if (hit and !signaled.*) {
        _ = linux.kill(pid, .TERM);
        signaled.* = true;
    }
    var resp = linux.SECCOMP.notif_resp{
        .id = note.id,
        .val = 0,
        .@"error" = 0,
        .flags = linux.SECCOMP.USER_NOTIF_FLAG_CONTINUE,
    };
    _ = linux.ioctl(listener, linux.SECCOMP.IOCTL_NOTIF.SEND, @intFromPtr(&resp));
}

fn readPipe(a: Allocator, item: *linux.pollfd, into: *std.ArrayList(u8), buf: []u8) !bool {
    if (item.fd < 0 or item.revents == 0) return false;
    const n = linux.read(item.fd, buf.ptr, buf.len);
    switch (linux.errno(n)) {
        .SUCCESS => {
            if (n == 0) {
                _ = linux.close(item.fd);
                item.fd = -1;
                return true;
            }
            try into.appendSlice(a, buf[0..n]);
        },
        .INTR, .AGAIN => {},
        else => {
            _ = linux.close(item.fd);
            item.fd = -1;
            return true;
        },
    }
    return false;
}

/// Run `argv` and send SIGTERM at a statx.
/// `stat_path` null sends it at the first statx, which is before a decision's
/// SIGTERM handler. A path sends it at the stat of that path, which
/// `--compare-config` does after its own SIGTERM handler is installed and
/// before either evaluation.
fn runTermOnStat(d: *Driver, argv: []const []const u8, env: Env, stat_path: ?[]const u8) !Ran {
    if (!notifSizesMatch()) return error.Seccomp;
    const a = d.a;
    var argv_z = try a.allocSentinel(?[*:0]const u8, argv.len, null);
    for (argv, 0..) |arg, i| argv_z[i] = (try a.dupeSentinel(u8, arg, 0)).ptr;
    var env_z = try a.allocSentinel(?[*:0]const u8, env.count(), null);
    var it = env.iterator();
    var i: usize = 0;
    while (it.next()) |entry| : (i += 1) {
        const pair = try std.fmt.allocPrint(a, "{s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* });
        env_z[i] = (try a.dupeSentinel(u8, pair, 0)).ptr;
    }
    var in_pipe: [2]linux.fd_t = undefined;
    var out_pipe: [2]linux.fd_t = undefined;
    var err_pipe: [2]linux.fd_t = undefined;
    var sv: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&in_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&out_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&err_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)) != .SUCCESS) return error.Socket;

    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.Fork;
    if (pid == 0) {
        _ = linux.dup2(in_pipe[0], 0);
        _ = linux.dup2(out_pipe[1], 1);
        _ = linux.dup2(err_pipe[1], 2);
        _ = linux.close(sv[0]);
        if (!handListener(sv[1])) linux.exit(127);
        _ = linux.close(sv[1]);
        _ = linux.execve(argv_z[0].?, argv_z.ptr, env_z.ptr);
        linux.exit(127);
    }
    _ = linux.close(in_pipe[0]);
    _ = linux.close(out_pipe[1]);
    _ = linux.close(err_pipe[1]);
    _ = linux.close(in_pipe[1]);
    _ = linux.close(sv[1]);
    const listener = recvFd(sv[0]);
    _ = linux.close(sv[0]);
    if (listener == null) {
        _ = linux.kill(@intCast(pid), .KILL);
        return collectPipes(a, pid, out_pipe[0], err_pipe[0], null, null);
    }
    return collectPipes(a, pid, out_pipe[0], err_pipe[0], listener, stat_path);
}

/// Drain the child pipes, and kill the child if they stay open past 15 seconds.
/// The listener is read only after POLLIN and is closed once the watched statx is continued.
/// HUP, ERR or NVAL without POLLIN also closes the listener.
/// A child that arrives with no listener was already killed by the caller.
fn collectPipes(a: Allocator, pid: usize, out_fd: linux.fd_t, err_fd: linux.fd_t, listener: ?i32, stat_path: ?[]const u8) !Ran {
    var stdout: std.ArrayList(u8) = .empty;
    var stderr: std.ArrayList(u8) = .empty;
    var held: ?i32 = listener;
    var fds = [_]linux.pollfd{
        .{ .fd = out_fd, .events = linux.POLL.IN },
        .{ .fd = err_fd, .events = linux.POLL.IN },
        .{ .fd = held orelse -1, .events = linux.POLL.IN },
    };
    var signaled = false;
    var saw: usize = 0;
    var last: [192]u8 = undefined;
    var last_len: usize = 0;
    var errn: linux.E = .SUCCESS;
    const child: i32 = @intCast(pid);
    const start = monoMs();
    var buf: [4096]u8 = undefined;
    while (fds[0].fd >= 0 or fds[1].fd >= 0) {
        if (monoMs() - start > 15_000) {
            _ = linux.kill(child, .KILL);
            break;
        }
        const ready = linux.poll(&fds, 3, 200);
        if (linux.errno(ready) == .INTR) continue;
        if (linux.errno(ready) != .SUCCESS) break;
        if (try readPipe(a, &fds[0], &stdout, &buf)) {}
        if (try readPipe(a, &fds[1], &stderr, &buf)) {}
        if (held) |fd| {
            const rev = fds[2].revents;
            const pollin = (rev & @as(i16, linux.POLL.IN)) != 0;
            if (pollin and !signaled)
                takeStatx(fd, child, stat_path, &signaled, &saw, &last, &last_len, &errn);
            const hung = !pollin and (rev & @as(i16, linux.POLL.HUP | linux.POLL.ERR | linux.POLL.NVAL)) != 0;
            // A second SECCOMP_IOCTL_NOTIF_RECV after the matching statx was continued never returns.
            // Closing the listener also releases a target still blocked in statx.
            if (signaled or hung) {
                _ = linux.close(fd);
                held = null;
                fds[2].fd = -1;
            }
        }
    }
    if (held) |fd| _ = linux.close(fd);
    if (fds[0].fd >= 0) _ = linux.close(fds[0].fd);
    if (fds[1].fd >= 0) _ = linux.close(fds[1].fd);
    const note = if (listener == null)
        "no listener"
    else if (signaled)
        "signaled"
    else
        std.fmt.allocPrint(a, "no signal saw={d} err={d} rev={d} last={s}", .{ saw, @backingInt(errn), fds[2].revents, last[0..last_len] }) catch "no signal";
    var ran = waitRanBound(pid, stdout, stderr, note);
    ran.saw = saw;
    ran.recv_err = @intCast(@backingInt(errn));
    return ran;
}

const bound_stuck_note = "the child did not exit after the seccomp listener closed";

/// The production bounded wait collects an exited child, kills a sleeper, and sees a closed listener release statx.
/// The listener-fd handoff returns within five seconds, and a killed child with no listener drains without waiting out the fifteen-second collect deadline.
fn boundChildWait(d: *Driver) void {
    boundExitedChild(d);
    boundSleeper(d);
    boundClosedListener(d);
    boundOneRead(d);
    boundHandoffPrompt(d);
    boundHandoffClosed(d);
    boundHandoffSilent(d);
    boundMissingDrain(d);
}

fn boundExitedChild(d: *Driver) void {
    const name = "a child that has already exited is collected by the bounded wait";
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) {
        d.fail(name, "fork failed");
        return;
    }
    if (pid == 0) linux.exit(41);
    const child: i32 = @intCast(pid);
    const sample = takeBound(child);
    std.debug.print("bounded wait exited code {d} elapsed {d} ms\n", .{ sample.ran.code, sample.elapsed });
    const ok = sample.ran.code == 41 and sample.ran.term_sig == 0 and sample.elapsed < 1_500 and sample.ran.note.len == 0 and childGone(child);
    if (!ok) settleChild(child);
    d.expect(name, ok, boundDetail(d, sample));
}

fn boundSleeper(d: *Driver) void {
    const name = "a child that stays alive is killed and collected by the bounded wait";
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) {
        d.fail(name, "fork failed");
        return;
    }
    if (pid == 0) {
        var ts: linux.timespec = .{ .sec = 30, .nsec = 0 };
        _ = linux.nanosleep(&ts, null);
        linux.exit(0);
    }
    const child: i32 = @intCast(pid);
    const sample = takeBound(child);
    std.debug.print("bounded wait sleeper code {d} elapsed {d} ms\n", .{ sample.ran.code, sample.elapsed });
    const ok = sample.ran.code == 128 and sample.elapsed >= 5_000 and sample.elapsed <= 6_500 and std.mem.eql(u8, sample.ran.note, bound_stuck_note) and childGone(child);
    if (!ok) settleChild(child);
    d.expect(name, ok, boundDetail(d, sample));
}

fn boundClosedListener(d: *Driver) void {
    const name = "a child blocked in statx exits after the listener closes";
    if (!notifSizesMatch()) {
        d.fail(name, "the notification sizes do not match");
        return;
    }
    var sv: [2]linux.fd_t = undefined;
    if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)) != .SUCCESS) {
        d.fail(name, "socketpair failed");
        return;
    }
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) {
        _ = linux.close(sv[0]);
        _ = linux.close(sv[1]);
        d.fail(name, "fork failed");
        return;
    }
    if (pid == 0) {
        _ = linux.close(sv[0]);
        if (!handListener(sv[1])) linux.exit(127);
        _ = linux.close(sv[1]);
        // Sleep past the 1500 ms collection budget, then call statx.
        var pause: linux.timespec = .{ .sec = 2, .nsec = 0 };
        _ = linux.nanosleep(&pause, null);
        var st: linux.Statx = undefined;
        const rc = linux.statx(linux.AT.FDCWD, "/", 0, linux.STATX.BASIC_STATS, &st);
        linux.exit(if (linux.errno(rc) == .SUCCESS) 0 else 42);
    }
    _ = linux.close(sv[1]);
    const child: i32 = @intCast(pid);
    if (!waitReadable(sv[0], 2_000)) {
        _ = linux.close(sv[0]);
        settleChild(child);
        d.fail(name, "the listener fd did not arrive");
        return;
    }
    const listener = recvFd(sv[0]);
    _ = linux.close(sv[0]);
    const fd = listener orelse {
        settleChild(child);
        d.fail(name, "the listener fd was not received");
        return;
    };
    // Close only after the notification is queued.
    if (!waitReadable(fd, 3_000)) {
        _ = linux.close(fd);
        settleChild(child);
        d.fail(name, "the statx notification did not arrive");
        return;
    }
    _ = linux.close(fd);
    const sample = takeBound(child);
    std.debug.print("bounded wait closed listener code {d} term {d} elapsed {d} ms\n", .{ sample.ran.code, sample.ran.term_sig, sample.elapsed });
    const ok = sample.ran.code == 42 and sample.ran.term_sig == 0 and sample.elapsed < 1_500 and sample.ran.note.len == 0 and childGone(child);
    if (!ok) settleChild(child);
    d.expect(name, ok, boundDetail(d, sample));
}

/// One statx through collectPipes is one successful listener read.
fn boundOneRead(d: *Driver) void {
    const name = "a queued statx is the only listener read";
    const start = monoMs();
    const ran = runOneStat(d) catch |err| {
        d.fail(name, @errorName(err));
        return;
    };
    const elapsed = monoMs() - start;
    std.debug.print("one stat saw {d} recv {d} code {d} elapsed {d} ms\n", .{ ran.saw, ran.recv_err, ran.code, elapsed });
    const detail = std.fmt.allocPrint(d.a, "code={d} sig={d} saw={d} recv={d} note={s} elapsed={d}", .{ ran.code, ran.term_sig, ran.saw, ran.recv_err, ran.note, elapsed }) catch "one stat";
    d.expect(name, ran.code == 0 and ran.term_sig == 0 and ran.saw == 1 and ran.recv_err == 0 and elapsed < 2_000, detail);
}

fn runOneStat(d: *Driver) !Ran {
    if (!notifSizesMatch()) return error.Seccomp;
    const a = d.a;
    var out_pipe: [2]linux.fd_t = undefined;
    var err_pipe: [2]linux.fd_t = undefined;
    var sv: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&out_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.pipe2(&err_pipe, .{ .CLOEXEC = true })) != .SUCCESS) return error.Pipe;
    if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)) != .SUCCESS) return error.Socket;
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) return error.Fork;
    if (pid == 0) {
        _ = linux.close(out_pipe[0]);
        _ = linux.close(err_pipe[0]);
        _ = linux.close(sv[0]);
        if (!handListener(sv[1])) linux.exit(127);
        _ = linux.close(sv[1]);
        var st: linux.Statx = undefined;
        const rc = linux.statx(linux.AT.FDCWD, "/", 0, linux.STATX.BASIC_STATS, &st);
        linux.exit(if (linux.errno(rc) == .SUCCESS) 0 else 42);
    }
    _ = linux.close(out_pipe[1]);
    _ = linux.close(err_pipe[1]);
    _ = linux.close(sv[1]);
    const listener = recvFd(sv[0]);
    _ = linux.close(sv[0]);
    if (listener == null) {
        _ = linux.kill(@intCast(pid), .KILL);
        return collectPipes(a, pid, out_pipe[0], err_pipe[0], null, null);
    }
    return collectPipes(a, pid, out_pipe[0], err_pipe[0], listener, "/eag-watch-miss");
}

fn boundHandoffPrompt(d: *Driver) void {
    const name = "a listener fd that is already queued is received in under half a second";
    var sv: [2]linux.fd_t = undefined;
    var pipe_fd: [2]linux.fd_t = undefined;
    if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)) != .SUCCESS) {
        d.fail(name, "socketpair failed");
        return;
    }
    if (linux.errno(linux.pipe2(&pipe_fd, .{ .CLOEXEC = true })) != .SUCCESS) {
        _ = linux.close(sv[0]);
        _ = linux.close(sv[1]);
        d.fail(name, "pipe failed");
        return;
    }
    if (!sendFd(sv[1], pipe_fd[0])) {
        _ = linux.close(sv[0]);
        _ = linux.close(sv[1]);
        _ = linux.close(pipe_fd[0]);
        _ = linux.close(pipe_fd[1]);
        d.fail(name, "send failed");
        return;
    }
    const start = monoMs();
    const got = recvFd(sv[0]);
    const elapsed = monoMs() - start;
    if (got) |fd| _ = linux.close(fd);
    _ = linux.close(sv[0]);
    _ = linux.close(sv[1]);
    _ = linux.close(pipe_fd[0]);
    _ = linux.close(pipe_fd[1]);
    const detail = std.fmt.allocPrint(d.a, "elapsed {d}", .{elapsed}) catch "handoff queued";
    d.expect(name, got != null and elapsed < 500, detail);
}

fn boundHandoffClosed(d: *Driver) void {
    const name = "a closed handoff socket returns in under half a second";
    var sv: [2]linux.fd_t = undefined;
    if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)) != .SUCCESS) {
        d.fail(name, "socketpair failed");
        return;
    }
    _ = linux.close(sv[1]);
    const start = monoMs();
    const got = recvFd(sv[0]);
    const elapsed = monoMs() - start;
    _ = linux.close(sv[0]);
    const detail = std.fmt.allocPrint(d.a, "elapsed {d}", .{elapsed}) catch "handoff closed";
    d.expect(name, got == null and elapsed < 500, detail);
}

fn boundHandoffSilent(d: *Driver) void {
    const name = "a listener fd that never arrives returns within five seconds";
    var sv: [2]linux.fd_t = undefined;
    if (linux.errno(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0, &sv)) != .SUCCESS) {
        d.fail(name, "socketpair failed");
        return;
    }
    const start = monoMs();
    const got = recvFd(sv[0]);
    const elapsed = monoMs() - start;
    _ = linux.close(sv[0]);
    _ = linux.close(sv[1]);
    const detail = std.fmt.allocPrint(d.a, "elapsed {d}", .{elapsed}) catch "handoff silent";
    d.expect(name, got == null and elapsed >= 5_000 and elapsed <= 6_500, detail);
}

fn boundMissingDrain(d: *Driver) void {
    const name = "a missing listener drains a killed child without the fifteen-second deadline";
    var out_pipe: [2]linux.fd_t = undefined;
    var err_pipe: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&out_pipe, .{ .CLOEXEC = true })) != .SUCCESS) {
        d.fail(name, "pipe failed");
        return;
    }
    if (linux.errno(linux.pipe2(&err_pipe, .{ .CLOEXEC = true })) != .SUCCESS) {
        _ = linux.close(out_pipe[0]);
        _ = linux.close(out_pipe[1]);
        d.fail(name, "pipe failed");
        return;
    }
    const pid = linux.fork();
    if (linux.errno(pid) != .SUCCESS) {
        _ = linux.close(out_pipe[0]);
        _ = linux.close(out_pipe[1]);
        _ = linux.close(err_pipe[0]);
        _ = linux.close(err_pipe[1]);
        d.fail(name, "fork failed");
        return;
    }
    if (pid == 0) {
        _ = linux.close(out_pipe[0]);
        _ = linux.close(err_pipe[0]);
        var ts: linux.timespec = .{ .sec = 30, .nsec = 0 };
        _ = linux.nanosleep(&ts, null);
        linux.exit(0);
    }
    _ = linux.close(out_pipe[1]);
    _ = linux.close(err_pipe[1]);
    const child: i32 = @intCast(pid);
    _ = linux.kill(child, .KILL);
    const start = monoMs();
    const ran = collectPipes(d.a, pid, out_pipe[0], err_pipe[0], null, null) catch |err| {
        settleChild(child);
        d.fail(name, @errorName(err));
        return;
    };
    const elapsed = monoMs() - start;
    const sigkill: u8 = @intCast(@backingInt(linux.SIG.KILL));
    const ok = ran.term_sig == sigkill and std.mem.eql(u8, ran.note, "no listener") and elapsed < 1_500 and childGone(child);
    if (!ok) settleChild(child);
    const detail = std.fmt.allocPrint(d.a, "code {d} signal {d} elapsed {d} note {s}", .{ ran.code, ran.term_sig, elapsed, ran.note }) catch "missing listener";
    d.expect(name, ok, detail);
}

const BoundSample = struct {
    ran: Ran,
    elapsed: i64,
};

fn takeBound(child: i32) BoundSample {
    const stdout: std.ArrayList(u8) = .empty;
    const stderr: std.ArrayList(u8) = .empty;
    const start = monoMs();
    const ran = waitRanBound(@as(usize, @intCast(child)), stdout, stderr, "");
    return .{ .ran = ran, .elapsed = monoMs() - start };
}

fn boundDetail(d: *Driver, sample: BoundSample) []const u8 {
    return std.fmt.allocPrint(d.a, "code {d} signal {d} elapsed {d} note {s}", .{ sample.ran.code, sample.ran.term_sig, sample.elapsed, sample.ran.note }) catch "bounded wait";
}

fn childGone(pid: i32) bool {
    var status: i32 = 0;
    const wr = linux.waitpid(pid, &status, linux.W.NOHANG);
    if (linux.errno(wr) != .CHILD) return false;
    const probe = linux.syscall2(.kill, @as(u64, @as(u32, @bitCast(pid))), 0);
    return linux.errno(probe) == .SRCH;
}

fn settleChild(pid: i32) void {
    _ = linux.kill(pid, .KILL);
    const start = monoMs();
    while (monoMs() - start < 1_000) {
        var status: i32 = 0;
        const wr = linux.waitpid(pid, &status, linux.W.NOHANG);
        const err = linux.errno(wr);
        if (err == .INTR) continue;
        if (err != .SUCCESS or wr == pid) return;
        var ts: linux.timespec = .{ .sec = 0, .nsec = 20 * 1000 * 1000 };
        _ = linux.nanosleep(&ts, null);
    }
}

fn waitReadable(fd: i32, budget_ms: i64) bool {
    const start = monoMs();
    while (monoMs() - start < budget_ms) {
        var fds = [1]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN, .revents = 0 }};
        const ready = linux.poll(&fds, 1, 50);
        const err = linux.errno(ready);
        if (err == .INTR) continue;
        if (err != .SUCCESS) return false;
        if ((fds[0].revents & @as(i16, linux.POLL.IN)) != 0) return true;
    }
    return false;
}
