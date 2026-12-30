//! Independent checks of applyLmod in zig/guard.zig.
//! argv: pwd-named GUARD LMOD

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

const set_pwd = "/set-eessi-arch-guard";

const Ran = struct {
    code: u8,
    stdout: []const u8,
    stderr: []const u8,
};

const Posix = enum { off, correct, pedantic };
const Touch = enum { set, clear, keep };

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) {
        std.debug.print("usage: pwd-named GUARD LMOD\n", .{});
        return 2;
    }
    var cwd_buf: [4096]u8 = undefined;
    const got = linux.getcwd(&cwd_buf, cwd_buf.len);
    if (linux.errno(got) != .SUCCESS) return error.Getcwd;
    const cwd = try a.dupe(u8, std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&cwd_buf)), 0));
    const base = try std.fmt.allocPrint(a, "/tmp/eag-pwd.{d}", .{linux.getpid()});
    try std.Io.Dir.cwd().createDirPath(init.io, base);
    chmod(a, base, 0o700);
    const link = try std.fmt.allocPrint(a, "{s}/link", .{base});
    const cwd_z = try a.dupeSentinel(u8, cwd, 0);
    const link_z = try a.dupeSentinel(u8, link, 0);
    if (linux.errno(linux.symlink(cwd_z.ptr, link_z.ptr)) != .SUCCESS) return error.Symlink;
    const lmod = try installLmod(a, init.io, base, args[2]);
    const prefix = try std.fmt.allocPrint(a, "{s}/prefix", .{base});
    const soft = try std.fmt.allocPrint(a, "{s}/software/linux/x86_64/amd/zen2/software", .{prefix});
    try std.Io.Dir.cwd().createDirPath(init.io, soft);

    var failures: u32 = 0;
    var count: u32 = 0;
    try bashBook(a, init.io, base, cwd, link, &count, &failures);
    try helperBook(a, args[1], lmod, prefix, base, cwd, link, &count, &failures);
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

fn bashBook(a: Allocator, io: std.Io, base: []const u8, cwd: []const u8, link: []const u8, count: *u32, failures: *u32) !void {
    const apply = try std.fmt.allocPrint(a, "{s}/apply.sh", .{base});
    const empty = try std.fmt.allocPrint(a, "{s}/empty.sh", .{base});
    try writeFile(io, apply, "source \"$1\" >/dev/null || exit 4\nexec env -0\n");
    try writeFile(io, empty, "true\n");
    const slash = try std.fmt.allocPrint(a, "{s}/", .{cwd});
    const dotted = try std.fmt.allocPrint(a, "{s}/./", .{cwd});
    const link_slash = try std.fmt.allocPrint(a, "{s}/", .{link});

    try expectBash(a, io, apply, empty, cwd, slash, .off, slash, "bash keeps a trailing slash without POSIX mode", count, failures);
    try expectBash(a, io, apply, empty, cwd, dotted, .off, dotted, "bash keeps /./ without POSIX mode", count, failures);
    try expectBash(a, io, apply, empty, cwd, link_slash, .off, link_slash, "bash keeps a symlink trailing slash without POSIX mode", count, failures);
    try expectBash(a, io, apply, empty, cwd, slash, .correct, cwd, "bash in POSIX mode drops a trailing slash from PWD", count, failures);
    try expectBash(a, io, apply, empty, cwd, dotted, .correct, cwd, "bash in POSIX mode drops /./ from PWD", count, failures);
    try expectBash(a, io, apply, empty, cwd, link_slash, .correct, link, "bash in POSIX mode drops a trailing slash from a symlink PWD", count, failures);
    try expectBash(a, io, apply, empty, cwd, slash, .pedantic, cwd, "bash with POSIX_PEDANTIC drops a trailing slash from PWD", count, failures);
    try expectBash(a, io, apply, empty, cwd, dotted, .pedantic, cwd, "bash with POSIX_PEDANTIC drops /./ from PWD", count, failures);
}

fn expectBash(
    a: Allocator,
    io: std.Io,
    apply: []const u8,
    fragment: []const u8,
    cwd: []const u8,
    pwd: []const u8,
    posix: Posix,
    want: []const u8,
    name: []const u8,
    count: *u32,
    failures: *u32,
) !void {
    var env: std.process.Environ.Map = .init(a);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("SHLVL", "5");
    try env.put("PWD", pwd);
    switch (posix) {
        .off => {},
        .correct => try env.put("POSIXLY_CORRECT", "1"),
        .pedantic => try env.put("POSIX_PEDANTIC", "1"),
    }
    const ran = try std.process.run(a, io, .{
        .argv = &.{ "bash", "--noprofile", "--norc", "--", apply, fragment },
        .cwd = .{ .path = cwd },
        .environ_map = &env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    });
    const got = envValue(ran.stdout, "PWD") orelse "";
    const ok = ran.term == .exited and ran.term.exited == 0 and std.mem.eql(u8, got, want);
    const detail = try std.fmt.allocPrint(a, "got {s}", .{got});
    expect(count, failures, name, ok, detail);
}

