//! Independent checks of the shell level and logical PWD Bash leaves,
//! and of the Lmod double's EBROOT names and archdetect launch.
//! argv: verify-harness LMOD
//! The Bash half does not link the guard. It is the oracle for the rows
//! the guard's own tests expect.

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 2) {
        std.debug.print("usage: verify-harness LMOD\n", .{});
        return 2;
    }
    const base = try std.fmt.allocPrint(a, "/tmp/eag-verify.{d}", .{linux.getpid()});
    try std.Io.Dir.cwd().createDirPath(init.io, base);
    var failures: u32 = 0;
    var count: u32 = 0;
    try bashBook(a, init.io, base, &count, &failures);
    try lmodBook(a, init.io, base, args[1], &count, &failures);
    std.debug.print("{d} passed, {d} failed\n", .{ count, failures });
    return if (failures == 0) 0 else 1;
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

fn bashBook(a: Allocator, io: std.Io, base: []const u8, count: *u32, failures: *u32) !void {
    const apply = try std.fmt.allocPrint(a, "{s}/apply.sh", .{base});
    try writeFile(io, apply, "source \"$1\" >/dev/null || exit 4\nexec env -0\n");
    const newer = try bashSkipsAnySpace(a, io, base);
    const rows = [_]struct { name: []const u8, incoming: ?[]const u8, fragment: []const u8, want: []const u8, want53: ?[]const u8 = null }{
        .{ .name = "bash keeps a shell level of 5", .incoming = "5", .fragment = "true\n", .want = "5" },
        .{ .name = "bash resets a shell level of 999", .incoming = "999", .fragment = "true\n", .want = "0" },
        .{ .name = "bash drops a fragment shell level of 7", .incoming = "5", .fragment = "SHLVL=7\n", .want = "6" },
        .{ .name = "bash drops a fragment shell level of 1000", .incoming = "5", .fragment = "SHLVL=1000\n", .want = "999" },
        .{ .name = "bash resets a fragment shell level of 1001", .incoming = "5", .fragment = "SHLVL=1001\n", .want = "1" },
        .{ .name = "bash resets a fragment shell level of 2147483648", .incoming = "5", .fragment = "SHLVL=2147483648\n", .want = "1" },
        .{ .name = "bash clears a fragment shell level of 2147483649", .incoming = "5", .fragment = "SHLVL=2147483649\n", .want = "0" },
        .{ .name = "bash reads a trailing newline in the shell level as its release does", .incoming = "5", .fragment = "SHLVL=$'5\\n'\n", .want = "0", .want53 = "4" },
        .{ .name = "bash reads a trailing carriage return in the shell level as its release does", .incoming = "5", .fragment = "SHLVL=$'5\\r'\n", .want = "0", .want53 = "4" },
        .{ .name = "bash reads a trailing vertical tab in the shell level as its release does", .incoming = "5", .fragment = "SHLVL=$'5\\v'\n", .want = "0", .want53 = "4" },
        .{ .name = "bash reads a trailing form feed in the shell level as its release does", .incoming = "5", .fragment = "SHLVL=$'5\\f'\n", .want = "0", .want53 = "4" },
        .{ .name = "bash reads a trailing newline in the incoming shell level as its release does", .incoming = "5\n", .fragment = "true\n", .want = "0", .want53 = "5" },
        .{ .name = "bash reads a trailing carriage return in the incoming shell level as its release does", .incoming = "5\r", .fragment = "true\n", .want = "0", .want53 = "5" },
        .{ .name = "bash reads a trailing vertical tab in the incoming shell level as its release does", .incoming = "5\x0b", .fragment = "true\n", .want = "0", .want53 = "5" },
        .{ .name = "bash reads a trailing form feed in the incoming shell level as its release does", .incoming = "5\x0c", .fragment = "true\n", .want = "0", .want53 = "5" },
        .{ .name = "bash keeps a shell level with a trailing space and tab", .incoming = "5", .fragment = "SHLVL=$'5 \\t'\n", .want = "4" },
        .{ .name = "bash rejects a word after a trailing newline in the shell level", .incoming = "5", .fragment = "SHLVL=$'5\\nx'\n", .want = "0" },
    };
    for (rows, 0..) |row, index| {
        const want = if (newer) (row.want53 orelse row.want) else row.want;
        const fragment = try std.fmt.allocPrint(a, "{s}/fragment-{d}.sh", .{ base, index });
        try writeFile(io, fragment, row.fragment);
        var env: std.process.Environ.Map = .init(a);
        try env.put("PATH", "/usr/bin:/bin");
        if (row.incoming) |value| try env.put("SHLVL", value);
        const ran = try std.process.run(a, io, .{
            .argv = &.{ "bash", "--noprofile", "--norc", "--", apply, fragment },
            .cwd = .{ .path = base },
            .environ_map = &env,
            .stdout_limit = .limited(1 << 20),
            .stderr_limit = .limited(1 << 16),
        });
        const got = envValue(ran.stdout, "SHLVL") orelse "";
        const ok = ran.term == .exited and ran.term.exited == 0 and std.mem.eql(u8, got, want);
        const detail = try std.fmt.allocPrint(a, "got {s}", .{got});
        expect(count, failures, row.name, ok, detail);
    }

    const link = try std.fmt.allocPrint(a, "{s}/link", .{base});
    const base_z = try a.dupeSentinel(u8, base, 0);
    const link_z = try a.dupeSentinel(u8, link, 0);
    if (linux.errno(linux.symlink(base_z, link_z)) != .SUCCESS) return error.Symlink;
    const empty = try std.fmt.allocPrint(a, "{s}/empty.sh", .{base});
    try writeFile(io, empty, "true\n");
    const logical = try bashPwd(a, io, apply, empty, base, link);
    expect(count, failures, "bash keeps a logical PWD", std.mem.eql(u8, logical, link), logical);
    const dotted = try std.fmt.allocPrint(a, "{s}/./", .{base});
    const dotted_got = try bashPwd(a, io, apply, empty, base, dotted);
    expect(count, failures, "bash keeps a PWD with /./", std.mem.eql(u8, dotted_got, dotted), dotted_got);
    const relative = try bashPwd(a, io, apply, empty, base, "relative");
    expect(count, failures, "bash replaces a relative PWD", std.mem.eql(u8, relative, base), relative);
}

