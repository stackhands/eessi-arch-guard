//! Seed inputs for the fuzz tests, written in this file as string and byte
//! literals, and the check that keeps binary files out of `zig/fuzz_corpus/`.
//! Each seed is framed the way `std.testing.Smith` reads a corpus entry.
//! A `Smith.slice` is a little-endian `u32` length followed by the bytes.
//! A typed `Smith.value` is a little-endian `u64`.
//! A `Smith.eos` is one byte, zero to continue.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Smith = std.testing.Smith;

/// One named seed input, framed as a corpus entry.
pub const Seed = struct {
    /// The corpus file name.
    name: []const u8,
    /// The framed bytes.
    bytes: []const u8,
};

/// One value a fuzz test draws from `std.testing.Smith`.
pub const Draw = union(enum) {
    /// `Smith.eos`: true ends the sequence.
    eos: bool,
    /// `Smith.value`, `Smith.valueRangeAtMost` or `Smith.index`.
    int: u64,
    /// `Smith.slice`.
    slice: []const u8,
};

/// Every named seed in bytewise name order.
/// Each name is the name of the corpus file the bytes came from.
pub const seeds = [_]Seed{
    .{
        .name = "args-help.bin",
        .bytes = draws(&.{
            .{ .eos = false },
            .{ .int = 5 },
            .{ .slice = "" },
            .{ .eos = false },
            .{ .int = 2 },
            .{ .slice = "-1" },
            .{ .eos = false },
            .{ .int = 6 },
            .{ .slice = "" },
            .{ .eos = true },
        }),
    },
    .{
        .name = "args-structured.bin",
        .bytes = draws(&.{
            .{ .eos = false },
            .{ .int = 0 },
            .{ .slice = "" },
            .{ .eos = false },
            .{ .int = 1 },
            .{ .slice = "" },
            .{ .eos = false },
            .{ .int = 2 },
            .{ .slice = "5" },
            .{ .eos = false },
            .{ .int = 3 },
            .{ .slice = "/bin/true" },
            .{ .eos = false },
            .{ .int = 4 },
            .{ .slice = "x" },
            .{ .eos = true },
        }),
    },
    .{
        .name = "args.bin",
        .bytes = literal("--shell\x00--timeout=5\x00--chain\x00/bin/true\x00--json"),
    },
    .{
        .name = "cgroup-climb-ops.bin",
        .bytes = draws(&.{
            .{ .eos = false },
            .{ .int = 3 },
            .{ .int = 9 },
            .{ .eos = false },
            .{ .int = 0 },
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 5 },
            .{ .int = 4 },
            .{ .eos = false },
            .{ .int = 6 },
            .{ .int = 0 },
            .{ .eos = true },
        }),
    },
    .{ .name = "cgroup-climb.txt", .bytes = literal("0::/../outside\n") },
    .{
        .name = "cgroup-ops.bin",
        .bytes = draws(&.{
            .{ .eos = false },
            .{ .int = 0 },
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 1 },
            .{ .int = 2 },
            .{ .eos = false },
            .{ .int = 4 },
            .{ .int = 3 },
            .{ .eos = false },
            .{ .int = 5 },
            .{ .int = 0 },
            .{ .eos = false },
            .{ .int = 6 },
            .{ .int = 1 },
            .{ .eos = true },
        }),
    },
    .{ .name = "cgroup-v2.txt", .bytes = literal("0::/system.slice/job\n") },
    .{
        .name = "config-bad-utf8.bin",
        .bytes = literal("k\xff = v\n" ++
            "ok = \xfe\n" ++
            "[[env]]\n" ++
            "set.Z = \xff\n"),
    },
    .{
        .name = "config-crlf.txt",
        .bytes = literal("a = 1\r\n" ++
            "b = 2\rc = 3\n" ++
            "[[env]]\r\n" ++
            "set.X = y\r\n"),
    },
    .{
        .name = "config-env.txt",
        .bytes = literal("[[env]]\n" ++
            "target = x86_64/amd/*\n" ++
            "accel = none\n" ++
            "set.OMP_NUM_THREADS = \"4\"\n" ++
            "unset = FOO, BAR\n" ++
            "unset.BAZ = true\n" ++
            "[[env]]\n" ++
            "set.Q = 2\n"),
    },
    .{
        .name = "config-ops.bin",
        .bytes = draws(&.{
            .{ .eos = false },
            .{ .int = 0 },
            .{ .slice = "timeout" },
            .{ .slice = "9" },
            .{ .int = 0 },
            .{ .eos = false },
            .{ .int = 1 },
            .{ .slice = "" },
            .{ .slice = "" },
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 2 },
            .{ .slice = "" },
            .{ .slice = "" },
            .{ .int = 0 },
            .{ .eos = false },
            .{ .int = 3 },
            .{ .slice = "A" },
            .{ .slice = "1" },
            .{ .int = 2 },
            .{ .eos = false },
            .{ .int = 4 },
            .{ .slice = "B" },
            .{ .slice = "" },
            .{ .int = 0 },
            .{ .eos = true },
        }),
    },
    .{
        .name = "config-site.txt",
        .bytes = literal("# site\n" ++
            "timeout = 20\n" ++
            "syslog = udp://log:514\n" ++
            "[[env]]\n" ++
            "set.A = 1\n"),
    },
    .{
        .name = "cpu-host-structured.bin",
        .bytes = draws(&.{
            .{ .int = 2 },
            .{ .eos = false },
            .{ .int = 2 },
            .{ .int = 4 },
            .{ .eos = true },
        }),
    },
    .{ .name = "cpu-hostlist.txt", .bytes = literal("cpu[0-2,5]") },
    .{ .name = "cpu-list.txt", .bytes = literal("0-3,8, 10-11") },
    .{
        .name = "cpu-mask-clipped.bin",
        .bytes = draws(&.{
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 332 },
            .{ .int = 2232 },
            .{ .eos = false },
            .{ .int = 4127 },
            .{ .int = 1551 },
            .{ .eos = false },
            .{ .int = 1919 },
            .{ .int = 3433 },
            .{ .eos = true },
        }),
    },
    .{
        .name = "cpu-mask-later.bin",
        .bytes = draws(&.{
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 4199 },
            .{ .int = 4200 },
            .{ .eos = true },
        }),
    },
    .{
        .name = "cpu-mask-past.bin",
        .bytes = draws(&.{
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 4128 },
            .{ .int = 3 },
            .{ .eos = false },
            .{ .int = 2590 },
            .{ .int = 8 },
            .{ .eos = true },
        }),
    },
    .{
        .name = "cpu-mask-structured.bin",
        .bytes = draws(&.{
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 1 },
            .{ .int = 1 },
            .{ .eos = false },
            .{ .int = 63 },
            .{ .int = 64 },
            .{ .eos = true },
        }),
    },
    .{ .name = "cpu-mask.txt", .bytes = literal("0x_ff,0x1_0") },
    .{
        .name = "cpu-structured.bin",
        .bytes = draws(&.{
            .{ .int = 0 },
            .{ .eos = false },
            .{ .int = 0 },
            .{ .int = 3 },
            .{ .eos = false },
            .{ .int = 8 },
            .{ .int = 8 },
            .{ .eos = true },
        }),
    },
    .{ .name = "cpuinfo-long-s.txt", .bytes = literal("flag\xc5\xbf : avx2 sse\nFLAGS\t: avx2\n") },
    .{
        .name = "cpuinfo.txt",
        .bytes = literal("processor : 0\n" ++
            "flags : fpu avx2 waitpkg\n" ++
            "\n" ++
            "processor : 1\n" ++
            "flags : fpu avx2\n"),
    },
    .{ .name = "empty.bin", .bytes = literal("") },
    .{
        .name = "env-ops.bin",
        .bytes = draws(&.{
            .{ .eos = false },
            .{ .int = 0 },
            .{ .slice = "A" },
            .{ .slice = "1" },
            .{ .eos = false },
            .{ .int = 0 },
            .{ .slice = "A" },
            .{ .slice = "2" },
            .{ .eos = false },
            .{ .int = 1 },
            .{ .slice = "B" },
            .{ .slice = "" },
            .{ .eos = false },
            .{ .int = 2 },
            .{ .slice = "C" },
            .{ .slice = "3" },
            .{ .eos = true },
        }),
    },
    .{
        .name = "envp.bin",
        .bytes = literal("PATH=/bin\x00PATH=/usr/bin\x00HOME=/h\x00NOEQ\x00=empty\x00"),
    },
    .{
        .name = "json-escapes.txt",
        .bytes = literal("{\"q\": \"a\\\"b\\\\\", \"c\": {\"d\": null}}"),
    },
    .{
        .name = "json-pretty.txt",
        .bytes = literal("{\n" ++
            "  \"a\": [1, 2],\n" ++
            "  \"b\": \"x, y: z\"\n" ++
            "}\n"),
    },
    .{
        .name = "lines.bin",
        .bytes = literal("a\r\n" ++
            "b\rc\x0bd\x0ce\x1cf\x1dg\x1eh\xc2\x85i\xe2\x80\xa8j\xe2\x80\xa9k\xff\n"),
    },
    .{ .name = "lower-kelvin.txt", .bytes = literal("\xe2\x84\xaaEY \xc4\xb0") },
    .{ .name = "lower-sigma.txt", .bytes = literal("\xce\x91\xce\xa3 \xce\xa3\xce\x91") },
    .{ .name = "pen.txt", .bytes = literal(" 0032473 ") },
    .{
        .name = "syslog-bracket.bin",
        .bytes = literal(&[_]u8{
            0x75, 0x64, 0x70, 0x3a, 0x2f, 0x2f, 0x6c, 0x6f, 0x67, 0x2e, 0x65, 0x78,
            0x61, 0x6d, 0x70, 0x6c, 0x65, 0x3a, 0x30, 0x35, 0x31, 0x34, 0xc3, 0x7a,
            0xcf, 0xf2, 0x28, 0xf9, 0x69, 0xdd, 0xc6, 0x27, 0x86, 0x79, 0xf1, 0xa5,
            0xd1, 0x86, 0x18, 0xa3, 0x2e, 0x21, 0x69, 0x3e, 0xed, 0x4b, 0x85, 0x96,
            0x85, 0x5d, 0x51, 0x35, 0x6d, 0x21, 0x8f, 0xa5, 0xdf, 0x1f, 0xbf, 0xdd,
            0xdb, 0xc9, 0x4c, 0x57, 0xc3, 0xc1, 0x31, 0xcc, 0xac, 0xa7, 0x08, 0x66,
            0xa7, 0x2c, 0xc1, 0xb8, 0x2c, 0x9e, 0x23, 0xbb, 0xb0, 0xc5, 0x3a, 0x30,
            0x35, 0x31, 0x34, 0xc3, 0x7a, 0xcf, 0xf2, 0x28, 0xf9, 0x69, 0xdd, 0xc6,
            0x27, 0x86, 0x79, 0xf1, 0xa5, 0xd1, 0x86, 0x18, 0xa3, 0x2e, 0x21, 0x69,
            0x3e, 0xed, 0x4b, 0x85, 0x96, 0x85, 0x1f, 0x8a, 0x81, 0xfc, 0xfe, 0x85,
            0x6c, 0xb9, 0xd7, 0x3f, 0xce, 0xb5, 0x03, 0x7d, 0xb1, 0x2d, 0xd7, 0x6a,
            0xe2, 0x54, 0x46, 0x4a, 0x24, 0xc1, 0xb8, 0x2c, 0x9e, 0x23, 0xbb, 0xb0,
            0xc5, 0x64, 0x43, 0x2b, 0xe8, 0x0b, 0x60, 0x32, 0x65, 0xb9, 0xc2, 0x2a,
            0x73, 0x37, 0xf5, 0x06, 0x67, 0x9c, 0x32, 0xd4, 0x81, 0x37, 0x98, 0x6c,
            0x8b, 0xe0, 0x86, 0xbf, 0x1e, 0x6d, 0x7c, 0x92, 0xf0, 0x98, 0xa8, 0x73,
            0x35, 0xfb, 0x72, 0x12, 0xbc, 0xce, 0x5c, 0xfc, 0x21, 0xf1, 0xd6, 0x6b,
            0xf0, 0xf3, 0xd8, 0xcf, 0xee, 0xcd, 0x06, 0xe6, 0x82, 0xfe, 0xa0, 0xc3,
            0xcf, 0xdd, 0xdc, 0x29, 0xbf, 0x98, 0x73, 0xb6, 0x3c, 0x9a, 0xc6, 0xdc,
            0x2a, 0x28, 0x70, 0x3a, 0x2f, 0x2f, 0x6c, 0x6f, 0x67, 0x2e, 0x75, 0x64,
            0x70, 0x3a, 0x2f, 0x2f, 0x6c, 0x6f, 0x67, 0x2e, 0x65, 0x78, 0x61, 0x6d,
            0x70, 0x6c, 0x65, 0x3a, 0x30, 0x35,
        }),
    },
    .{ .name = "syslog-ipv6.txt", .bytes = literal("tcp://[::1]:514") },
    .{
        .name = "syslog-structured.bin",
        .bytes = draws(&.{
            .{ .int = 2 },
            .{ .slice = "::1" },
            .{ .int = 514 },
            .{ .int = 1 },
        }),
    },
    .{ .name = "syslog-udp.txt", .bytes = literal("udp://log.example:0514") },
    .{ .name = "syslog-unix.txt", .bytes = literal("journal+unix:///run/systemd/journal/socket") },
    .{ .name = "timeout-padded.txt", .bytes = literal("  1_000.5e-1\t") },
    .{ .name = "timeout-plain.txt", .bytes = literal("30") },
    .{
        .name = "timeout-structured.bin",
        .bytes = draws(&.{
            .{ .int = 12 },
            .{ .int = 5 },
            .{ .int = 1 },
            .{ .int = 0 },
        }),
    },
    .{ .name = "timeout-unicode.txt", .bytes = literal("\xd9\xa3\xd9\xa0") },
};

