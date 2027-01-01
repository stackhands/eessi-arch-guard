//! Fuzz tests for parseArgs, parseTimeout, parseConfigBytes and
//! parseEnvRules of zig/main.zig.
const std = @import("std");
const testing = std.testing;
const Smith = testing.Smith;
const corpus = @import("fuzz_corpus.zig");
const main = @import("main.zig");
const text = @import("text.zig");

const Allocator = std.mem.Allocator;
const max_input = 4096;

const arg_seeds = [_][]const u8{
    corpus.seed("args.bin"),
    corpus.seed("empty.bin"),
};
const arg_struct_seeds = [_][]const u8{
    corpus.seed("args-structured.bin"),
    corpus.seed("args-help.bin"),
    // A short option, the one token the two files above do not draw.
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 7 },
        .{ .slice = "x" },
        .{ .eos = true },
    }),
};
const timeout_seeds = [_][]const u8{
    corpus.seed("timeout-plain.txt"),
    corpus.seed("timeout-padded.txt"),
    corpus.seed("timeout-unicode.txt"),
    corpus.seed("empty.bin"),
};
// Each entry draws whole seconds, milliseconds, the minus sign and the exponent.
const timeout_struct_seeds = [_][]const u8{
    corpus.seed("timeout-structured.bin"),
    corpus.draws(&.{
        .{ .int = 12 },
        .{ .int = 5 },
        .{ .int = 0 },
        .{ .int = 1 },
    }),
};
const config_seeds = [_][]const u8{
    corpus.seed("config-site.txt"),
    corpus.seed("config-env.txt"),
    corpus.seed("config-crlf.txt"),
    corpus.seed("config-bad-utf8.bin"),
    corpus.seed("empty.bin"),
};
const config_op_seeds = [_][]const u8{
    corpus.seed("config-ops.bin"),
    // target, a section other than [[env]], and a blank line.
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 5 },
        .{ .slice = "x86_64" },
        .{ .slice = "zen4" },
        .{ .int = 0 },
        .{ .eos = false },
        .{ .int = 6 },
        .{ .slice = "site" },
        .{ .slice = "" },
        .{ .int = 0 },
        .{ .eos = false },
        .{ .int = 7 },
        .{ .slice = "" },
        .{ .slice = "" },
        .{ .int = 0 },
        .{ .eos = true },
    }),
};

const flags = [_][]const u8{ "shell", "strict", "dry-run", "explain", "restore", "json", "check-submit", "check-mount", "check-revision", "require-input" };
const values = [_][]const u8{ "chain", "timeout", "syslog", "partition", "constraint", "eb-stack", "target", "repo", "site", "eessi", "modulepath", "mountinfo", "stat", "min", "compare-config", "check-config" };

fn flagOf(a: *const main.Args, name: []const u8) bool {
    if (std.mem.eql(u8, name, "shell")) return a.shell;
    if (std.mem.eql(u8, name, "strict")) return a.strict;
    if (std.mem.eql(u8, name, "dry-run")) return a.dry_run;
    if (std.mem.eql(u8, name, "explain")) return a.explain;
    if (std.mem.eql(u8, name, "restore")) return a.restore;
    if (std.mem.eql(u8, name, "json")) return a.json;
    if (std.mem.eql(u8, name, "check-submit")) return a.check_submit;
    if (std.mem.eql(u8, name, "check-mount")) return a.check_mount;
    if (std.mem.eql(u8, name, "check-revision")) return a.check_revision;
    return a.require_input;
}