fn helperBook(
    a: Allocator,
    guard: []const u8,
    lmod: []const u8,
    prefix: []const u8,
    home: []const u8,
    cwd: []const u8,
    link: []const u8,
    count: *u32,
    failures: *u32,
) !void {
    const slash = try std.fmt.allocPrint(a, "{s}/", .{cwd});
    const dotted = try std.fmt.allocPrint(a, "{s}/./", .{cwd});
    const link_slash = try std.fmt.allocPrint(a, "{s}/", .{link});
    const foreign = "/tmp/not-a-workdir-eessi";
    const named = [_]struct { old: []const u8, set: []const u8, clear: []const u8 }{
        .{ .old = slash, .set = "a set PWD stays when the old PWD has a trailing slash", .clear = "a cleared PWD is absent when the old PWD has a trailing slash" },
        .{ .old = dotted, .set = "a set PWD stays when the old PWD has /./", .clear = "a cleared PWD is absent when the old PWD has /./" },
        .{ .old = link, .set = "a set PWD stays when the old PWD is a symlink", .clear = "a cleared PWD is absent when the old PWD is a symlink" },
    };
    for (named) |row| {
        try expectHelper(a, guard, lmod, prefix, home, row.old, .set, .off, set_pwd, row.set, count, failures);
        try expectHelper(a, guard, lmod, prefix, home, row.old, .clear, .off, null, row.clear, count, failures);
    }
    try expectHelper(a, guard, lmod, prefix, home, foreign, .set, .off, set_pwd, "a set PWD stays when the old PWD does not name the working directory", count, failures);
    try expectHelper(a, guard, lmod, prefix, home, foreign, .clear, .off, null, "a cleared PWD is absent when the old PWD does not name the working directory", count, failures);
    try expectHelper(a, guard, lmod, prefix, home, slash, .keep, .correct, slash, "the helper keeps a trailing slash when POSIXLY_CORRECT is set", count, failures);
    try expectHelper(a, guard, lmod, prefix, home, dotted, .keep, .correct, dotted, "the helper keeps /./ when POSIXLY_CORRECT is set", count, failures);
    try expectHelper(a, guard, lmod, prefix, home, link_slash, .keep, .correct, link_slash, "the helper keeps a symlink trailing slash when POSIXLY_CORRECT is set", count, failures);
    try expectHelper(a, guard, lmod, prefix, home, slash, .keep, .pedantic, slash, "the helper keeps a trailing slash when POSIX_PEDANTIC is set", count, failures);
    try expectHelper(a, guard, lmod, prefix, home, dotted, .keep, .pedantic, dotted, "the helper keeps /./ when POSIX_PEDANTIC is set", count, failures);
}

fn expectHelper(
    a: Allocator,
    guard: []const u8,
    lmod: []const u8,
    prefix: []const u8,
    home: []const u8,
    old: []const u8,
    touch: Touch,
    posix: Posix,
    want: ?[]const u8,
    name: []const u8,
    count: *u32,
    failures: *u32,
) !void {
    var env: std.process.Environ.Map = .init(a);
    try env.put("PATH", "/usr/bin:/bin");
    try env.put("HOME", home);
    try env.put("TMPDIR", home);
    try env.put("USER", "tester");
    try env.put("LANG", "C");
    try env.put("LC_ALL", "C");
    try env.put("EESSI_PREFIX", prefix);
    try env.put("EESSI_OS_TYPE", "linux");
    try env.put("EESSI_VERSION", "2025.06");
    try env.put("EESSI_SOFTWARE_SUBDIR_OVERRIDE", "x86_64/amd/zen2");
    try env.put("LOADEDMODULES", "EESSI/2025.06");
    try env.put("PWD", old);
    switch (posix) {
        .off => {},
        .correct => try env.put("POSIXLY_CORRECT", "1"),
        .pedantic => try env.put("POSIX_PEDANTIC", "1"),
    }
    switch (touch) {
        .set => try env.put("EESSI_TEST_LMOD_SET", "PWD=" ++ set_pwd),
        .clear => try env.put("EESSI_TEST_LMOD_UNSET", "PWD"),
        .keep => {},
    }
    const request = try restoreRequest(a, &env, lmod);
    const ran = try run(a, &.{ guard, "--restore" }, &env, request);
    const ok_reply = ran.code == 0 and std.mem.indexOf(u8, ran.stdout, "\"ok\": true") != null;
    const ok = if (want) |value| blk: {
        const quoted = try std.fmt.allocPrint(a, "\"PWD\": \"{s}\"", .{value});
        break :blk ok_reply and std.mem.indexOf(u8, ran.stdout, quoted) != null;
    } else ok_reply and std.mem.indexOf(u8, ran.stdout, "\"PWD\": ") == null;
    const detail = try std.fmt.allocPrint(a, "code {d} stdout {s} stderr {s}", .{ ran.code, ran.stdout, ran.stderr });
    expect(count, failures, name, ok, detail);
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
            else => try out.append(a, ch),
        }
    }
    try out.append(a, '"');
}

fn installLmod(a: Allocator, io: std.Io, base: []const u8, src: []const u8) ![]const u8 {
    const bindir = try std.fmt.allocPrint(a, "{s}/bin", .{base});
    try std.Io.Dir.cwd().createDirPath(io, bindir);
    const dst = try std.fmt.allocPrint(a, "{s}/lmod", .{bindir});
    const body = try std.Io.Dir.cwd().readFileAlloc(io, src, a, .limited(64 << 20));
    try writeFile(io, dst, body);
    chmod(a, dst, 0o755);
    return dst;
}

fn writeFile(io: std.Io, path: []const u8, data: []const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
}

fn chmod(a: Allocator, path: []const u8, mode: u32) void {
    const z = a.dupeSentinel(u8, path, 0) catch return;
    _ = linux.chmod(z.ptr, @intCast(mode));
}

fn envValue(blob: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, blob, 0);
    while (it.next()) |part| {
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        if (std.mem.eql(u8, part[0..eq], name)) return part[eq + 1 ..];
    }
    return null;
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
