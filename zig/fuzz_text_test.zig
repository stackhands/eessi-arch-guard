//! Fuzz tests for parseTarget and parsePen of zig/syslog.zig,
//! compactJsonLine and pythonJsonCommas of zig/jsonline.zig, fromEnvp of
//! zig/envmap.zig, splitLines of zig/text.zig and lower of zig/pylower.zig.
const std = @import("std");
const testing = std.testing;
const Smith = testing.Smith;
const common = @import("zig_common");
const corpus = @import("fuzz_corpus.zig");
const syslog = @import("syslog.zig");
const jsonline = @import("jsonline.zig");
const envmap = @import("envmap.zig");
const text = @import("text.zig");
const pylower = @import("pylower.zig");

const Allocator = std.mem.Allocator;
const max_input = 4096;

const syslog_seeds = [_][]const u8{
    corpus.seed("syslog-udp.txt"),
    corpus.seed("syslog-ipv6.txt"),
    corpus.seed("syslog-unix.txt"),
    corpus.seed("syslog-bracket.bin"),
    corpus.seed("empty.bin"),
};
// Scheme, host slice, port and brackets, in that order.
// 0 is unix, 1 is journal, 2 is udp and 3 is tcp.
// A port of 0 or above 65535 is refused.
const syslog_struct_seeds = [_][]const u8{
    corpus.seed("syslog-structured.bin"),
    corpus.draws(&.{
        .{ .int = 0 },
        .{ .slice = "run" },
        .{ .int = 1 },
        .{ .int = 0 },
    }),
    corpus.draws(&.{
        .{ .int = 1 },
        .{ .slice = "run" },
        .{ .int = 1 },
        .{ .int = 0 },
    }),
    corpus.draws(&.{
        .{ .int = 3 },
        .{ .slice = "log" },
        .{ .int = 0 },
        .{ .int = 0 },
    }),
    corpus.draws(&.{
        .{ .int = 2 },
        .{ .slice = "log" },
        .{ .int = 70000 },
        .{ .int = 0 },
    }),
};
const pen_seeds = [_][]const u8{ corpus.seed("pen.txt"), corpus.seed("empty.bin") };
const json_seeds = [_][]const u8{ corpus.seed("json-pretty.txt"), corpus.seed("json-escapes.txt"), corpus.seed("empty.bin") };
const env_seeds = [_][]const u8{ corpus.seed("envp.bin"), corpus.seed("empty.bin") };
const env_op_seeds = [_][]const u8{corpus.seed("env-ops.bin")};
const line_seeds = [_][]const u8{ corpus.seed("lines.bin"), corpus.seed("cpuinfo.txt"), corpus.seed("empty.bin") };
const lower_seeds = [_][]const u8{ corpus.seed("lower-sigma.txt"), corpus.seed("lower-kelvin.txt"), corpus.seed("empty.bin") };

fn sameTarget(a: syslog.Target, b: syslog.Target) bool {
    return a.scheme == b.scheme and a.port == b.port and std.mem.eql(u8, a.host_or_path, b.host_or_path);
}

fn checkTarget(arena: Allocator, raw: []const u8) !void {
    const got = syslog.parseTarget(raw) orelse return;
    try testing.expect(got.host_or_path.len > 0);
    try testing.expect(!text.hasLineBreakOrNul(got.host_or_path));
    switch (got.scheme) {
        .rfc5424_unix, .journal_unix => {
            try testing.expectEqual(@as(u8, '/'), got.host_or_path[0]);
            try testing.expectEqual(@as(u16, 0), got.port);
        },
        .rfc5424_udp, .rfc5424_tcp => try testing.expect(got.port != 0),
    }
    const shown = syslog.formatTarget(arena, got) orelse return error.OutOfMemory;
    const back = syslog.parseTarget(shown) orelse return error.TestUnexpectedResult;
    try testing.expect(sameTarget(got, back));
    const again = syslog.formatTarget(arena, back) orelse return error.OutOfMemory;
    try testing.expectEqualStrings(shown, again);
}

fn fuzzTarget(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [512]u8 = undefined;
    try checkTarget(a, buf[0..smith.slice(&buf)]);
}

test "fuzz parseTarget round-trips through formatTarget" {
    try testing.fuzz({}, fuzzTarget, .{ .corpus = &syslog_seeds });
}

