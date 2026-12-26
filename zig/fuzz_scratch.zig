//! The scratch tree of the fuzz tests and the gate that keeps every fuzz
//! open inside it.
const std = @import("std");
const linux = std.os.linux;
const common = @import("zig_common");
const scratch_test = @import("scratch_test.zig");
const corpus = @import("fuzz_corpus.zig");
const sys = common.sys;
const fsx = common.fsx;

const Allocator = std.mem.Allocator;

var serial: std.atomic.Value(u32) = .init(0);

/// One scratch tree under the unit-test scratch root.
pub const Scratch = struct {
    gpa: Allocator,
    root: []u8,
    fd: sys.fd_t,

    /// Create a scratch tree.
    pub fn init(gpa: Allocator, tag: []const u8) !Scratch {
        var base_buf: [sys.path_max]u8 = undefined;
        const base = try scratch_test.root(&base_buf);
        const n = serial.fetchAdd(1, .monotonic);
        const dir = try std.fmt.allocPrint(gpa, "{s}/eag-fuzz-{s}-{d}-{d}", .{ base, tag, linux.getpid(), n });
        defer gpa.free(dir);
        fsx.deleteTree(gpa, fsx.cwd, dir) catch {};
        var zb: [sys.path_max:0]u8 = undefined;
        _ = try sys.call(linux.mkdirat, .{ fsx.cwd, (try sys.z(&zb, dir)).ptr, @as(linux.mode_t, 0o700) });
        errdefer fsx.deleteTree(gpa, fsx.cwd, dir) catch {};
        const fd = try fsx.openDir(fsx.cwd, dir, false);
        errdefer sys.close(fd);
        var real_buf: [sys.path_max]u8 = undefined;
        const root = try gpa.dupe(u8, try fsx.realpathFd(fd, &real_buf));
        return .{ .gpa = gpa, .root = root, .fd = fd };
    }

    /// Remove the scratch tree and close its descriptor.
    pub fn deinit(s: Scratch) void {
        fsx.deleteTree(s.gpa, fsx.cwd, s.root) catch {};
        sys.close(s.fd);
        s.gpa.free(s.root);
    }

    /// The absolute path of `name` in the scratch tree.
    /// error.OutsideScratch when staysInside refuses `name`.
    pub fn path(s: Scratch, arena: Allocator, name: []const u8) ![]u8 {
        if (!staysInside(s.fd, name)) return error.OutsideScratch;
        return std.fmt.allocPrint(arena, "{s}/{s}", .{ s.root, name });
    }

    /// Create the directory `name` and its missing parents.
    pub fn mkdir(s: Scratch, name: []const u8) !void {
        if (!staysInside(s.fd, name)) return error.OutsideScratch;
        var buf: [sys.path_max:0]u8 = undefined;
        var i: usize = 1;
        while (i <= name.len) : (i += 1) {
            if (i != name.len and name[i] != '/') continue;
            _ = linux.mkdirat(s.fd, (try sys.z(&buf, name[0..i])).ptr, 0o700);
        }
    }

    /// Replace the scratch file `name` with `bytes`, creating its parents.
    pub fn write(s: Scratch, name: []const u8, bytes: []const u8) !void {
        if (!staysInside(s.fd, name)) return error.OutsideScratch;
        if (std.mem.lastIndexOfScalar(u8, name, '/')) |slash| try s.mkdir(name[0..slash]);
        const fd = try sys.openat(s.fd, name, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .NOFOLLOW = true }, 0o600);
        defer sys.close(fd);
        try sys.writeAll(fd, bytes);
    }

    /// Remove the scratch file `name` when it exists.
    pub fn remove(s: Scratch, name: []const u8) !void {
        if (!staysInside(s.fd, name)) return error.OutsideScratch;
        var buf: [sys.path_max:0]u8 = undefined;
        _ = linux.unlinkat(s.fd, (try sys.z(&buf, name)).ptr, 0);
    }
};

/// True when `rel`, opened against the scratch directory `dir`, stays in
/// that directory.
/// A NUL byte, an absolute path, a `..` that leaves `dir`, and a symbolic
/// link on the way are refused.
pub fn staysInside(dir: sys.fd_t, rel: []const u8) bool {
    if (std.mem.indexOfScalar(u8, rel, 0) != null) return false;
    if (rel.len > 0 and rel[0] == '/') return false;
    if (rel.len >= sys.path_max) return false;
    var parts: [sys.path_max / 2 + 1][]const u8 = undefined;
    var depth: usize = 0;
    var prefix: [sys.path_max]u8 = undefined;
    var missing = false;
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (depth == 0) return false;
            depth -= 1;
            missing = false;
            continue;
        }
        if (depth == parts.len) return false;
        parts[depth] = part;
        depth += 1;
        if (missing) continue;
        var len: usize = 0;
        for (parts[0..depth], 0..) |p, i| {
            if (i > 0) {
                prefix[len] = '/';
                len += 1;
            }
            @memcpy(prefix[len..][0..p.len], p);
            len += p.len;
        }
        const st = fsx.statAt(dir, prefix[0..len], false) catch |err| switch (err) {
            error.NotFound => {
                missing = true;
                continue;
            },
            else => return false,
        };
        if (st.isLink()) return false;
    }
    return true;
}

test "staysInside refuses a NUL, an absolute path, a climb and a symbolic link" {
    try corpus.skipWhenFuzzing();
    const s = try Scratch.init(std.testing.allocator, "gate");
    defer s.deinit();
    try s.write("d/input", "x");
    try std.testing.expect(staysInside(s.fd, "d/input"));
    try std.testing.expect(staysInside(s.fd, "d/../d/input"));
    try std.testing.expect(!staysInside(s.fd, "../outside"));
    try std.testing.expect(!staysInside(s.fd, "/etc/passwd"));
    try std.testing.expect(!staysInside(s.fd, "d/input\x00"));
    var ztarget: [sys.path_max:0]u8 = undefined;
    var zlink: [sys.path_max:0]u8 = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat((try sys.z(&ztarget, "../outside")).ptr, s.fd, (try sys.z(&zlink, "leave")).ptr)));
    try std.testing.expect(!staysInside(s.fd, "leave"));
    try std.testing.expect(!staysInside(s.fd, "d/../leave"));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat((try sys.z(&ztarget, "..")).ptr, s.fd, (try sys.z(&zlink, "link")).ptr)));
    try std.testing.expect(!staysInside(s.fd, "link"));
    try std.testing.expect(!staysInside(s.fd, "link/input"));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat((try sys.z(&ztarget, "/")).ptr, s.fd, (try sys.z(&zlink, "out")).ptr)));
    try std.testing.expect(!staysInside(s.fd, "out"));
    try std.testing.expectError(error.OutsideScratch, s.path(std.testing.allocator, "out"));
    try std.testing.expectError(error.OutsideScratch, s.path(std.testing.allocator, "../outside"));
}
