//! Seed inputs for the fuzz tests, read from `zig/fuzz_corpus/`.
//! Each file is framed the way `std.testing.Smith` reads a corpus entry.
//! A `Smith.slice` is a little-endian `u32` length followed by the bytes.
//! A typed `Smith.value` is a little-endian `u64`.
//! A `Smith.eos` is one byte, zero to continue.
const std = @import("std");
const builtin = @import("builtin");

/// The framed corpus entry `name` in `zig/fuzz_corpus/`.
pub fn seed(comptime name: []const u8) []const u8 {
    return @embedFile("fuzz_corpus/" ++ name);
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

/// The bytes after the little-endian `u32` length of one `Smith.slice`.
/// `@embedFile` keeps that length comptime, so a bad frame is rejected
/// while the file is compiled.
pub fn payload(comptime name: []const u8) []const u8 {
    const file = @embedFile("fuzz_corpus/" ++ name);
    if (file.len < 4) @compileError("corpus entry " ++ name ++ " has no length frame");
    const n = std.mem.readInt(u32, file[0..4], .little);
    if (4 + n != file.len) @compileError("corpus entry " ++ name ++ " is not one framed slice");
    return file[4..];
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