fn valueOf(a: *const main.Args, name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "chain")) return a.chain;
    if (std.mem.eql(u8, name, "timeout")) return a.timeout;
    if (std.mem.eql(u8, name, "syslog")) return a.syslog;
    if (std.mem.eql(u8, name, "partition")) return a.partition;
    if (std.mem.eql(u8, name, "constraint")) return a.constraint;
    if (std.mem.eql(u8, name, "eb-stack")) return a.eb_stack;
    if (std.mem.eql(u8, name, "target")) return a.target;
    if (std.mem.eql(u8, name, "repo")) return a.repo;
    if (std.mem.eql(u8, name, "site")) return a.site;
    if (std.mem.eql(u8, name, "eessi")) return a.eessi;
    if (std.mem.eql(u8, name, "modulepath")) return a.modulepath;
    if (std.mem.eql(u8, name, "mountinfo")) return a.mountinfo;
    if (std.mem.eql(u8, name, "stat")) return a.stat;
    if (std.mem.eql(u8, name, "min")) return a.min;
    if (std.mem.eql(u8, name, "check-config")) return a.check_config;
    return a.compare_config;
}

fn listed(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

/// The argument scan that parseArgs documents: exact names, unknown tokens
/// skipped, a value option takes the next token unless that token starts
/// with a dash, and the last occurrence wins.
fn argsOracle(arena: Allocator, argv: []const []const u8) !main.Args {
    var out: main.Args = .{};
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const tok = argv[i];
        if (std.mem.eql(u8, tok, "-h") or std.mem.eql(u8, tok, "--help")) {
            out.help = true;
            continue;
        }
        if (std.mem.eql(u8, tok, "--version")) {
            out.version = true;
            continue;
        }
        if (!std.mem.startsWith(u8, tok, "--")) continue;
        const body = tok[2..];
        const eq = std.mem.indexOfScalar(u8, body, '=');
        const name = body[0 .. eq orelse body.len];
        if (listed(&flags, name)) {
            if (eq != null) continue;
            if (std.mem.eql(u8, name, "shell")) out.shell = true;
            if (std.mem.eql(u8, name, "strict")) out.strict = true;
            if (std.mem.eql(u8, name, "dry-run")) out.dry_run = true;
            if (std.mem.eql(u8, name, "explain")) out.explain = true;
            if (std.mem.eql(u8, name, "restore")) out.restore = true;
            if (std.mem.eql(u8, name, "json")) out.json = true;
            if (std.mem.eql(u8, name, "check-submit")) out.check_submit = true;
            if (std.mem.eql(u8, name, "check-mount")) out.check_mount = true;
            if (std.mem.eql(u8, name, "check-revision")) out.check_revision = true;
            if (std.mem.eql(u8, name, "require-input")) out.require_input = true;
            continue;
        }
        if (!listed(&values, name)) continue;
        var val: []const u8 = "";
        if (eq) |e| {
            val = body[e + 1 ..];
        } else if (i + 1 < argv.len and !(argv[i + 1].len > 0 and argv[i + 1][0] == '-')) {
            i += 1;
            val = argv[i];
        }
        const owned = try arena.dupe(u8, val);
        if (std.mem.eql(u8, name, "chain")) out.chain = owned;
        if (std.mem.eql(u8, name, "timeout")) out.timeout = owned;
        if (std.mem.eql(u8, name, "syslog")) out.syslog = owned;
        if (std.mem.eql(u8, name, "partition")) out.partition = owned;
        if (std.mem.eql(u8, name, "constraint")) out.constraint = owned;
        if (std.mem.eql(u8, name, "eb-stack")) out.eb_stack = owned;
        if (std.mem.eql(u8, name, "target")) out.target = owned;
        if (std.mem.eql(u8, name, "repo")) out.repo = owned;
        if (std.mem.eql(u8, name, "site")) out.site = owned;
        if (std.mem.eql(u8, name, "eessi")) out.eessi = owned;
        if (std.mem.eql(u8, name, "modulepath")) out.modulepath = owned;
        if (std.mem.eql(u8, name, "mountinfo")) out.mountinfo = owned;
        if (std.mem.eql(u8, name, "stat")) out.stat = owned;
        if (std.mem.eql(u8, name, "min")) out.min = owned;
        if (std.mem.eql(u8, name, "compare-config")) out.compare_config = owned;
        if (std.mem.eql(u8, name, "check-config")) out.check_config = owned;
    }
    return out;
}