/// The framed corpus entry `name`.
/// The returned slice has a comptime-known length, so a caller can reject a bad frame while compiling.
pub inline fn seed(comptime name: []const u8) []const u8 {
    @setEvalBranchQuota(100_000);
    inline for (seeds) |s| {
        if (comptime std.mem.eql(u8, s.name, name)) return s.bytes;
    }
    @compileError("no fuzz seed named " ++ name);
}

/// One corpus entry framed from a literal in the source, as one `Smith.slice`.
pub fn literal(comptime bytes: []const u8) []const u8 {
    const framed = comptime framed: {
        var out: [4 + bytes.len]u8 = undefined;
        std.mem.writeInt(u32, out[0..4], @intCast(bytes.len), .little);
        @memcpy(out[4..], bytes);
        break :framed out;
    };
    return &framed;
}

/// One corpus entry framed from the values a structured fuzz test draws.
pub fn draws(comptime list: []const Draw) []const u8 {
    const framed = comptime framed: {
        @setEvalBranchQuota(100_000);
        var total: usize = 0;
        for (list) |d| total += switch (d) {
            .eos => 1,
            .int => 8,
            .slice => |s| 4 + s.len,
        };
        var out: [total]u8 = undefined;
        var at: usize = 0;
        for (list) |d| switch (d) {
            .eos => |end| {
                out[at] = @intFromBool(end);
                at += 1;
            },
            .int => |v| {
                std.mem.writeInt(u64, out[at..][0..8], v, .little);
                at += 8;
            },
            .slice => |s| {
                std.mem.writeInt(u32, out[at..][0..4], @intCast(s.len), .little);
                @memcpy(out[at + 4 ..][0..s.len], s);
                at += 4 + s.len;
            },
        };
        break :framed out;
    };
    return &framed;
}