const SchemeTok = enum { unix, journal, udp, tcp };

fn fuzzTargetStructured(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const scheme = smith.value(SchemeTok);
    var hb: [40]u8 = undefined;
    const host_raw = hb[0..smith.slice(&hb)];
    const port = smith.valueRangeAtMost(u32, 0, 70_000);
    const bracket = smith.value(bool);
    var host: std.ArrayList(u8) = .empty;
    for (host_raw) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == ':') try host.append(a, c);
    }
    if (host.items.len == 0) try host.append(a, 'h');
    const h = host.items;
    const raw = switch (scheme) {
        .unix => try std.fmt.allocPrint(a, "unix:///{s}", .{h}),
        .journal => try std.fmt.allocPrint(a, "journal+unix:///{s}", .{h}),
        .udp, .tcp => blk: {
            const name = if (scheme == .udp) "udp" else "tcp";
            if (bracket or std.mem.indexOfScalar(u8, h, ':') != null) break :blk try std.fmt.allocPrint(a, "{s}://[{s}]:{d}", .{ name, h, port });
            break :blk try std.fmt.allocPrint(a, "{s}://{s}:{d}", .{ name, h, port });
        },
    };
    const got = syslog.parseTarget(raw);
    switch (scheme) {
        .unix, .journal => {
            const t = got orelse return error.TestUnexpectedResult;
            try testing.expectEqualStrings(raw[raw.len - h.len - 1 ..], t.host_or_path);
        },
        .udp, .tcp => {
            if (port == 0 or port > 65535) {
                try testing.expect(got == null);
            } else {
                const t = got orelse return error.TestUnexpectedResult;
                try testing.expectEqual(@as(u16, @intCast(port)), t.port);
                try testing.expectEqualStrings(h, t.host_or_path);
            }
        },
    }
    try checkTarget(a, raw);
}

test "fuzz parseTarget on structured targets against an oracle" {
    try testing.fuzz({}, fuzzTargetStructured, .{ .corpus = &syslog_struct_seeds });
}

fn checkPen(arena: Allocator, raw: []const u8) !void {
    const s = text.pyStrip(raw);
    var digits = s.len > 0 and s.len <= 20;
    var nonzero = false;
    for (s) |c| {
        if (!std.ascii.isDigit(c)) digits = false;
        if (c != '0') nonzero = true;
    }
    const got = syslog.parsePen(arena, raw);
    try testing.expectEqual(digits and nonzero, got != null);
    const p = got orelse return;
    try testing.expect(p.len > 0 and p[0] != '0');
    const stripped = std.mem.trimStart(u8, s, "0");
    try testing.expectEqualStrings(stripped, p);
    const again = syslog.parsePen(arena, p) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(p, again);
}

fn fuzzPen(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [64]u8 = undefined;
    try checkPen(a, buf[0..smith.slice(&buf)]);
}

test "fuzz parsePen agrees with a digit oracle and is canonical" {
    try testing.fuzz({}, fuzzPen, .{ .corpus = &pen_seeds });
}

/// The bytes outside JSON strings, with each string kept whole.
const Scanner = struct {
    in_string: bool = false,
    escaped: bool = false,

    fn step(sc: *Scanner, c: u8) bool {
        if (sc.in_string) {
            if (sc.escaped) {
                sc.escaped = false;
            } else if (c == '\\') {
                sc.escaped = true;
            } else if (c == '"') {
                sc.in_string = false;
            }
            return true;
        }
        if (c == '"') {
            sc.in_string = true;
            return true;
        }
        return false;
    }
};

fn checkJson(arena: Allocator, raw: []const u8) !void {
    const compact = try jsonline.compactJsonLine(arena, raw);
    try testing.expect(compact.len <= raw.len);
    const twice = try jsonline.compactJsonLine(arena, compact);
    try testing.expectEqualStrings(compact, twice);

    var want: std.ArrayList(u8) = .empty;
    var sc: Scanner = .{};
    for (raw) |c| {
        if (sc.step(c)) {
            try want.append(arena, c);
        } else if (c != ' ' and c != '\t' and c != '\n' and c != '\r') {
            try want.append(arena, c);
        }
    }
    try testing.expectEqualStrings(want.items, compact);

    const spaced = try jsonline.pythonJsonCommas(arena, compact);
    var back = try jsonline.compactJsonLine(arena, spaced);
    try testing.expectEqualStrings(compact, back);
    back = spaced;
    var expect_spaced: std.ArrayList(u8) = .empty;
    var s2: Scanner = .{};
    for (compact) |c| {
        const inside = s2.step(c);
        try expect_spaced.append(arena, c);
        if (!inside and (c == ',' or c == ':')) try expect_spaced.append(arena, ' ');
    }
    try testing.expectEqualStrings(expect_spaced.items, spaced);
}