fn expectSameArgs(a: *const main.Args, b: *const main.Args) !void {
    try testing.expectEqual(a.help, b.help);
    try testing.expectEqual(a.version, b.version);
    for (flags) |f| try testing.expectEqual(flagOf(a, f), flagOf(b, f));
    for (values) |v| {
        const x = valueOf(a, v);
        const y = valueOf(b, v);
        try testing.expectEqual(x == null, y == null);
        if (x) |xs| try testing.expectEqualStrings(xs, y.?);
    }
}

/// The canonical argv of `a`: each set flag, then each value as `--name=value`.
fn renderArgs(arena: Allocator, a: *const main.Args) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (a.help) try out.append(arena, "--help");
    if (a.version) try out.append(arena, "--version");
    for (flags) |f| if (flagOf(a, f)) try out.append(arena, try std.fmt.allocPrint(arena, "--{s}", .{f}));
    for (values) |v| if (valueOf(a, v)) |val| try out.append(arena, try std.fmt.allocPrint(arena, "--{s}={s}", .{ v, val }));
    return out.items;
}

fn checkArgs(arena: Allocator, argv: []const []const u8) !void {
    const got = try main.parseArgs(arena, argv);
    const want = try argsOracle(arena, argv);
    try expectSameArgs(&got, &want);
    const again = try main.parseArgs(arena, try renderArgs(arena, &got));
    try expectSameArgs(&got, &again);
}

fn fuzzArgs(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [max_input]u8 = undefined;
    const raw = buf[0..smith.slice(&buf)];
    var argv: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, 0);
    while (it.next()) |tok| try argv.append(a, tok);
    try checkArgs(a, argv.items);
}

test "fuzz parseArgs agrees with the documented scan and round-trips" {
    try testing.fuzz({}, fuzzArgs, .{ .corpus = &arg_seeds });
}

const ArgTok = enum { flag, flag_eq, value, value_eq, word, help, version, dash };

fn fuzzArgsStructured(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var argv: std.ArrayList([]const u8) = .empty;
    var n: usize = 0;
    while (!smith.eos() and n < 24) : (n += 1) {
        const kind = smith.value(ArgTok);
        var buf: [32]u8 = undefined;
        const payload = try a.dupe(u8, buf[0..smith.slice(&buf)]);
        const pick = payload.len;
        const tok: []const u8 = switch (kind) {
            .flag => try std.fmt.allocPrint(a, "--{s}", .{flags[pick % flags.len]}),
            .flag_eq => try std.fmt.allocPrint(a, "--{s}={s}", .{ flags[pick % flags.len], payload }),
            .value => try std.fmt.allocPrint(a, "--{s}", .{values[pick % values.len]}),
            .value_eq => try std.fmt.allocPrint(a, "--{s}={s}", .{ values[pick % values.len], payload }),
            .word => payload,
            .help => if (pick % 2 == 0) "-h" else "--help",
            .version => "--version",
            .dash => try std.fmt.allocPrint(a, "-{s}", .{payload}),
        };
        try argv.append(a, tok);
        if (kind == .value and payload.len > 0) try argv.append(a, payload);
    }
    try checkArgs(a, argv.items);
}

test "fuzz parseArgs on structured tokens" {
    try testing.fuzz({}, fuzzArgsStructured, .{ .corpus = &arg_struct_seeds });
}

fn checkTimeout(arena: Allocator, s: []const u8) !void {
    const got = main.parseTimeout(arena, s);
    if (got) |v| {
        try testing.expect(!std.math.isNan(v));
        try testing.expect(v > 0 and v <= main.timeout_max);
        const padded = try std.fmt.allocPrint(arena, " \t{s}\n ", .{s});
        const again = main.parseTimeout(arena, padded) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(v, again);
        const printed = try std.fmt.allocPrint(arena, "{d}", .{v});
        const back = main.parseTimeout(arena, printed) orelse return error.TestUnexpectedResult;
        try testing.expectEqual(v, back);
    }
}

