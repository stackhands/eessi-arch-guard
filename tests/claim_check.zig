//! Independent checks of the restore helper in zig/guard.zig.
//! argv: claim-check GUARD LMOD
//! The same binary is also the Lmod the helper runs: it records the
//! environment of that launch, then execs the real Lmod double.
//! Bash is the oracle for SHLVL and PWD. The helper is not.

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

const zen2 = "x86_64/amd/zen2";
const foreign_pwd = "/tmp/not-a-workdir-eessi";
const set_pwd = "/keep-eessi-arch-guard";
const startup = [_][]const u8{ "BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "BASH_XTRACEFD", "PS4" };

const Ran = struct {
    code: u8,
    stdout: []const u8,
    stderr: []const u8,
};

const OldPwd = enum { foreign, cwd, slash };

const Row = struct {
    name: []const u8,
    incoming: []const u8,
    old_pwd: OldPwd,
    set: ?[]const u8 = null,
    unset: ?[]const u8 = null,
    fragment: []const u8,
    poison: ?[]const u8 = null,
};

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len >= 2 and (std.mem.eql(u8, args[1], "python") or std.mem.eql(u8, args[1], "bash"))) {
        return probe(a, args, init.environ_map);
    }
    if (args.len != 3) {
        std.debug.print("usage: claim-check GUARD LMOD\n", .{});
        return 2;
    }
    var cwd_buf: [4096]u8 = undefined;
    const got = linux.getcwd(&cwd_buf, cwd_buf.len);
    if (linux.errno(got) != .SUCCESS) return error.Getcwd;
    const cwd = try a.dupe(u8, std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&cwd_buf)), 0));
    const base = try std.fmt.allocPrint(a, "/tmp/eag-claim.{d}", .{linux.getpid()});
    try std.Io.Dir.cwd().createDirPath(init.io, base);
    chmod(a, base, 0o700);
    const prefix = try std.fmt.allocPrint(a, "{s}/prefix", .{base});
    const soft = try std.fmt.allocPrint(a, "{s}/software/linux/{s}/software", .{ prefix, zen2 });
    const home = try std.fmt.allocPrint(a, "{s}/temp", .{base});
    try std.Io.Dir.cwd().createDirPath(init.io, soft);
    try std.Io.Dir.cwd().createDirPath(init.io, home);
    chmod(a, home, 0o700);
    const lmod = try installExe(a, init.io, base, "lmod", args[2]);
    const probe_bin = try installExe(a, init.io, base, "probe", try selfExe(a));
    const tracer = try compileTracer(a, init.io, base);
    const path = try bashPath(a, init.io, base, cwd, init.environ_map.get("PATH") orelse "/usr/local/bin:/bin:/usr/bin");
    const oracle_run = try std.fmt.allocPrint(a, "{s}/oracle-run.sh", .{base});
    try writeFile(init.io, oracle_run, "source \"$1\" >/dev/null || exit 4\nexec env -0\n");
    const leak = try std.fmt.allocPrint(a, "{s}/startup-leak.sh", .{base});
    try writeFile(init.io, leak, "echo STARTUP_LEAKED\n");

    const rows = [_]Row{
        .{
            .name = "a shell level of 5 and a foreign PWD match Bash, and fragment.sh is not opened",
            .incoming = "5",
            .old_pwd = .foreign,
            .fragment = "true\n",
            .poison = "fragment.sh",
        },
        .{
            .name = "apply.sh is not opened",
            .incoming = "5",
            .old_pwd = .foreign,
            .fragment = "true\n",
            .poison = "apply.sh",
        },
        .{
            .name = "a shell level of 999 matches Bash",
            .incoming = "999",
            .old_pwd = .foreign,
            .fragment = "true\n",
        },
        .{
            .name = "a fragment shell level of 7 matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "SHLVL=7",
            .fragment = "SHLVL=7\n",
        },
        .{
            .name = "a fragment shell level of 1001 matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "SHLVL=1001",
            .fragment = "SHLVL=1001\n",
        },
        .{
            .name = "a fragment shell level with a trailing newline matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "SHLVL=5\n",
            .fragment = "SHLVL=$'5\\n'\n",
        },
        .{
            .name = "a fragment shell level with a trailing carriage return matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "SHLVL=5\r",
            .fragment = "SHLVL=$'5\\r'\n",
        },
        .{
            .name = "a fragment shell level with a trailing vertical tab matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "SHLVL=5\x0b",
            .fragment = "SHLVL=$'5\\v'\n",
        },
        .{
            .name = "a fragment shell level with a trailing form feed matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "SHLVL=5\x0c",
            .fragment = "SHLVL=$'5\\f'\n",
        },
        .{
            .name = "an incoming shell level with a trailing newline matches Bash",
            .incoming = "5\n",
            .old_pwd = .foreign,
            .fragment = "true\n",
        },
        .{
            .name = "an incoming shell level with a trailing carriage return matches Bash",
            .incoming = "5\r",
            .old_pwd = .foreign,
            .fragment = "true\n",
        },
        .{
            .name = "an incoming shell level with a trailing vertical tab matches Bash",
            .incoming = "5\x0b",
            .old_pwd = .foreign,
            .fragment = "true\n",
        },
        .{
            .name = "an incoming shell level with a trailing form feed matches Bash",
            .incoming = "5\x0c",
            .old_pwd = .foreign,
            .fragment = "true\n",
        },
        .{
            .name = "a cleared shell level matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .unset = "SHLVL",
            .fragment = "unset SHLVL\n",
        },
        .{
            .name = "a fragment PWD matches Bash",
            .incoming = "5",
            .old_pwd = .foreign,
            .set = "PWD=" ++ set_pwd,
            .fragment = "PWD=" ++ set_pwd ++ "\n",
        },
        .{
            .name = "a cleared PWD matches Bash when the old PWD names the working directory",
            .incoming = "5",
            .old_pwd = .cwd,
            .unset = "PWD",
            .fragment = "unset PWD\n",
        },
        .{
            .name = "an untouched PWD with a trailing slash matches Bash",
            .incoming = "5",
            .old_pwd = .slash,
            .fragment = "true\n",
        },
    };

    var failures: u32 = 0;
    var count: u32 = 0;
    for (rows, 0..) |row, index| {
        try oneRow(a, init.io, .{
            .guard = args[1],
            .lmod = lmod,
            .probe_bin = probe_bin,
            .tracer = tracer,
            .prefix = prefix,
            .home = home,
            .cwd = cwd,
            .base = base,
            .oracle_run = oracle_run,
            .leak = leak,
            .path = path,
            .index = index,
        }, row, &count, &failures);
    }
    std.debug.print("{d} passed, {d} failed\n", .{ count, failures });
    return if (failures == 0) 0 else 1;
}