/// The bytes after the little-endian `u32` length of one `Smith.slice`.
/// `seed` keeps that length comptime, so a bad frame is rejected
/// while the file is compiled.
pub fn payload(comptime name: []const u8) []const u8 {
    const file = seed(name);
    if (file.len < 4) @compileError("corpus entry " ++ name ++ " has no length frame");
    const n = std.mem.readInt(u32, file[0..4], .little);
    if (4 + n != file.len) @compileError("corpus entry " ++ name ++ " is not one framed slice");
    return file[4..];
}

/// The bytes of one framed slice, after checking that `Smith.slice` hands
/// all of them to a buffer of `limit` bytes.
/// A slice longer than its buffer reads as empty.
pub fn whole(entry: []const u8, limit: usize) ![]const u8 {
    if (entry.len < 4) return error.NoFrame;
    const n = std.mem.readInt(u32, entry[0..4], .little);
    if (n != entry.len - 4) return error.BadFrame;
    if (n > limit) return error.SliceTooLong;
    return entry[4..];
}

/// Run `testOne` on each entry and fail when it leaves bytes unread.
pub fn replay(entries: []const []const u8, comptime testOne: fn (void, *Smith) anyerror!void) !void {
    for (entries) |entry| {
        var smith: Smith = .{ .in = entry };
        try testOne({}, &smith);
        if (smith.in.?.len != 0) return error.UnreadSeedBytes;
    }
}