fn fuzzTimeout(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [256]u8 = undefined;
    try checkTimeout(a, buf[0..smith.slice(&buf)]);
}

test "fuzz parseTimeout keeps an accepted value in range and round-trips" {
    try testing.fuzz({}, fuzzTimeout, .{ .corpus = &timeout_seeds });
}

fn fuzzTimeoutStructured(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const whole = smith.valueRangeAtMost(u32, 0, 3_000_000);
    const milli = smith.valueRangeAtMost(u16, 0, 999);
    const sign = smith.value(bool);
    const exp = smith.valueRangeAtMost(u8, 0, 3);
    const s = try std.fmt.allocPrint(a, "{s}{d}.{d:0>3}e{d}", .{ if (sign) "-" else "", whole, milli, exp });
    const want = @as(f64, @floatFromInt(whole)) + @as(f64, @floatFromInt(milli)) / 1000.0;
    const scale = std.math.pow(f64, 10.0, @floatFromInt(exp));
    const expect_v = want * scale;
    const got = main.parseTimeout(a, s);
    const oracle = !sign and expect_v > 0 and expect_v <= main.timeout_max;
    if (oracle) {
        const v = got orelse return error.TestUnexpectedResult;
        try testing.expect(@abs(v - expect_v) <= expect_v * 1e-9);
    } else if (sign or expect_v == 0 or expect_v > main.timeout_max + 1) {
        try testing.expect(got == null);
    }
    try checkTimeout(a, s);
}

test "fuzz parseTimeout on structured decimals against a numeric oracle" {
    try testing.fuzz({}, fuzzTimeoutStructured, .{ .corpus = &timeout_struct_seeds });
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}

fn trimBlank(s: []const u8) []const u8 {
    var lo: usize = 0;
    var hi: usize = s.len;
    while (lo < hi and isBlank(s[lo])) lo += 1;
    while (hi > lo and isBlank(s[hi - 1])) hi -= 1;
    return s[lo..hi];
}

