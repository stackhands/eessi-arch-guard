//! Fuzz tests for `checkConfigBytes`, `exitStatus` and `renderText` of
//! `zig/checkconfig.zig`.
//! The seeds are literals in this file.
const std = @import("std");
const testing = std.testing;
const Smith = testing.Smith;
const corpus = @import("fuzz_corpus.zig");
const checkconfig = @import("checkconfig.zig");
const main = @import("main.zig");

const Allocator = std.mem.Allocator;
const max_input = 4096;

const seeds = [_][]const u8{
    corpus.literal(""),
    corpus.literal("chain = /bin/true\ntimeout = 60\nsyslog = journald\n"),
    corpus.literal("hide_toolchains = 1\nwarn_accel_mismatch = on\nusage_tracking = yes\n"),
    corpus.literal("timeout 60\n= 1\ncolour = blue\ntimeout = 0\ntimeout = 5\n"),
    corpus.literal("[[env]]\ntarget = x86_64/*\nset.UCX_TLS = \"rc,sm\"\nunset = A, B\nunset.C = true\n"),
    corpus.literal("[[env]]\r\nset.1X = 2\rset.PWD = /\r\n[[env]]\r[site]\nfoo = bar"),
    corpus.literal("\xffk = 1\nchain = /\xfe\n[[env]]\nset.A = \x00\n"),
    corpus.literal("timeout 60\ncolour = blue\ntimeout = 30\ntimeout = 0\n[[env]]\nset.1BAD = x\nset.SLURM_JOB_ID = 1\n[[env]]\n"),
    corpus.literal("[[env]]\nhide_toolchains = GCC\nset.A = 1\n[site]\nusage_tracking = yes\nhide_toolchains = 0\n"),
};

fn lines(arena: Allocator, blob: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < blob.len) {
        if (blob[i] == '\n' or blob[i] == '\r') {
            try out.append(arena, blob[start..i]);
            if (blob[i] == '\r' and i + 1 < blob.len and blob[i + 1] == '\n') i += 1;
            i += 1;
            start = i;
        } else i += 1;
    }
    if (start < blob.len) try out.append(arena, blob[start..]);
    return out.items;
}

fn content(raw: []const u8) []const u8 {
    return std.mem.trim(u8, raw, " \t\n\r\x0b\x0c");
}

fn check(arena: Allocator, blob: []const u8) !void {
    const found = try checkconfig.checkConfigBytes(arena, blob);
    const all = try lines(arena, blob);
    var last: usize = 0;
    var empty_blocks: usize = 0;
    for (found) |f| {
        try testing.expect(f.line > last and f.line <= all.len);
        last = f.line;
        const line = content(all[f.line - 1]);
        try testing.expect(line.len > 0 and line[0] != '#');
        if (f.reason == .empty_env_block) {
            try testing.expectEqualStrings("[[env]]", line);
            empty_blocks += 1;
        }
        if (f.reason == .no_equals) try testing.expect(std.mem.indexOfScalar(u8, line, '=') == null);
        if (f.reason == .unknown_section) try testing.expect(line[0] == '[' and !std.mem.eql(u8, line, "[[env]]"));
        if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
            const key = content(line[0..eq]);
            for (checkconfig.site_package_keys) |site| {
                if (!std.mem.eql(u8, key, site)) continue;
                try testing.expect(f.reason == .duplicate_key or f.reason == .value_not_utf8 or f.reason == .bad_value);
            }
        }
    }
    var headers: usize = 0;
    for (all) |raw| {
        if (std.mem.eql(u8, content(raw), "[[env]]")) headers += 1;
    }
    const rules = try main.parseEnvRules(arena, blob);
    try testing.expectEqual(headers, rules.len + empty_blocks);
    try testing.expectEqual(@as(u8, if (found.len == 0) 0 else 1), checkconfig.exitStatus(found));
    const shown = try checkconfig.renderText(arena, found);
    var rendered: std.ArrayList(u8) = .empty;
    for (found) |f| try rendered.print(arena, "line {d}: {s}\n", .{ f.line, f.reason.sentence() });
    try testing.expectEqualStrings(rendered.items, shown);
}