/// Whether the `bash` this harness runs is 5.3 or later.
/// Bash 5.3 `valid_number` skips any trailing space after the digits.
/// Bash 5.2 `legal_number` skips only trailing space and tab.
fn bashSkipsAnySpace(a: Allocator, io: std.Io, cwd: []const u8) !bool {
    var env: std.process.Environ.Map = .init(a);
    try env.put("PATH", "/usr/bin:/bin");
    const ran = try std.process.run(a, io, .{
        .argv = &.{ "bash", "--noprofile", "--norc", "-c", "echo \"${BASH_VERSINFO[0]} ${BASH_VERSINFO[1]}\"" },
        .cwd = .{ .path = cwd },
        .environ_map = &env,
        .stdout_limit = .limited(1 << 10),
        .stderr_limit = .limited(1 << 16),
    });
    if (ran.term != .exited or ran.term.exited != 0) return error.BashVersion;
    var parts = std.mem.tokenizeAny(u8, ran.stdout, " \n");
    const major = try std.fmt.parseInt(u32, parts.next() orelse return error.BashVersion, 10);
    const minor = try std.fmt.parseInt(u32, parts.next() orelse return error.BashVersion, 10);
    return major > 5 or (major == 5 and minor >= 3);
}

fn bashPwd(a: Allocator, io: std.Io, apply: []const u8, fragment: []const u8, cwd: []const u8, pwd: []const u8) ![]const u8 {
    var env: std.process.Environ.Map = .init(a);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("SHLVL", "5");
    try env.put("PWD", pwd);
    const ran = try std.process.run(a, io, .{
        .argv = &.{ "bash", "--noprofile", "--norc", "--", apply, fragment },
        .cwd = .{ .path = cwd },
        .environ_map = &env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    });
    if (ran.term != .exited or ran.term.exited != 0) return "bash failed";
    return envValue(ran.stdout, "PWD") orelse "";
}