/// `replay` for a fuzz test that draws one slice into a buffer of `limit` bytes.
pub fn replaySlices(entries: []const []const u8, limit: usize, comptime testOne: fn (void, *Smith) anyerror!void) !void {
    for (entries) |entry| _ = try whole(entry, limit);
    try replay(entries, testOne);
}

/// The corpus entries that hold one framed slice.
pub const slice_seeds = [_][]const u8{
    "empty.bin",
    "args.bin",
    "timeout-plain.txt",
    "timeout-padded.txt",
    "timeout-unicode.txt",
    "config-site.txt",
    "config-env.txt",
    "config-crlf.txt",
    "config-bad-utf8.bin",
    "cpu-list.txt",
    "cpu-mask.txt",
    "cpu-hostlist.txt",
    "cpuinfo.txt",
    "cpuinfo-long-s.txt",
    "cgroup-v2.txt",
    "cgroup-climb.txt",
    "syslog-udp.txt",
    "syslog-ipv6.txt",
    "syslog-unix.txt",
    "syslog-bracket.bin",
    "pen.txt",
    "json-pretty.txt",
    "json-escapes.txt",
    "envp.bin",
    "lines.bin",
    "lower-sigma.txt",
    "lower-kelvin.txt",
};

/// Skip a unit check while the fuzz runner is driving the binary.
/// That runner panics if a test returns without calling `std.testing.fuzz`.
pub fn skipWhenFuzzing() error{SkipZigTest}!void {
    if (builtin.fuzz) return error.SkipZigTest;
}