const World = struct {
    guard: []const u8,
    lmod: []const u8,
    probe_bin: []const u8,
    tracer: []const u8,
    prefix: []const u8,
    home: []const u8,
    cwd: []const u8,
    base: []const u8,
    oracle_run: []const u8,
    leak: []const u8,
    path: []const u8,
    index: usize,
};

fn oneRow(a: Allocator, io: std.Io, w: World, row: Row, count: *u32, failures: *u32) !void {
    const old = switch (row.old_pwd) {
        .foreign => foreign_pwd,
        .cwd => w.cwd,
        .slash => try std.fmt.allocPrint(a, "{s}/", .{w.cwd}),
    };
    const record = try std.fmt.allocPrint(a, "{s}/record-{d}", .{ w.base, w.index });
    const fragment = try std.fmt.allocPrint(a, "{s}/fragment-{d}.sh", .{ w.base, w.index });
    try writeFile(io, fragment, row.fragment);

    var module = std.process.Environ.Map.init(a);
    try module.put("PATH", w.path);
    try module.put("EESSI_TEST_BASE_PATH", w.path);
    try module.put("HOME", w.home);
    try module.put("TMPDIR", w.home);
    try module.put("USER", "tester");
    try module.put("LANG", "C");
    try module.put("LC_ALL", "C");
    try module.put("EESSI_PREFIX", w.prefix);
    try module.put("EESSI_OS_TYPE", "linux");
    try module.put("EESSI_VERSION", "2025.06");
    try module.put("EESSI_SOFTWARE_SUBDIR_OVERRIDE", zen2);
    try module.put("LOADEDMODULES", "EESSI/2025.06");
    try module.put("SHLVL", row.incoming);
    try module.put("PWD", old);
    try module.put("EESSI_CLAIM_RECORD", record);
    try module.put("EESSI_CLAIM_LMOD", w.lmod);
    try module.put("BASH_ENV", w.leak);
    try module.put("ENV", w.leak);
    try module.put("SHELLOPTS", "xtrace");
    try module.put("BASHOPTS", "xtrace");
    try module.put("BASH_XTRACEFD", "2");
    try module.put("PS4", "+ ");
    const assignments = if (row.set) |extra|
        try std.fmt.allocPrint(a, "CLAIM_MARK=applied;{s}", .{extra})
    else
        "CLAIM_MARK=applied";
    try module.put("EESSI_TEST_LMOD_SET", assignments);
    if (row.unset) |name| try module.put("EESSI_TEST_LMOD_UNSET", name);

    var process = try copyEnv(a, &module);
    try process.put("PROCESS_ONLY", "process-only");
    const request = try restoreRequest(a, &module, w.probe_bin);

    const argv: []const []const u8 = if (row.poison) |needle|
        &.{ w.tracer, "5", "open", "1", needle, "--", w.guard, "--restore" }
    else
        &.{ w.guard, "--restore" };
    const ran = try run(a, argv, &process, request);

    var bash_env = std.process.Environ.Map.init(a);
    try bash_env.put("PATH", "/usr/bin:/bin");
    try bash_env.put("SHLVL", row.incoming);
    try bash_env.put("PWD", old);
    const bash = try std.process.run(a, io, .{
        .argv = &.{ "bash", "--noprofile", "--norc", "--", w.oracle_run, fragment },
        .cwd = .{ .path = w.cwd },
        .environ_map = &bash_env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    });
    const bash_ok = bash.term == .exited and bash.term.exited == 0;
    const bash_shlvl = envValue(bash.stdout, "SHLVL");
    const bash_pwd = envValue(bash.stdout, "PWD");
    const helper_shlvl = jsonStringField(ran.stdout, "SHLVL");
    const helper_pwd = jsonStringField(ran.stdout, "PWD");
    const seen = readFile(a, record) orelse "";
    const launch_ok = recordOk(seen);
    const applied = std.mem.indexOf(u8, ran.stdout, "\"CLAIM_MARK\": \"applied\"") != null;
    const quiet = std.mem.indexOf(u8, ran.stdout, "STARTUP_LEAKED") == null and std.mem.indexOf(u8, ran.stderr, "STARTUP_LEAKED") == null;
    const restored = ran.code == 0 and std.mem.indexOf(u8, ran.stdout, "\"ok\": true") != null and std.mem.indexOf(u8, ran.stderr, "restore failed") == null;
    const matched = bash_ok and eqOpt(helper_shlvl, bash_shlvl) and eqOpt(helper_pwd, bash_pwd);
    const ok = restored and applied and quiet and launch_ok and matched;
    const detail = try std.fmt.allocPrint(a, "code {d} shlvl {s} pwd {s} bash {s} {s} record {s} stderr {s}", .{
        ran.code,
        helper_shlvl orelse "-",
        helper_pwd orelse "-",
        bash_shlvl orelse "-",
        bash_pwd orelse "-",
        seen,
        ran.stderr,
    });
    expect(count, failures, row.name, ok, detail);
}