fn lmodBook(a: Allocator, io: std.Io, base: []const u8, lmod: []const u8, count: *u32, failures: *u32) !void {
    const prefix = try std.fmt.allocPrint(a, "{s}/prefix", .{base});
    const init_dir = try std.fmt.allocPrint(a, "{s}/init", .{prefix});
    const soft = try std.fmt.allocPrint(a, "{s}/software/linux/x86_64/amd/zen2/software", .{prefix});
    const moddir = try std.fmt.allocPrint(a, "{s}/modules", .{base});
    const extend_dir = try std.fmt.allocPrint(a, "{s}/EESSI-extend", .{moddir});
    try std.Io.Dir.cwd().createDirPath(io, init_dir);
    try std.Io.Dir.cwd().createDirPath(io, soft);
    try std.Io.Dir.cwd().createDirPath(io, extend_dir);
    const script = try std.fmt.allocPrint(a, "{s}/eessi_archdetect.sh", .{init_dir});
    try writeFile(io, script, "#!/bin/bash\nif [ \"$2\" = cpupath ]; then echo x86_64/amd/zen2; fi\n");
    const script_z = try a.dupeSentinel(u8, script, 0);
    if (linux.errno(linux.chmod(script_z, 0o644)) != .SUCCESS) return error.Chmod;
    var env: std.process.Environ.Map = .init(a);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("EESSI_PREFIX", prefix);
    try env.put("EESSI_OS_TYPE", "linux");
    try env.put("EESSI_INIT_PREFIX", init_dir);
    const loaded = try std.process.run(a, io, .{
        .argv = &.{ lmod, "python", "load", "EESSI/2025.06" },
        .environ_map = &env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    });
    const reload_ok = loaded.term == .exited and loaded.term.exited == 0 and std.mem.indexOf(u8, loaded.stdout, "x86_64/amd/zen2") != null and std.mem.indexOf(u8, loaded.stderr, "Software directory check failed") == null;
    expect(count, failures, "a non-executable archdetect is handed to bash by the Lmod double", reload_ok, loaded.stderr);

    const module = try std.fmt.allocPrint(a, "{s}/2025.06-easybuild.lua", .{extend_dir});
    var body: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    while (n < 17) : (n += 1) {
        const line = try std.fmt.allocPrint(a, "prepend_path(\"MODULEPATH\", \"{s}/p{d}\")\n", .{ base, n });
        try body.appendSlice(a, line);
    }
    try writeFile(io, module, body.items);
    try env.put("LOADEDMODULES", "EESSI/2025.06");
    try env.put("EESSI_SOFTWARE_SUBDIR", "x86_64/amd/zen2");
    try env.put("MODULEPATH", moddir);
    const extend = try std.process.run(a, io, .{
        .argv = &.{ lmod, "python", "load", "EESSI-extend/2025.06-easybuild" },
        .environ_map = &env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    });
    const named = std.mem.indexOf(u8, extend.stdout, "EBROOTEESSIEXTEND") != null and std.mem.indexOf(u8, extend.stdout, "EBROOTEESSI_EXTEND") == null;
    var paths = true;
    n = 0;
    while (n < 17) : (n += 1) {
        const entry = try std.fmt.allocPrint(a, "{s}/p{d}", .{ base, n });
        if (std.mem.indexOf(u8, extend.stdout, entry) == null) paths = false;
    }
    const extend_ok = extend.term == .exited and extend.term.exited == 0 and named and paths;
    expect(count, failures, "EESSI-extend publishes EBROOTEESSIEXTEND and every MODULEPATH prepend", extend_ok, extend.stdout);
}

fn writeFile(io: std.Io, path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

fn envValue(blob: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, blob, 0);
    while (it.next()) |part| {
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        if (std.mem.eql(u8, part[0..eq], name)) return part[eq + 1 ..];
    }
    return null;
}
