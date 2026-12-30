//! Tests for the fuzz seeds in `zig/fuzz_corpus.zig` and for the check that
//! keeps binary files out of `zig/fuzz_corpus/`.
const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const Smith = testing.Smith;
const corpus = @import("fuzz_corpus.zig");
const scratch = @import("fuzz_scratch.zig");

/// SHA-256 of the 41 seeds in name order, each after its little-endian
/// `u32` length.
const seed_digest = "84d9282c054156162d230c7cee379d6c0060e4100ecc5fdea6a877d8afd8dbe6";

test "the fuzz seeds keep their bytes" {
    try corpus.skipWhenFuzzing();
    try testing.expectEqual(@as(usize, 41), corpus.seeds.len);
    inline for (corpus.seeds) |s| try testing.expectEqualSlices(u8, s.bytes, corpus.seed(s.name));
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for (corpus.seeds, 0..) |s, i| {
        if (i > 0) try testing.expect(std.mem.lessThan(u8, corpus.seeds[i - 1].name, s.name));
        var len: [4]u8 = undefined;
        std.mem.writeInt(u32, &len, @intCast(s.bytes.len), .little);
        hasher.update(&len);
        hasher.update(s.bytes);
    }
    const got = std.fmt.bytesToHex(hasher.finalResult(), .lower);
    try testing.expectEqualStrings(seed_digest, &got);
}

test "literal and draws frame a seed as Smith reads it" {
    try corpus.skipWhenFuzzing();
    try testing.expectEqualSlices(u8, "\x02\x00\x00\x0030", corpus.seed("timeout-plain.txt"));
    try testing.expectEqualSlices(u8, "\x00\x00\x00\x00", corpus.seed("empty.bin"));
    var smith: Smith = .{ .in = corpus.draws(&.{ .{ .eos = false }, .{ .int = 514 }, .{ .slice = "ab" }, .{ .eos = true } }) };
    try testing.expect(!smith.eos());
    try testing.expectEqual(@as(u32, 514), smith.value(u32));
    var buf: [8]u8 = undefined;
    try testing.expectEqualStrings("ab", buf[0..smith.slice(&buf)]);
    try testing.expect(smith.eos());
    try testing.expectEqual(@as(usize, 0), smith.in.?.len);
}

fn readOne(_: void, smith: *Smith) anyerror!void {
    var buf: [4]u8 = undefined;
    _ = smith.slice(&buf);
}

fn readFirstEos(_: void, smith: *Smith) anyerror!void {
    _ = smith.eos();
}

test "replay refuses unread bytes and a slice longer than its buffer" {
    try corpus.skipWhenFuzzing();
    try corpus.replaySlices(&.{corpus.literal("abcd")}, 4, readOne);
    try testing.expectError(error.SliceTooLong, corpus.replaySlices(&.{corpus.literal("abcde")}, 4, readOne));
    try testing.expectError(error.BadFrame, corpus.whole("\x02\x00\x00\x00abc", 4));
    try testing.expectError(error.NoFrame, corpus.whole("ab", 4));
    try testing.expectError(error.UnreadSeedBytes, corpus.replay(&.{corpus.seed("cpu-structured.bin")}, readOne));
    const good = corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 0 },
        .{ .int = 1 },
        .{ .eos = true },
    });
    var ended: [18]u8 = undefined;
    @memcpy(ended[0..good.len], good);
    ended[0] = 1;
    try testing.expectError(error.UnreadSeedBytes, corpus.replay(&.{ended[0..good.len]}, readFirstEos));
}

test "checkFile refuses binary names and binary content" {
    try corpus.skipWhenFuzzing();
    try corpus.checkFile("a.txt", "plain\ttext\r\ncaf\xc3\xa9");
    try corpus.checkFile("a.txt", "");
    try testing.expectError(error.BinaryName, corpus.checkFile("a.bin", "plain"));
    try testing.expectError(error.BinaryName, corpus.checkFile("a.Bin", "plain"));
    try testing.expectError(error.BinaryName, corpus.checkFile("a.GZ", "plain"));
    try testing.expect(!corpus.binaryName("a.binary"));
    try testing.expect(!corpus.binaryName("notes.gz.txt"));
    try testing.expectError(error.BinaryContent, corpus.checkFile("a.txt", "a\x00b"));
    try testing.expectError(error.BinaryContent, corpus.checkFile("a.txt", "\xff"));
    try testing.expectError(error.BinaryContent, corpus.checkFile("a.txt", "\x7f"));
    try testing.expectError(error.BinaryContent, corpus.checkFile("a.txt", "\xc2\x85"));
}