/// A PATH whose first directory links the `bash` that `search` names,
/// so the helper reads the same Bash this check runs.
fn bashPath(a: Allocator, io: std.Io, base: []const u8, cwd: []const u8, search: []const u8) ![]const u8 {
    var dirs = std.mem.splitScalar(u8, search, ':');
    while (dirs.next()) |dir| {
        const root = if (std.fs.path.isAbsolute(dir)) dir else try std.fs.path.join(a, &.{ cwd, dir });
        const candidate = try std.fmt.allocPrintSentinel(a, "{s}/bash", .{root}, 0);
        if (linux.errno(linux.faccessat(linux.AT.FDCWD, candidate.ptr, linux.X_OK, 0)) != .SUCCESS) continue;
        const holder = try std.fmt.allocPrint(a, "{s}/bashbin", .{base});
        try std.Io.Dir.cwd().createDirPath(io, holder);
        const link = try std.fmt.allocPrintSentinel(a, "{s}/bash", .{holder}, 0);
        if (linux.errno(linux.symlink(candidate.ptr, link.ptr)) != .SUCCESS) return error.Symlink;
        return std.fmt.allocPrint(a, "{s}:/usr/bin:/bin", .{holder});
    }
    return error.NoBash;
}

fn recordOk(seen: []const u8) bool {
    var modes: u32 = 0;
    var absent = std.mem.zeroes([startup.len]u32);
    var lines = std.mem.splitScalar(u8, seen, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.eql(u8, line, "PROCESS_ONLY=present")) return false;
        if (std.mem.startsWith(u8, line, "MODE=")) {
            if (!std.mem.eql(u8, line, "MODE=python")) return false;
            modes += 1;
            continue;
        }
        for (startup, 0..) |name, i| {
            if (std.mem.startsWith(u8, line, name) and line.len > name.len and line[name.len] == '=') {
                if (!std.mem.endsWith(u8, line, "=absent")) return false;
                absent[i] += 1;
            }
        }
    }
    if (modes < 2) return false;
    for (absent) |n| if (n != modes) return false;
    return true;
}