/// The lines of bytes.splitlines restricted to CR and LF.
fn configLines(arena: Allocator, blob: []const u8) ![]const []const u8 {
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

fn unquote(v: []const u8) []const u8 {
    if (v.len >= 2 and (v[0] == '"' or v[0] == '\'') and v[v.len - 1] == v[0]) return v[1 .. v.len - 1];
    return v;
}

fn checkConfig(arena: Allocator, blob: []const u8) !void {
    var bad: std.ArrayList([]const u8) = .empty;
    const got = try main.parseConfigBytes(arena, blob, &bad);
    var want: main.Settings = .empty;
    var want_bad: std.ArrayList([]const u8) = .empty;
    for (try configLines(arena, blob)) |raw| {
        const line = trimBlank(raw);
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') break;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = trimBlank(line[0..eq]);
        const val = trimBlank(line[eq + 1 ..]);
        if (key.len == 0 or !std.unicode.utf8ValidateSlice(key)) continue;
        if (!std.unicode.utf8ValidateSlice(val)) try want_bad.append(arena, key);
        try want.put(arena, key, val);
    }
    try testing.expectEqual(want.count(), got.count());
    var it = want.iterator();
    while (it.next()) |kv| {
        const g = got.get(kv.key_ptr.*) orelse return error.TestUnexpectedResult;
        try testing.expectEqualStrings(kv.value_ptr.*, g);
    }
    try testing.expectEqual(want_bad.items.len, bad.items.len);
    for (want_bad.items, bad.items) |w, g| try testing.expectEqualStrings(w, g);

    const tail = try std.fmt.allocPrint(arena, "{s}\n[later]\nlate_key = 1\n", .{blob});
    var bad2: std.ArrayList([]const u8) = .empty;
    const later = try main.parseConfigBytes(arena, tail, &bad2);
    try testing.expectEqual(got.count(), later.count());
    try testing.expectEqual(got.get("late_key") == null, later.get("late_key") == null);
}

fn fuzzConfig(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [max_input]u8 = undefined;
    const raw = buf[0..smith.slice(&buf)];
    try checkConfig(a, raw);
    try checkRules(a, raw);
}

test "fuzz parseConfigBytes and parseEnvRules agree with a line oracle" {
    try testing.fuzz({}, fuzzConfig, .{ .corpus = &config_seeds });
}

const RuleDraft = struct {
    target: ?[]const u8 = null,
    accel: ?[]const u8 = null,
    sets: std.ArrayList(main.EnvSet) = .empty,
    unsets: std.ArrayList([]const u8) = .empty,
};

fn flushRule(arena: Allocator, out: *std.ArrayList(main.EnvRule), d: *RuleDraft) !void {
    if (d.sets.items.len > 0 or d.unsets.items.len > 0) {
        try out.append(arena, .{ .target = d.target, .accel = d.accel, .sets = d.sets.items, .unsets = d.unsets.items });
    }
    d.* = .{};
}

fn checkRules(arena: Allocator, blob: []const u8) !void {
    const got = try main.parseEnvRules(arena, blob);
    var want: std.ArrayList(main.EnvRule) = .empty;
    var d: RuleDraft = .{};
    var in_env = false;
    for (try configLines(arena, blob)) |raw| {
        const line = trimBlank(raw);
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            if (in_env) try flushRule(arena, &want, &d);
            d = .{};
            in_env = std.mem.eql(u8, line, "[[env]]");
            continue;
        }
        if (!in_env) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = trimBlank(line[0..eq]);
        const val = unquote(trimBlank(line[eq + 1 ..]));
        if (key.len == 0 or !std.unicode.utf8ValidateSlice(key)) continue;
        if (std.mem.eql(u8, key, "target")) {
            d.target = val;
        } else if (std.mem.eql(u8, key, "accel")) {
            d.accel = val;
        } else if (key.len > 4 and std.mem.startsWith(u8, key, "set.")) {
            try d.sets.append(arena, .{ .name = key[4..], .value = val });
        } else if (std.mem.eql(u8, key, "unset")) {
            var parts = std.mem.splitScalar(u8, val, ',');
            while (parts.next()) |p| {
                const name = unquote(trimBlank(p));
                if (name.len > 0) try d.unsets.append(arena, name);
            }
        } else if (key.len > 6 and std.mem.startsWith(u8, key, "unset.")) {
            if (listed(&.{ "true", "1", "yes" }, val)) try d.unsets.append(arena, key[6..]);
        }
    }
    if (in_env) try flushRule(arena, &want, &d);
    try testing.expectEqual(want.items.len, got.len);
    for (want.items, got) |w, g| {
        try testing.expect(g.sets.len > 0 or g.unsets.len > 0);
        try testing.expectEqual(w.target == null, g.target == null);
        if (w.target) |t| try testing.expectEqualStrings(t, g.target.?);
        try testing.expectEqual(w.accel == null, g.accel == null);
        if (w.accel) |t| try testing.expectEqualStrings(t, g.accel.?);
        try testing.expectEqual(w.sets.len, g.sets.len);
        for (w.sets, g.sets) |x, y| {
            try testing.expectEqualStrings(x.name, y.name);
            try testing.expectEqualStrings(x.value, y.value);
        }
        try testing.expectEqual(w.unsets.len, g.unsets.len);
        for (w.unsets, g.unsets) |x, y| try testing.expectEqualStrings(x, y);
    }
}

const ConfigOp = enum { key, comment, env_header, set, unset, target, other_header, blank };
const Ending = enum { lf, crlf, cr };