fn fuzzJson(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [max_input]u8 = undefined;
    try checkJson(a, buf[0..smith.slice(&buf)]);
}

test "fuzz compactJsonLine and pythonJsonCommas keep strings and round-trip" {
    try testing.fuzz({}, fuzzJson, .{ .corpus = &json_seeds });
}

const JsonTok = enum { open_obj, close_obj, open_arr, close_arr, comma, colon, space, newline, string, number };

fn fuzzJsonStructured(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var out: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    while (!smith.eos() and n < 48) : (n += 1) {
        switch (smith.value(JsonTok)) {
            .open_obj => try out.append(a, '{'),
            .close_obj => try out.append(a, '}'),
            .open_arr => try out.append(a, '['),
            .close_arr => try out.append(a, ']'),
            .comma => try out.append(a, ','),
            .colon => try out.append(a, ':'),
            .space => try out.append(a, ' '),
            .newline => try out.appendSlice(a, "\r\n"),
            .string => try out.appendSlice(a, if (smith.value(bool)) "\"a, b: c\"" else "\"q\\\" r\""),
            .number => try out.print(a, "{d}", .{smith.value(i16)}),
        }
    }
    try checkJson(a, out.items);
}

// Each draw is a JsonTok. A string token then draws a bool.
// A number token draws an i16 from the low sixteen bits.
const json_struct_seeds = [_][]const u8{
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 0 },
        .{ .eos = false },
        .{ .int = 8 },
        .{ .int = 1 },
        .{ .eos = false },
        .{ .int = 5 },
        .{ .eos = false },
        .{ .int = 6 },
        .{ .eos = false },
        .{ .int = 2 },
        .{ .eos = false },
        .{ .int = 9 },
        .{ .int = 32775 },
        .{ .eos = false },
        .{ .int = 4 },
        .{ .eos = false },
        .{ .int = 9 },
        .{ .int = 32767 },
        .{ .eos = false },
        .{ .int = 3 },
        .{ .eos = false },
        .{ .int = 7 },
        .{ .eos = false },
        .{ .int = 1 },
        .{ .eos = true },
    }),
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 2 },
        .{ .eos = false },
        .{ .int = 8 },
        .{ .int = 0 },
        .{ .eos = false },
        .{ .int = 4 },
        .{ .eos = false },
        .{ .int = 7 },
        .{ .eos = false },
        .{ .int = 0 },
        .{ .eos = false },
        .{ .int = 8 },
        .{ .int = 1 },
        .{ .eos = false },
        .{ .int = 5 },
        .{ .eos = false },
        .{ .int = 9 },
        .{ .int = 32768 },
        .{ .eos = false },
        .{ .int = 1 },
        .{ .eos = false },
        .{ .int = 3 },
        .{ .eos = true },
    }),
};

test "fuzz JSON line helpers on structured tokens" {
    try testing.fuzz({}, fuzzJsonStructured, .{ .corpus = &json_struct_seeds });
}

fn buildEnvp(arena: Allocator, entries: []const []const u8) !common.proc.Envp {
    const block = try arena.allocSentinel(?[*:0]const u8, entries.len, null);
    for (entries, 0..) |e, i| {
        const z = try arena.allocSentinel(u8, e.len, 0);
        @memcpy(z[0..e.len], e);
        block[i] = z.ptr;
    }
    return block.ptr;
}

