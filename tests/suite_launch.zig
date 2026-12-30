//! Start the Python unittest suite against the eessi-arch-guard binary.
//! argv: suite-launch GUARD ARCHDETECT NVIDIA_SMI LMOD
//! The Zig doubles are copied to the paths the Python suite copies.

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

pub fn main(init: std.process.Init) !u8 {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 5) {
        std.debug.print("usage: suite-launch GUARD ARCHDETECT NVIDIA_SMI LMOD\n", .{});
        return 2;
    }
    const io = init.io;
    try std.Io.Dir.cwd().createDirPath(io, "tests/stubs");
    try copyExecutable(a, io, args[2], "tests/stubs/eessi_archdetect.sh");
    try copyExecutable(a, io, args[3], "tests/stubs/nvidia-smi");
    try copyExecutable(a, io, args[4], "tests/fake_lmod");
    try init.environ_map.put("TOOL_BIN", args[1]);
    const bin_dir = std.fs.path.dirname(args[1]) orelse ".";
    const native = try std.fs.path.join(a, &.{ bin_dir, "native-cases" });
    const native_z = try a.dupeSentinel(u8, native, 0);
    if (linux.errno(linux.access(native_z.ptr, linux.X_OK)) == .SUCCESS) {
        const cases = std.process.run(a, io, .{
            .argv = &.{ native, args[1], args[2], args[3], args[4] },
            .environ_map = init.environ_map,
            .stdout_limit = .limited(1 << 20),
            .stderr_limit = .limited(1 << 20),
        }) catch |err| {
            std.debug.print("could not run native-cases: {s}\n", .{@errorName(err)});
            return 1;
        };
        _ = writeFd(1, cases.stdout);
        _ = writeFd(2, cases.stderr);
        if (cases.term != .exited or cases.term.exited != 0) return 1;
    }
    const python = if (executable(a, "python3", init.environ_map.get("PATH") orelse "/usr/bin:/bin")) "python3" else "python";
    const ran = std.process.run(a, io, .{
        .argv = &.{ python, "-m", "unittest", "discover", "-s", "tests", "-v" },
        .environ_map = init.environ_map,
        .stdout_limit = .limited(64 << 20),
        .stderr_limit = .limited(64 << 20),
    }) catch |err| {
        std.debug.print("could not run python3: {s}\n", .{@errorName(err)});
        return 1;
    };
    _ = writeFd(1, ran.stdout);
    _ = writeFd(2, ran.stderr);
    return switch (ran.term) {
        .exited => |code| code,
        else => 1,
    };
}

fn copyExecutable(a: Allocator, io: std.Io, src: []const u8, dst: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    const body = try cwd.readFileAlloc(io, src, a, .limited(64 << 20));
    const zdst = try a.dupeSentinel(u8, dst, 0);
    _ = linux.unlink(zdst.ptr);
    try cwd.writeFile(io, .{ .sub_path = dst, .data = body });
    _ = linux.chmod(zdst.ptr, 0o755);
}

fn writeFd(fd: i32, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = linux.write(fd, bytes[off..].ptr, bytes.len - off);
        switch (linux.errno(n)) {
            .SUCCESS => off += n,
            .INTR => continue,
            else => return false,
        }
    }
    return true;
}

fn executable(a: Allocator, name: []const u8, path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        const joined = std.fmt.allocPrint(a, "{s}/{s}", .{ if (dir.len == 0) "." else dir, name }) catch return false;
        const z = a.dupeSentinel(u8, joined, 0) catch return false;
        if (linux.errno(linux.access(z.ptr, linux.X_OK)) == .SUCCESS) return true;
    }
    return false;
}