fn probe(a: Allocator, args: []const []const u8, env: *std.process.Environ.Map) u8 {
    const record = env.get("EESSI_CLAIM_RECORD") orelse return 1;
    const real = env.get("EESSI_CLAIM_LMOD") orelse return 1;
    var text: std.ArrayList(u8) = .empty;
    const mode = if (args.len >= 2) args[1] else "";
    const mode_line = std.fmt.allocPrint(a, "MODE={s}\n", .{mode}) catch return 1;
    text.appendSlice(a, mode_line) catch return 1;
    const process_only = if (env.get("PROCESS_ONLY") != null) "present" else "absent";
    const process_line = std.fmt.allocPrint(a, "PROCESS_ONLY={s}\n", .{process_only}) catch return 1;
    text.appendSlice(a, process_line) catch return 1;
    for (startup) |name| {
        const state = if (env.get(name) != null) "present" else "absent";
        const line = std.fmt.allocPrint(a, "{s}={s}\n", .{ name, state }) catch return 1;
        text.appendSlice(a, line) catch return 1;
    }
    if (!appendFile(record, text.items)) return 1;

    var argv = a.allocSentinel(?[*:0]const u8, args.len, null) catch return 1;
    argv[0] = (a.dupeSentinel(u8, real, 0) catch return 1).ptr;
    for (args[1..], 1..) |arg, i| argv[i] = (a.dupeSentinel(u8, arg, 0) catch return 1).ptr;
    var envp = a.allocSentinel(?[*:0]const u8, env.count(), null) catch return 1;
    var it = env.iterator();
    var i: usize = 0;
    while (it.next()) |entry| : (i += 1) {
        const pair = std.fmt.allocPrint(a, "{s}={s}", .{ entry.key_ptr.*, entry.value_ptr.* }) catch return 1;
        envp[i] = (a.dupeSentinel(u8, pair, 0) catch return 1).ptr;
    }
    _ = linux.execve(argv[0].?, argv.ptr, envp.ptr);
    return 127;
}

fn expect(count: *u32, failures: *u32, name: []const u8, ok: bool, detail: []const u8) void {
    if (ok) {
        count.* += 1;
        std.debug.print("ok {s}\n", .{name});
    } else {
        failures.* += 1;
        std.debug.print("FAIL {s}: {s}\n", .{ name, detail });
    }
}

fn compileTracer(a: Allocator, io: std.Io, base: []const u8) ![]const u8 {
    const out = try std.fmt.allocPrint(a, "{s}/fs_fail", .{base});
    const ran = try std.process.run(a, io, .{
        .argv = &.{ "gcc", "-O2", "-Wall", "-Wextra", "-o", out, "tests/fs_fail.c" },
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 20),
    });
    if (ran.term != .exited or ran.term.exited != 0) {
        std.debug.print("gcc fs_fail: {s}\n", .{ran.stderr});
        return error.Compile;
    }
    return out;
}

fn selfExe(a: Allocator) ![]const u8 {
    var buf: [4096]u8 = undefined;
    const n = linux.readlink("/proc/self/exe", &buf, buf.len);
    if (linux.errno(n) != .SUCCESS or n == 0 or n >= buf.len) return error.ReadLink;
    return a.dupe(u8, buf[0..n]);
}

fn installExe(a: Allocator, io: std.Io, base: []const u8, name: []const u8, src: []const u8) ![]const u8 {
    const bindir = try std.fmt.allocPrint(a, "{s}/bin", .{base});
    try std.Io.Dir.cwd().createDirPath(io, bindir);
    const dst = try std.fmt.allocPrint(a, "{s}/{s}", .{ bindir, name });
    const body = try std.Io.Dir.cwd().readFileAlloc(io, src, a, .limited(64 << 20));
    try writeFile(io, dst, body);
    chmod(a, dst, 0o755);
    return dst;
}