fn checkEnv(arena: Allocator, entries: []const []const u8) !void {
    const envp = try buildEnvp(arena, entries);
    const got = try envmap.fromEnvp(arena, envp);
    var want: envmap.Map = .empty;
    for (entries) |e| {
        const eq = std.mem.indexOfScalar(u8, e, '=') orelse continue;
        if (want.contains(e[0..eq])) continue;
        try want.put(arena, e[0..eq], e[eq + 1 ..]);
    }
    try testing.expectEqual(want.count(), got.count());
    var it = want.iterator();
    while (it.next()) |kv| {
        const g = got.get(kv.key_ptr.*) orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings(kv.value_ptr.*, g);
    }
    const again = try envmap.fromEnvp(arena, try envmap.toEnvp(arena, got));
    try testing.expectEqual(got.count(), again.count());
    var it2 = got.iterator();
    while (it2.next()) |kv| {
        const g = again.get(kv.key_ptr.*) orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings(kv.value_ptr.*, g);
    }
}

fn fuzzEnv(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [max_input]u8 = undefined;
    const raw = buf[0..smith.slice(&buf)];
    var entries: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, 0);
    while (it.next()) |e| try entries.append(a, e);
    try checkEnv(a, entries.items);
}

test "fuzz fromEnvp keeps the first entry and round-trips through toEnvp" {
    try testing.fuzz({}, fuzzEnv, .{ .corpus = &env_seeds });
}

const EnvOp = enum { assign, bare, empty_name };

fn fuzzEnvOps(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var entries: std.ArrayList([]const u8) = .empty;
    var first: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    var n: usize = 0;
    while (!smith.eos() and n < 24) : (n += 1) {
        const op = smith.value(EnvOp);
        var kb: [8]u8 = undefined;
        const kraw = kb[0..smith.slice(&kb)];
        var vb: [16]u8 = undefined;
        const vraw = vb[0..smith.slice(&vb)];
        var key: std.ArrayList(u8) = .empty;
        for (kraw) |c| if (std.ascii.isUpper(c)) try key.append(a, c);
        var val: std.ArrayList(u8) = .empty;
        for (vraw) |c| if (c != 0) try val.append(a, c);
        switch (op) {
            .assign => {
                try entries.append(a, try std.fmt.allocPrint(a, "{s}={s}", .{ key.items, val.items }));
                if (!first.contains(key.items)) try first.put(a, key.items, val.items);
            },
            .bare => try entries.append(a, key.items),
            .empty_name => {
                try entries.append(a, try std.fmt.allocPrint(a, "={s}", .{val.items}));
                if (!first.contains("")) try first.put(a, "", val.items);
            },
        }
        try checkEnv(a, entries.items);
        const got = try envmap.fromEnvp(a, try buildEnvp(a, entries.items));
        var it = first.iterator();
        while (it.next()) |kv| try testing.expectEqualStrings(kv.value_ptr.*, got.get(kv.key_ptr.*).?);
    }
}

test "fuzz fromEnvp operation sequences" {
    try testing.fuzz({}, fuzzEnvOps, .{ .corpus = &env_op_seeds });
}

/// The length of the str.splitlines line end at the start of `s`.
fn endLen(s: []const u8) usize {
    if (s.len == 0) return 0;
    switch (s[0]) {
        '\n', 0x0b, 0x0c, 0x1c, 0x1d, 0x1e => return 1,
        '\r' => return if (s.len > 1 and s[1] == '\n') 2 else 1,
        0xc2 => return if (s.len >= 2 and s[1] == 0x85) 2 else 0,
        0xe2 => return if (s.len >= 3 and s[1] == 0x80 and (s[2] == 0xa8 or s[2] == 0xa9)) 3 else 0,
        else => return 0,
    }
}

fn checkLines(arena: Allocator, raw: []const u8) !void {
    var want: std.ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var i: usize = 0;
    while (i < raw.len) {
        const n = endLen(raw[i..]);
        if (n == 0) {
            i += 1;
            continue;
        }
        try want.append(arena, raw[start..i]);
        i += n;
        start = i;
    }
    if (start < raw.len) try want.append(arena, raw[start..]);

    var it = text.splitLines(raw);
    var k: usize = 0;
    var joined: std.ArrayList(u8) = .empty;
    while (it.next()) |line| : (k += 1) {
        try testing.expect(k < want.items.len);
        try testing.expectEqualStrings(want.items[k], line);
        var j: usize = 0;
        while (j < line.len) : (j += 1) try testing.expectEqual(@as(usize, 0), endLen(line[j..]));
        if (k > 0) try joined.append(arena, '\n');
        try joined.appendSlice(arena, line);
    }
    try testing.expectEqual(want.items.len, k);
    if (k > 0) try joined.append(arena, '\n');

    var again = text.splitLines(joined.items);
    var m: usize = 0;
    while (again.next()) |line| : (m += 1) {
        try testing.expect(m < want.items.len);
        try testing.expectEqualStrings(want.items[m], line);
    }
    try testing.expectEqual(want.items.len, m);
}