test "every slice seed is framed with its length" {
    try skipWhenFuzzing();
    inline for (slice_seeds) |name| {
        const bytes = seed(name);
        try std.testing.expectEqual(@as(usize, std.mem.readInt(u32, bytes[0..4], .little)), payload(name).len);
    }
}

/// Why a corpus file is refused.
pub const FileError = error{ BinaryName, BinaryContent, NotRegularFile };

/// Whether `name` ends in `.bin` or `.gz`, in any letter case.
pub fn binaryName(name: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(name, ".bin") or std.ascii.endsWithIgnoreCase(name, ".gz");
}

/// Whether `bytes` is plain text: valid UTF-8 with no control character
/// other than tab, line feed and carriage return.
pub fn plainText(bytes: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(bytes)) return false;
    var i: usize = 0;
    while (i < bytes.len) {
        const c = bytes[i];
        if (c < 0x20 and c != '\t' and c != '\n' and c != '\r') return false;
        if (c == 0x7f) return false;
        // U+0080 to U+009F are the C1 control characters.
        if (c == 0xc2 and bytes[i + 1] < 0xa0) return false;
        i += 1;
    }
    return true;
}

/// Refuse a corpus file with a binary name or binary content.
pub fn checkFile(name: []const u8, bytes: []const u8) FileError!void {
    if (binaryName(name)) return error.BinaryName;
    if (!plainText(bytes)) return error.BinaryContent;
}

// `checkDir` reads at most this many bytes from one corpus file.
const max_file = 64 * 1024;

/// Check every entry of the corpus directory at `path` and return how many
/// files it holds. An absent directory holds no file.
/// `report` prints the name of the refused entry.
pub fn checkDir(gpa: std.mem.Allocator, io: Io, path: []const u8, report: bool) !usize {
    const top = Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return 0,
        else => return err,
    };
    if (top.kind != .directory) {
        if (report) std.debug.print("fuzz corpus: {s}: NotDirectory\n", .{path});
        return error.NotDirectory;
    }
    const dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    var count: usize = 0;
    while (try it.next(io)) |e| {
        checkEntry(gpa, io, dir, e) catch |err| {
            if (report) std.debug.print("fuzz corpus: {s}/{s}: {s}\n", .{ path, e.name, @errorName(err) });
            return err;
        };
        count += 1;
    }
    return count;
}

fn checkEntry(gpa: std.mem.Allocator, io: Io, dir: Io.Dir, e: Io.Dir.Entry) !void {
    const kind = if (e.kind == .unknown) (try dir.statFile(io, e.name, .{ .follow_symlinks = false })).kind else e.kind;
    if (kind != .file) return error.NotRegularFile;
    const bytes = try dir.readFileAlloc(io, e.name, gpa, .limited(max_file + 1));
    defer gpa.free(bytes);
    try checkFile(e.name, bytes);
}