test "checkDir accepts an absent directory and refuses a binary file, a directory and a symlink" {
    try corpus.skipWhenFuzzing();
    const gpa = testing.allocator;
    const io = testing.io;
    const s = try scratch.Scratch.init(gpa, "corpus");
    defer s.deinit();
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const path = try s.path(arena_state.allocator(), "corpus");
    try testing.expectEqual(@as(usize, 0), try corpus.checkDir(gpa, io, path, false));

    try s.mkdir("corpus");
    try testing.expectEqual(@as(usize, 0), try corpus.checkDir(gpa, io, path, false));
    const dir = try Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);

    try dir.writeFile(io, .{ .sub_path = "a.txt", .data = corpus.payload("config-site.txt") });
    try testing.expectEqual(@as(usize, 1), try corpus.checkDir(gpa, io, path, false));

    try dir.writeFile(io, .{ .sub_path = "b.txt", .data = corpus.seed("timeout-plain.txt") });
    try testing.expectError(error.BinaryContent, corpus.checkDir(gpa, io, path, false));
    try dir.deleteFile(io, "b.txt");

    try dir.writeFile(io, .{ .sub_path = "c.bin", .data = "plain" });
    try testing.expectError(error.BinaryName, corpus.checkDir(gpa, io, path, false));
    try dir.deleteFile(io, "c.bin");

    try dir.writeFile(io, .{ .sub_path = "notes.GZ", .data = "plain" });
    try testing.expectError(error.BinaryName, corpus.checkDir(gpa, io, path, false));
    try dir.deleteFile(io, "notes.GZ");

    try dir.createDirPath(io, "d");
    try testing.expectError(error.NotRegularFile, corpus.checkDir(gpa, io, path, false));
    try dir.deleteDir(io, "d");

    try dir.symLink(io, "a.txt", "link.txt", .{});
    try testing.expectError(error.NotRegularFile, corpus.checkDir(gpa, io, path, false));
    try dir.deleteFile(io, "link.txt");

    const file_path = try s.path(arena_state.allocator(), "corpus/a.txt");
    try testing.expectError(error.NotDirectory, corpus.checkDir(gpa, io, file_path, false));

    try testing.expectEqual(@as(usize, 1), try corpus.checkDir(gpa, io, path, false));
}

fn plainTextReference(bytes: []const u8) bool {
    const view = std.unicode.Utf8View.init(bytes) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| {
        switch (cp) {
            '\t', '\n', '\r' => {},
            0...0x08, 0x0b, 0x0c, 0x0e...0x1f, 0x7f...0x9f => return false,
            else => {},
        }
    }
    return true;
}

fn fuzzCheckFile(_: void, smith: *Smith) anyerror!void {
    var name_buf: [32]u8 = undefined;
    var body_buf: [256]u8 = undefined;
    const name = name_buf[0..smith.slice(&name_buf)];
    const body = body_buf[0..smith.slice(&body_buf)];

    var lower: [32]u8 = undefined;
    const folded = std.ascii.lowerString(&lower, name);
    const named = std.mem.endsWith(u8, folded, ".bin") or std.mem.endsWith(u8, folded, ".gz");
    const text = plainTextReference(body);
    try testing.expectEqual(text, corpus.plainText(body));
    try testing.expectEqual(named, corpus.binaryName(name));
    if (named) {
        try testing.expectError(error.BinaryName, corpus.checkFile(name, body));
    } else if (!text) {
        try testing.expectError(error.BinaryContent, corpus.checkFile(name, body));
    } else {
        try corpus.checkFile(name, body);
    }
}

fn checkSeed(comptime name: []const u8, comptime body: []const u8) []const u8 {
    return corpus.draws(&.{ .{ .slice = name }, .{ .slice = body } });
}

const check_seeds = [_][]const u8{
    checkSeed("a.txt", corpus.payload("config-site.txt")),
    checkSeed("a.txt", corpus.payload("config-crlf.txt")),
    checkSeed("a.txt", corpus.payload("lower-kelvin.txt")),
    checkSeed("a.txt", corpus.payload("empty.bin")),
    checkSeed("a.bin", corpus.payload("timeout-plain.txt")),
    checkSeed("a.GZ", corpus.payload("empty.bin")),
    checkSeed(".bin", "x"),
    checkSeed("a.txt", corpus.seed("timeout-plain.txt")),
    checkSeed("a.txt", corpus.payload("config-bad-utf8.bin")),
    checkSeed("a.txt", corpus.payload("lines.bin")),
    checkSeed("a.txt", corpus.payload("syslog-bracket.bin")),
    checkSeed("a.txt", "a\xc2\x85b"),
};

test "fuzz checkFile accepts only plain text under a plain name" {
    try testing.fuzz({}, fuzzCheckFile, .{ .corpus = &check_seeds });
}

test "the checkFile seeds reach each outcome" {
    try corpus.skipWhenFuzzing();
    var accepted: usize = 0;
    var named: usize = 0;
    var binary: usize = 0;
    for (check_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var name_buf: [32]u8 = undefined;
        var body_buf: [256]u8 = undefined;
        const name = name_buf[0..smith.slice(&name_buf)];
        const body = body_buf[0..smith.slice(&body_buf)];
        try testing.expectEqual(entry.len, 8 + name.len + body.len);
        if (corpus.checkFile(name, body)) accepted += 1 else |err| switch (err) {
            error.BinaryName => named += 1,
            error.BinaryContent => binary += 1,
            error.NotRegularFile => return err,
        }
    }
    try testing.expectEqual(@as(usize, 4), accepted);
    try testing.expectEqual(@as(usize, 3), named);
    try testing.expectEqual(@as(usize, 5), binary);
    try corpus.replay(&check_seeds, fuzzCheckFile);
}