fn fuzzLines(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [max_input]u8 = undefined;
    try checkLines(a, buf[0..smith.slice(&buf)]);
}

test "fuzz splitLines agrees with a splitlines oracle and round-trips" {
    try testing.fuzz({}, fuzzLines, .{ .corpus = &line_seeds });
}

fn checkLower(gpa: Allocator, raw: []const u8) !void {
    const got = try pylower.lower(gpa, raw);
    defer gpa.free(got);
    try testing.expect(std.unicode.utf8ValidateSlice(got));
    const twice = try pylower.lower(gpa, got);
    defer gpa.free(twice);
    try testing.expectEqualStrings(got, twice);
    var ascii = true;
    for (raw) |c| if (c >= 0x80) {
        ascii = false;
    };
    if (ascii) {
        try testing.expectEqual(raw.len, got.len);
        for (raw, got) |r, g| try testing.expectEqual(std.ascii.toLower(r), g);
    }
}

fn fuzzLower(_: void, smith: *Smith) anyerror!void {
    var buf: [max_input]u8 = undefined;
    try checkLower(testing.allocator, buf[0..smith.slice(&buf)]);
}

test "fuzz pylower.lower is idempotent and matches ASCII lowering" {
    try testing.fuzz({}, fuzzLower, .{ .corpus = &lower_seeds });
}

fn lowerAll(gpa: Allocator, raw: []const u8) !void {
    const got = try pylower.lower(gpa, raw);
    gpa.free(got);
}

test "pylower.lower survives every allocation failure" {
    try corpus.skipWhenFuzzing();
    try testing.checkAllAllocationFailures(testing.allocator, lowerAll, .{"\u{212a}EY \u{391}\u{3a3}\xff"});
}

test "syslog and text parsers replay the cases the Lean 4 theorems state" {
    try corpus.skipWhenFuzzing();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const t = syslog.parseTarget("udp://[::1]:514").?;
    try testing.expectEqualStrings("udp://[::1]:514", syslog.formatTarget(a, t).?);
    try testing.expect(syslog.parseTarget("udp://h:0") == null);
    try testing.expect(syslog.parseTarget("udp://a]b::5") == null);
    try testing.expect(syslog.parseTarget("tcp://:1]:5") == null);
    try testing.expect(syslog.parseTarget("udp://a]b:5") != null);
    try testing.expect(syslog.parseTarget("udp://::1:514") != null);
    try testing.expect(syslog.parseTarget("udp://log.example:514") != null);
    try testing.expectEqualStrings("32473", syslog.parsePen(a, "0032473").?);
    try testing.expect(syslog.parsePen(a, "0") == null);
    try testing.expectEqualStrings("{\"a\":[1,2]}", try jsonline.compactJsonLine(a, "{ \"a\": [1, 2] }"));
    try testing.expectEqualStrings("{\"a\": [1, 2]}", try jsonline.pythonJsonCommas(a, "{\"a\":[1,2]}"));
    var it = text.splitLines("a\r\nb\n");
    try testing.expectEqualStrings("a", it.next().?);
    try testing.expectEqualStrings("b", it.next().?);
    try testing.expect(it.next() == null);
    const low = try pylower.lower(a, "KEY");
    try testing.expectEqualStrings("key", low);
    const env = try envmap.fromEnvp(a, try buildEnvp(a, &.{ "A=1", "A=2" }));
    try testing.expectEqualStrings("1", env.get("A").?);
}