fn fuzzBytes(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var buf: [max_input]u8 = undefined;
    try check(arena_state.allocator(), buf[0..smith.slice(&buf)]);
}

test "fuzz checkConfigBytes names real lines in order" {
    try testing.fuzz({}, fuzzBytes, .{ .corpus = &seeds });
}

const Line = struct { text: []const u8, clean: bool };

const pieces = [_]Line{
    .{ .text = "", .clean = true },
    .{ .text = "# note", .clean = true },
    .{ .text = "timeout = 30", .clean = true },
    .{ .text = "chain = /bin/true", .clean = true },
    .{ .text = "syslog = udp://loghost:514", .clean = true },
    .{ .text = "syslog_all = 0", .clean = true },
    .{ .text = "syslog_pen = 32473", .clean = true },
    .{ .text = "eb_stack = eb-stack", .clean = true },
    .{ .text = "submit_target.partition.cpu = x86_64/amd/zen4", .clean = true },
    .{ .text = "hide_toolchains = GCC,foss", .clean = true },
    .{ .text = "warn_accel_mismatch = 1", .clean = true },
    .{ .text = "usage_tracking = on", .clean = true },
    .{ .text = "timeout 30", .clean = false },
    .{ .text = "colour = blue", .clean = false },
    .{ .text = "timeout = -1", .clean = false },
    .{ .text = "[[env]]", .clean = false },
    .{ .text = "target = x86_64/*", .clean = false },
    .{ .text = "set.UCX_TLS = rc", .clean = false },
    .{ .text = "set.SLURM_JOB_ID = 1", .clean = false },
    .{ .text = "unset = A, 9B", .clean = false },
    .{ .text = "unset.C = yes", .clean = false },
    .{ .text = "[site]", .clean = false },
};

fn fuzzLines(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [32]u8 = undefined;
    const picks = buf[0..smith.slice(&buf)];
    var blob: std.ArrayList(u8) = .empty;
    var used: [pieces.len]bool = @splat(false);
    var clean = true;
    for (picks) |p| {
        const k = p % pieces.len;
        const piece = pieces[k];
        if (!piece.clean or (k >= 2 and used[k])) clean = false;
        used[k] = true;
        try blob.appendSlice(a, piece.text);
        try blob.appendSlice(a, switch (p >> 6) {
            0 => "\r\n",
            1 => "\r",
            else => "\n",
        });
    }
    try check(a, blob.items);
    if (clean) try testing.expectEqual(@as(usize, 0), (try checkconfig.checkConfigBytes(a, blob.items)).len);
}

const line_seeds = [_][]const u8{
    corpus.literal(&.{ 0x82, 0x83, 0x89, 0x8a, 0x8b }),
    corpus.literal(&.{ 0x02, 0x4f, 0x90, 0x91 }),
    corpus.literal(&.{ 0x8c, 0x8d, 0x8e, 0x95, 0x82 }),
    corpus.literal(&.{ 0x8f, 0x92, 0x93, 0x94, 0x8f }),
};

test "fuzz checkConfigBytes on configuration lines" {
    try testing.fuzz({}, fuzzLines, .{ .corpus = &line_seeds });
}

test "the checkConfigBytes seeds reach clean and reported files" {
    try corpus.skipWhenFuzzing();
    try corpus.replaySlices(&seeds, max_input, fuzzBytes);
    try corpus.replaySlices(&line_seeds, 32, fuzzLines);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqual(@as(usize, 0), (try checkconfig.checkConfigBytes(a, try corpus.whole(seeds[1], max_input))).len);
    try testing.expectEqual(@as(usize, 0), (try checkconfig.checkConfigBytes(a, try corpus.whole(seeds[2], max_input))).len);
    try testing.expect((try checkconfig.checkConfigBytes(a, try corpus.whole(seeds[3], max_input))).len > 0);
}