fn fuzzConfigOps(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var blob: std.ArrayList(u8) = .empty;
    var flat_keys: std.ArrayList([]const u8) = .empty;
    var in_sections = false;
    var n: usize = 0;
    while (!smith.eos() and n < 32) : (n += 1) {
        const op = smith.value(ConfigOp);
        var kb: [16]u8 = undefined;
        const key = try a.dupe(u8, kb[0..smith.slice(&kb)]);
        var vb: [16]u8 = undefined;
        const val = try a.dupe(u8, vb[0..smith.slice(&vb)]);
        const end: []const u8 = switch (smith.value(Ending)) {
            .lf => "\n",
            .crlf => "\r\n",
            .cr => "\r",
        };
        const k = try cleanName(a, key);
        const v = try cleanValue(a, val);
        var flat: ?[]const u8 = null;
        switch (op) {
            .key => {
                try blob.print(a, "{s} = {s}", .{ k, v });
                if (k.len > 0) flat = k;
            },
            .comment => try blob.print(a, "# {s}", .{v}),
            .env_header => {
                try blob.appendSlice(a, "[[env]]");
                in_sections = true;
            },
            .set => {
                try blob.print(a, "set.{s} = \"{s}\"", .{ k, v });
                flat = try std.fmt.allocPrint(a, "set.{s}", .{k});
            },
            .unset => {
                try blob.print(a, "unset = {s}", .{k});
                flat = "unset";
            },
            .target => {
                try blob.print(a, "target = {s}", .{v});
                flat = "target";
            },
            .other_header => {
                try blob.appendSlice(a, "[site]");
                in_sections = true;
            },
            .blank => {},
        }
        if (flat) |name| {
            if (!in_sections and !listed(flat_keys.items, name)) try flat_keys.append(a, name);
        }
        try blob.appendSlice(a, end);
    }
    try checkConfig(a, blob.items);
    try checkRules(a, blob.items);
    var bad: std.ArrayList([]const u8) = .empty;
    const got = try main.parseConfigBytes(a, blob.items, &bad);
    try testing.expectEqual(flat_keys.items.len, got.count());
    for (flat_keys.items) |k| try testing.expect(got.get(k) != null);
}

fn cleanName(arena: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| if (std.ascii.isAlphanumeric(c) or c == '_') try out.append(arena, c);
    return out.items;
}

fn cleanValue(arena: Allocator, s: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |c| if (c >= 0x21 and c < 0x7f and c != '"') try out.append(arena, c);
    return out.items;
}

test "fuzz configuration operation sequences" {
    try testing.fuzz({}, fuzzConfigOps, .{ .corpus = &config_op_seeds });
}

test "parseTimeout accepts the cases the Lean 4 timeout theorem states" {
    try corpus.skipWhenFuzzing();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqual(@as(?f64, 30), main.parseTimeout(a, "30"));
    try testing.expectEqual(@as(?f64, main.timeout_max), main.parseTimeout(a, main.timeout_max_text));
    try testing.expect(main.parseTimeout(a, "0") == null);
    try testing.expect(main.parseTimeout(a, "2147483.648") == null);
    try testing.expect(main.parseTimeout(a, "-1") == null);
}

test "parseArgs keeps the last value the Lean 4 argument theorem states" {
    try corpus.skipWhenFuzzing();
    const a = try main.parseArgs(testing.allocator, &.{ "--timeout=1", "--timeout=2", "--json" });
    try testing.expectEqualStrings("2", a.timeout.?);
    try testing.expect(a.json);
}

test "parseConfigBytes stops at the section the Lean 4 configuration theorem states" {
    try corpus.skipWhenFuzzing();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var bad: std.ArrayList([]const u8) = .empty;
    const got = try main.parseConfigBytes(a, "a = 1\n[[env]]\nb = 2\n", &bad);
    try testing.expectEqual(@as(usize, 1), got.count());
    try testing.expectEqualStrings("1", got.get("a").?);
    _ = text;
}