test "the syslog, JSON and text seeds reach their parsers" {
    try corpus.skipWhenFuzzing();
    try corpus.replaySlices(&syslog_seeds, 512, fuzzTarget);
    try corpus.replay(&syslog_struct_seeds, fuzzTargetStructured);
    try corpus.replaySlices(&pen_seeds, 64, fuzzPen);
    try corpus.replaySlices(&json_seeds, max_input, fuzzJson);
    try corpus.replay(&json_struct_seeds, fuzzJsonStructured);
    try corpus.replaySlices(&env_seeds, max_input, fuzzEnv);
    try corpus.replay(&env_op_seeds, fuzzEnvOps);
    try corpus.replaySlices(&line_seeds, max_input, fuzzLines);
    try corpus.replaySlices(&lower_seeds, max_input, fuzzLower);

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqual(@as(u16, 514), syslog.parseTarget(corpus.payload("syslog-udp.txt")).?.port);
    try testing.expectEqualStrings("::1", syslog.parseTarget(corpus.payload("syslog-ipv6.txt")).?.host_or_path);
    try testing.expect(syslog.parseTarget(corpus.payload("syslog-unix.txt")) != null);
    try testing.expect(syslog.parseTarget(corpus.payload("syslog-bracket.bin")) == null);
    try testing.expectEqualStrings("32473", syslog.parsePen(a, corpus.payload("pen.txt")).?);
    try testing.expectEqualStrings("{\"a\":[1,2],\"b\":\"x, y: z\"}", try jsonline.compactJsonLine(a, corpus.payload("json-pretty.txt")));
    try testing.expectEqualStrings("{\"q\":\"a\\\"b\\\\\",\"c\":{\"d\":null}}", try jsonline.compactJsonLine(a, corpus.payload("json-escapes.txt")));

    var entries: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, corpus.payload("envp.bin"), 0);
    while (it.next()) |e| try entries.append(a, e);
    const env = try envmap.fromEnvp(a, try buildEnvp(a, entries.items));
    try testing.expectEqual(@as(usize, 3), env.count());
    try testing.expectEqualStrings("/bin", env.get("PATH").?);

    var lines = text.splitLines(corpus.payload("lines.bin"));
    var n: usize = 0;
    while (lines.next()) |_| n += 1;
    try testing.expectEqual(@as(usize, 11), n);

    try testing.expectEqualStrings("\u{3b1}\u{3c2} \u{3c3}\u{3b1}", try pylower.lower(a, corpus.payload("lower-sigma.txt")));
    try testing.expectEqualStrings("key i\u{307}", try pylower.lower(a, corpus.payload("lower-kelvin.txt")));
    try testing.expect(syslog.parsePen(a, corpus.payload("empty.bin")) == null);
    try testing.expectEqualStrings("", try pylower.lower(a, corpus.payload("empty.bin")));

    var schemes: [4]bool = @splat(false);
    var accepted_targets: usize = 0;
    var refused_targets: usize = 0;
    for (syslog_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        const scheme = smith.value(SchemeTok);
        var host_buf: [40]u8 = undefined;
        _ = smith.slice(&host_buf);
        const port = smith.valueRangeAtMost(u32, 0, 70_000);
        _ = smith.value(bool);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
        schemes[@backingInt(scheme)] = true;
        switch (scheme) {
            .unix, .journal => accepted_targets += 1,
            .udp, .tcp => {
                if (port == 0 or port > 65535) refused_targets += 1 else accepted_targets += 1;
            },
        }
    }
    try testing.expect(schemes[0] and schemes[1] and schemes[2] and schemes[3]);
    try testing.expect(accepted_targets > 0 and refused_targets > 0);

    var saw_string = false;
    var saw_other = false;
    for (json_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var ran = false;
        while (!smith.eos()) {
            ran = true;
            switch (smith.value(JsonTok)) {
                .string => {
                    saw_string = true;
                    _ = smith.value(bool);
                },
                .number => _ = smith.value(i16),
                else => saw_other = true,
            }
        }
        try testing.expect(ran);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
    }
    try testing.expect(saw_string and saw_other);

    var env_ops: [3]bool = @splat(false);
    for (env_op_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var ran = false;
        while (!smith.eos()) {
            ran = true;
            env_ops[@backingInt(smith.value(EnvOp))] = true;
            var key_buf: [8]u8 = undefined;
            _ = smith.slice(&key_buf);
            var val_buf: [16]u8 = undefined;
            _ = smith.slice(&val_buf);
        }
        try testing.expect(ran);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
    }
    try testing.expect(env_ops[0] and env_ops[1] and env_ops[2]);
}