fn copyEnv(a: Allocator, src: *std.process.Environ.Map) !std.process.Environ.Map {
    var dst = std.process.Environ.Map.init(a);
    var it = src.iterator();
    while (it.next()) |entry| try dst.put(entry.key_ptr.*, entry.value_ptr.*);
    return dst;
}

fn restoreRequest(a: Allocator, env: *std.process.Environ.Map, lmod: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "{\"v\": 1, \"env\": {");
    var it = env.iterator();
    var first = true;
    while (it.next()) |entry| {
        if (!first) try out.appendSlice(a, ", ");
        first = false;
        try jsonString(a, &out, entry.key_ptr.*);
        try out.appendSlice(a, ": ");
        try jsonString(a, &out, entry.value_ptr.*);
    }
    try out.appendSlice(a, "}, \"eessi\": \"EESSI/2025.06\", \"modules\": [], \"lmod\": ");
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
            '\r' => try out.appendSlice(a, "\\r"),
            '\t' => try out.appendSlice(a, "\\t"),
            0x08 => try out.appendSlice(a, "\\b"),
            0x0c => try out.appendSlice(a, "\\f"),
            else => {
                if (ch < 0x20) {
                    try out.appendSlice(a, try std.fmt.allocPrint(a, "\\u{x:0>4}", .{ch}));
                } else {
                    try out.append(a, ch);
                }
            },
        }
    }
    try out.append(a, '"');
}

fn jsonStringField(text: []const u8, name: []const u8) ?[]const u8 {
    var key_buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "\"{s}\": \"", .{name}) catch return null;
    const at = std.mem.indexOf(u8, text, key) orelse return null;
    const rest = text[at + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    return rest[0..end];
}

fn envValue(blob: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, blob, 0);
    while (it.next()) |part| {
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        if (std.mem.eql(u8, part[0..eq], name)) return part[eq + 1 ..];
    }
    return null;
}

fn eqOpt(left: ?[]const u8, right: ?[]const u8) bool {
    if (left == null and right == null) return true;
    if (left == null or right == null) return false;
    return std.mem.eql(u8, left.?, right.?);
}

fn writeFile(io: std.Io, path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

fn readFile(a: Allocator, path: []const u8) ?[]u8 {
    const z = a.dupeSentinel(u8, path, 0) catch return null;
    const fd = linux.open(z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd) != .SUCCESS) return null;
    defer _ = linux.close(@intCast(fd));
    var body: std.ArrayList(u8) = .empty;
    var tmp: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(@intCast(fd), &tmp, tmp.len);
        switch (linux.errno(n)) {
            .SUCCESS => {
                if (n == 0) break;
                body.appendSlice(a, tmp[0..n]) catch return null;
            },
            .INTR => continue,
            else => return null,
        }
    }
    return body.items;
}

fn appendFile(path: []const u8, data: []const u8) bool {
    var buf: [4096]u8 = undefined;
    if (path.len + 1 > buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const fd = linux.open(@ptrCast(buf[0..path.len :0]), .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
    if (linux.errno(fd) != .SUCCESS) return false;
    defer _ = linux.close(@intCast(fd));
    var off: usize = 0;
    while (off < data.len) {
        const n = linux.write(@intCast(fd), data[off..].ptr, data.len - off);
        switch (linux.errno(n)) {
            .SUCCESS => off += n,
            .INTR => continue,
            else => return false,
        }
    }
    return true;
}

fn chmod(a: Allocator, path: []const u8, mode: u32) void {
    const z = a.dupeSentinel(u8, path, 0) catch return;
    _ = linux.chmod(z.ptr, @intCast(mode));
}

fn run(a: Allocator, argv: []const []const u8, env: *std.process.Environ.Map, stdin: []const u8) !Ran {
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
        _ = linux.execve(argv_z[0].?, argv_z.ptr, env_z.ptr);
        linux.exit(127);
    }
    _ = linux.close(in_pipe[0]);
    _ = linux.close(out_pipe[1]);
    _ = linux.close(err_pipe[1]);
    _ = linux.write(in_pipe[1], stdin.ptr, stdin.len);
    _ = linux.close(in_pipe[1]);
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
    var status: i32 = 0;
    _ = linux.waitpid(@intCast(pid), &status, 0);
    const raw: u32 = @bitCast(status);
    const code: u8 = if (linux.W.IFEXITED(raw)) linux.W.EXITSTATUS(raw) else 128;
    return .{ .code = code, .stdout = stdout.items, .stderr = stderr.items };
}