test "the argument, timeout and configuration seeds reach their parsers" {
    try corpus.skipWhenFuzzing();
    try corpus.replaySlices(&arg_seeds, max_input, fuzzArgs);
    try corpus.replay(&arg_struct_seeds, fuzzArgsStructured);
    try corpus.replaySlices(&timeout_seeds, 256, fuzzTimeout);
    try corpus.replay(&timeout_struct_seeds, fuzzTimeoutStructured);
    try corpus.replaySlices(&config_seeds, max_input, fuzzConfig);
    try corpus.replay(&config_op_seeds, fuzzConfigOps);

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    var argv: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, corpus.payload("args.bin"), 0);
    while (it.next()) |tok| try argv.append(a, tok);
    const args = try main.parseArgs(a, argv.items);
    try testing.expect(args.shell and args.json);
    try testing.expectEqualStrings("5", args.timeout.?);
    try testing.expectEqualStrings("/bin/true", args.chain.?);

    try testing.expectEqual(@as(?f64, 30), main.parseTimeout(a, corpus.payload("timeout-plain.txt")));
    try testing.expectEqual(@as(?f64, 100.05), main.parseTimeout(a, corpus.payload("timeout-padded.txt")));
    try testing.expectEqual(@as(?f64, 30), main.parseTimeout(a, corpus.payload("timeout-unicode.txt")));

    var accepted: usize = 0;
    for (timeout_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        const whole = smith.valueRangeAtMost(u32, 0, 3_000_000);
        const milli = smith.valueRangeAtMost(u16, 0, 999);
        const sign = smith.value(bool);
        const exp = smith.valueRangeAtMost(u8, 0, 3);
        const s = try std.fmt.allocPrint(a, "{s}{d}.{d:0>3}e{d}", .{ if (sign) "-" else "", whole, milli, exp });
        if (main.parseTimeout(a, s) != null) accepted += 1;
    }
    try testing.expectEqual(@as(usize, 1), accepted);

    var bad: std.ArrayList([]const u8) = .empty;
    try testing.expectEqual(@as(usize, 2), (try main.parseConfigBytes(a, corpus.payload("config-site.txt"), &bad)).count());
    try testing.expectEqual(@as(usize, 3), (try main.parseConfigBytes(a, corpus.payload("config-crlf.txt"), &bad)).count());
    _ = try main.parseConfigBytes(a, corpus.payload("config-bad-utf8.bin"), &bad);
    try testing.expectEqual(@as(usize, 1), bad.items.len);
    try testing.expectEqual(@as(usize, 2), (try main.parseEnvRules(a, corpus.payload("config-env.txt"))).len);
    try testing.expect(main.parseTimeout(a, corpus.payload("empty.bin")) == null);

    var arg_kinds: [8]bool = @splat(false);
    for (arg_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var ran = false;
        while (!smith.eos()) {
            ran = true;
            arg_kinds[@backingInt(smith.value(ArgTok))] = true;
            var buf: [32]u8 = undefined;
            _ = smith.slice(&buf);
        }
        try testing.expect(ran);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
    }
    for (arg_kinds) |hit| try testing.expect(hit);

    var refused_timeout = false;
    for (timeout_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        const whole = smith.valueRangeAtMost(u32, 0, 3_000_000);
        const milli = smith.valueRangeAtMost(u16, 0, 999);
        const sign = smith.value(bool);
        const exp = smith.valueRangeAtMost(u8, 0, 3);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
        const scale = std.math.pow(f64, 10.0, @floatFromInt(exp));
        const expect_v = (@as(f64, @floatFromInt(whole)) + @as(f64, @floatFromInt(milli)) / 1000.0) * scale;
        if (sign or expect_v == 0 or expect_v > main.timeout_max) refused_timeout = true;
    }
    try testing.expect(accepted == 1 and refused_timeout);

    var config_ops: [8]bool = @splat(false);
    var endings: [3]bool = @splat(false);
    for (config_op_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var ran = false;
        while (!smith.eos()) {
            ran = true;
            config_ops[@backingInt(smith.value(ConfigOp))] = true;
            var key_buf: [16]u8 = undefined;
            _ = smith.slice(&key_buf);
            var val_buf: [16]u8 = undefined;
            _ = smith.slice(&val_buf);
            endings[@backingInt(smith.value(Ending))] = true;
        }
        try testing.expect(ran);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
    }
    for (config_ops) |hit| try testing.expect(hit);
    for (endings) |hit| try testing.expect(hit);
}
