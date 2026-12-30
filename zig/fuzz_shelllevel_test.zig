//! Fuzz tests for `bashNumber` and `bashReleaseIn` of `zig/guard.zig`.
//! The seeds are literals in this file.
const std = @import("std");
const testing = std.testing;
const Smith = testing.Smith;
const corpus = @import("fuzz_corpus.zig");
const guard = @import("guard.zig");

const max_input = 256;

const number_seeds = [_][]const u8{
    corpus.literal(""),
    corpus.literal("5"),
    corpus.literal("5\n"),
    corpus.literal(" -12 \t"),
    corpus.literal("+8\r\n\x0b\x0c"),
    corpus.literal("\n5\n6"),
    corpus.literal("9223372036854775807\n"),
    corpus.literal("-9223372036854775808"),
    corpus.literal("0000000000000000000000005 "),
};

fn checkNumber(raw: []const u8) !void {
    const old = guard.bashNumber(raw, .bash52);
    const new = guard.bashNumber(raw, .bash53);
    if (old) |value| try testing.expectEqual(@as(?i64, value), new);
    if (old == null and new != null) {
        const trimmed = std.mem.trimEnd(u8, raw, " \t\n\r\x0b\x0c");
        try testing.expect(trimmed.len < raw.len);
        try testing.expectEqual(new, guard.bashNumber(trimmed, .bash52));
    }
    if (new) |value| try testing.expect(value > std.math.minInt(i64));
}

fn fuzzNumber(_: void, smith: *Smith) anyerror!void {
    var buf: [max_input]u8 = undefined;
    try checkNumber(buf[0..smith.slice(&buf)]);
}

test "fuzz bashNumber reads under bash 5.3 whatever bash 5.2 reads" {
    try testing.fuzz({}, fuzzNumber, .{ .corpus = &number_seeds });
}

const alphabet = "0123456789+- \t\n\r\x0b\x0cx";

fn fuzzAlphabet(_: void, smith: *Smith) anyerror!void {
    var buf: [32]u8 = undefined;
    const picks = buf[0..smith.slice(&buf)];
    for (picks) |*p| p.* = alphabet[p.* % alphabet.len];
    try checkNumber(picks);
}

const alphabet_seeds = [_][]const u8{
    corpus.literal(&.{ 5, 14 }),
    corpus.literal(&.{ 11, 1, 2, 12, 13 }),
    corpus.literal(&.{ 14, 10, 9, 15, 16, 17 }),
    corpus.literal(&.{ 5, 14, 18 }),
};

test "fuzz bashNumber on digits, signs and spaces" {
    try testing.fuzz({}, fuzzAlphabet, .{ .corpus = &alphabet_seeds });
}

const release_seeds = [_][]const u8{
    corpus.literal(""),
    corpus.literal("@(#)Bash version 5.2.37(1) release GNU"),
    corpus.literal("@(#)Bash version 5.3.9(1) release GNU"),
    corpus.literal("@(#)Bash version 99999.3.0"),
    corpus.literal("@(#)Bash version ."),
};

fn fuzzRelease(_: void, smith: *Smith) anyerror!void {
    var buf: [max_input]u8 = undefined;
    const bytes = buf[0..smith.slice(&buf)];
    if (guard.bashReleaseIn(bytes) != null) {
        try testing.expect(std.mem.indexOf(u8, bytes, "@(#)Bash version ") != null);
    }
}

test "fuzz bashReleaseIn needs the bash version string" {
    try testing.fuzz({}, fuzzRelease, .{ .corpus = &release_seeds });
}

test "the shell level seeds reach both releases" {
    try corpus.skipWhenFuzzing();
    try corpus.replaySlices(&number_seeds, max_input, fuzzNumber);
    try corpus.replaySlices(&alphabet_seeds, 32, fuzzAlphabet);
    try corpus.replaySlices(&release_seeds, max_input, fuzzRelease);
    var both: usize = 0;
    var newer: usize = 0;
    for (number_seeds) |entry| {
        const raw = try corpus.whole(entry, max_input);
        if (guard.bashNumber(raw, .bash52) != null) {
            both += 1;
        } else if (guard.bashNumber(raw, .bash53) != null) newer += 1;
    }
    try testing.expectEqual(@as(usize, 3), both);
    try testing.expectEqual(@as(usize, 3), newer);
    try testing.expectEqual(@as(?guard.BashRelease, .bash52), guard.bashReleaseIn(try corpus.whole(release_seeds[1], max_input)));
    try testing.expectEqual(@as(?guard.BashRelease, .bash53), guard.bashReleaseIn(try corpus.whole(release_seeds[2], max_input)));
}
