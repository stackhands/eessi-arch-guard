//! `--compare-config` reports each field that differs between the guard
//! decision under the configuration in use and the decision under another
//! file. The comparison writes no cache and no state.
const std = @import("std");
const common = @import("zig_common");
const guard = @import("guard.zig");
const envmap = @import("envmap.zig");
const jsonout = @import("jsonout.zig");
const jsonline = @import("jsonline.zig");

const json = common.json;
const Allocator = std.mem.Allocator;
const Py = json.Py;

const decision_fields = [_][]const u8{
    "decision",
    "was",
    "now",
    "was_accel",
    "now_accel",
    "compare_accel",
    "pin",
    "eessi",
    "modules",
    "marker",
    "detail",
    "message",
    "cause",
    "reload_needed",
    "exit",
};

/// One field whose value differs between the configuration in use and `FILE`.
pub const Diff = struct {
    field: []const u8,
    in_use: ?[]const u8,
    file: ?[]const u8,
};

/// The `exit_semantic` word for an exit status of `--compare-config`.
fn exitSemantic(code: u8) []const u8 {
    return switch (code) {
        0 => "ok",
        1 => "differs",
        else => "invalid",
    };
}

fn nonempty(s: []const u8) ?[]const u8 {
    return if (s.len == 0) null else s;
}

fn flat(arena: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.mem.findAny(u8, s, "\n\r\x00") == null) return s;
    var buf: std.ArrayList(u8) = .empty;
    for (s) |c| try buf.append(arena, if (c == '\n' or c == '\r' or c == 0) ' ' else c);
    return buf.items;
}

fn optFlat(arena: Allocator, s: ?[]const u8) Allocator.Error!?[]const u8 {
    const v = s orelse return null;
    return try flat(arena, v);
}

/// The cause of a skipped or failed guard decision.
/// `skipCause` names a skip. A failure's cause is the marker text after `->`.
fn causeOf(d: guard.DryRunDecision) ?[]const u8 {
    if (d.kind == .skip) return jsonout.skipCause(d.detail);
    if (d.kind == .failed and d.marker.len > 0) {
        if (std.mem.find(u8, d.marker, "->")) |at| return d.marker[at + 2 ..];
    }
    return null;
}

/// Whether a SIGTERM stopped the evaluation of `d`. Such a decision says
/// nothing about its configuration, so the comparison exits 2 without a
/// result.
pub fn terminated(d: guard.DryRunDecision) bool {
    return d.kind == .failed and std.mem.endsWith(u8, d.marker, "->terminated");
}

fn decisionValue(arena: Allocator, d: guard.DryRunDecision, strict: bool, name: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, name, "decision")) return try flat(arena, @tagName(d.kind));
    if (std.mem.eql(u8, name, "was")) return try optFlat(arena, nonempty(d.was_cpu));
    if (std.mem.eql(u8, name, "now")) return try optFlat(arena, nonempty(d.now_cpu));
    if (std.mem.eql(u8, name, "was_accel")) return try optFlat(arena, nonempty(d.was_accel));
    if (std.mem.eql(u8, name, "now_accel")) return try optFlat(arena, nonempty(d.now_accel));
    if (std.mem.eql(u8, name, "compare_accel")) return if (d.compare_accel) "true" else "false";
    if (std.mem.eql(u8, name, "pin")) return try optFlat(arena, nonempty(d.pin));
    if (std.mem.eql(u8, name, "eessi")) return try optFlat(arena, nonempty(d.eessi));
    if (std.mem.eql(u8, name, "modules")) {
        if (d.modules.len == 0) return null;
        return try flat(arena, try std.mem.join(arena, " ", d.modules));
    }
    if (std.mem.eql(u8, name, "marker")) return try optFlat(arena, nonempty(d.marker));
    if (std.mem.eql(u8, name, "detail")) return try optFlat(arena, d.detail);
    if (std.mem.eql(u8, name, "message")) return try optFlat(arena, d.message);
    if (std.mem.eql(u8, name, "cause")) return try optFlat(arena, causeOf(d));
    if (std.mem.eql(u8, name, "reload_needed")) return if (jsonout.reloadNeeded(d.kind)) "true" else "false";
    if (std.mem.eql(u8, name, "exit")) return if (strict and d.kind == .failed) "78" else "0";
    return null;
}

// A removal is a null value and is rendered as the word unset.
// A stored value that is that same word is a different change, so equality reads the stored value.
fn envSame(left: envmap.Changes, right: envmap.Changes, key: []const u8) bool {
    const left_change = left.get(key) orelse return right.get(key) == null;
    const right_change = right.get(key) orelse return false;
    if (left_change) |left_value| {
        const right_value = right_change orelse return false;
        return std.mem.eql(u8, left_value, right_value);
    }
    return right_change == null;
}

fn envValue(arena: Allocator, changes: envmap.Changes, key: []const u8) Allocator.Error!?[]const u8 {
    const found = changes.get(key) orelse return null;
    if (found) |v| return try flat(arena, v);
    return "unset";
}

fn fieldValue(arena: Allocator, d: guard.DryRunDecision, changes: envmap.Changes, strict: bool, name: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.startsWith(u8, name, "env.")) return try envValue(arena, changes, name["env.".len..]);
    return try decisionValue(arena, d, strict, name);
}

fn appendKeys(arena: Allocator, list: *std.ArrayList([]const u8), changes: envmap.Changes) Allocator.Error!void {
    var it = changes.iterator();
    while (it.next()) |kv| try list.append(arena, kv.key_ptr.*);
}

fn lessName(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn optEq(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null and b == null) return true;
    if (a == null or b == null) return false;
    return std.mem.eql(u8, a.?, b.?);
}

/// The decision fields whose values differ, decision fields first and then
/// environment names in byte order.
/// An environment field is compared by its stored change, so a value of
/// `unset` differs from a removal, and a removal is still written as `unset`.
pub fn diffDecision(
    arena: Allocator,
    left_d: guard.DryRunDecision,
    left_c: envmap.Changes,
    right_d: guard.DryRunDecision,
    right_c: envmap.Changes,
    strict: bool,
) Allocator.Error![]Diff {
    var names: std.ArrayList([]const u8) = .empty;
    for (decision_fields) |name| try names.append(arena, name);
    var keys: std.ArrayList([]const u8) = .empty;
    try appendKeys(arena, &keys, left_c);
    try appendKeys(arena, &keys, right_c);
    std.mem.sort([]const u8, keys.items, {}, lessName);
    var prev: ?[]const u8 = null;
    for (keys.items) |key| {
        if (prev) |p| if (std.mem.eql(u8, p, key)) continue;
        prev = key;
        try names.append(arena, try std.fmt.allocPrint(arena, "env.{s}", .{key}));
    }
    var diffs: std.ArrayList(Diff) = .empty;
    for (names.items) |name| {
        if (std.mem.startsWith(u8, name, "env.")) {
            const key = name["env.".len..];
            if (envSame(left_c, right_c, key)) continue;
            try diffs.append(arena, .{
                .field = name,
                .in_use = try envValue(arena, left_c, key),
                .file = try envValue(arena, right_c, key),
            });
            continue;
        }
        const in_use = try fieldValue(arena, left_d, left_c, strict, name);
        const file = try fieldValue(arena, right_d, right_c, strict, name);
        if (optEq(in_use, file)) continue;
        try diffs.append(arena, .{ .field = name, .in_use = in_use, .file = file });
    }
    return diffs.items;
}

/// One line per differing field, `field: in_use -> file`, with an absent
/// value written as `none`.
pub fn renderText(arena: Allocator, diffs: []const Diff) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (diffs) |d| {
        try out.print(arena, "{s}: {s} -> {s}\n", .{ d.field, d.in_use orelse "none", d.file orelse "none" });
    }
    return out.items;
}

/// The `--compare-config --json` document for `diffs`.
pub fn renderJson(arena: Allocator, diffs: []const Diff, status: u8, message: ?[]const u8) Allocator.Error![]u8 {
    var list: std.ArrayList(Py) = .empty;
    for (diffs) |d| {
        var obj: std.ArrayList(Py.Entry) = .empty;
        try obj.append(arena, .{ .key = "field", .value = Py.s(d.field) });
        try obj.append(arena, .{ .key = "file", .value = Py.opt(d.file) });
        try obj.append(arena, .{ .key = "in_use", .value = Py.opt(d.in_use) });
        try list.append(arena, .{ .dict = obj.items });
    }
    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "diffs", .value = .{ .list = list.items } });
    try top.append(arena, .{ .key = "exit", .value = .{ .int = status } });
    try top.append(arena, .{ .key = "exit_semantic", .value = Py.s(exitSemantic(status)) });
    try top.append(arena, .{ .key = "kind", .value = Py.s("compare-config") });
    try top.append(arena, .{ .key = "message", .value = Py.opt(message) });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = jsonout.schema_version } });
    const pretty = try json.dumps(arena, .{ .dict = top.items }, 0, true);
    const compact = try jsonline.compactJsonLine(arena, pretty);
    const line = try jsonline.pythonJsonCommas(arena, compact);
    return try std.fmt.allocPrint(arena, "{s}\n", .{line});
}

fn noopDecision() guard.DryRunDecision {
    return .{
        .kind = .noop,
        .was_cpu = "x86_64/amd/zen2",
        .now_cpu = "x86_64/amd/zen2",
        .detail = "target already matches this node",
    };
}

test "identical decisions produce no differing field" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const d = noopDecision();
    const diffs = try diffDecision(a, d, .empty, d, .empty, false);
    try std.testing.expectEqual(@as(usize, 0), diffs.len);
    const text = try renderText(a, diffs);
    try std.testing.expectEqualStrings("", text);
    const doc = try renderJson(a, diffs, 0, null);
    try std.testing.expectEqualStrings(
        "{\"diffs\": [], \"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"compare-config\", \"message\": null, \"schema_version\": 1}\n",
        doc,
    );
}

test "a set that one configuration adds is a differing field" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const d = noopDecision();
    var right: envmap.Changes = .empty;
    try right.put(a, "UCX_TLS", "rc,sm,self");
    const diffs = try diffDecision(a, d, .empty, d, right, false);
    try std.testing.expectEqual(@as(usize, 1), diffs.len);
    try std.testing.expectEqualStrings("env.UCX_TLS", diffs[0].field);
    try std.testing.expect(diffs[0].in_use == null);
    try std.testing.expectEqualStrings("rc,sm,self", diffs[0].file.?);
    const text = try renderText(a, diffs);
    try std.testing.expectEqualStrings("env.UCX_TLS: none -> rc,sm,self\n", text);
    const doc = try renderJson(a, diffs, 1, null);
    try std.testing.expectEqualStrings(
        "{\"diffs\": [{\"field\": \"env.UCX_TLS\", \"file\": \"rc,sm,self\", \"in_use\": null}], \"exit\": 1, \"exit_semantic\": \"differs\", \"kind\": \"compare-config\", \"message\": null, \"schema_version\": 1}\n",
        doc,
    );
}

test "a different decision kind is a differing field" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const left = noopDecision();
    const right: guard.DryRunDecision = .{ .kind = .skip, .detail = "EESSI is not loaded" };
    const diffs = try diffDecision(a, left, .empty, right, .empty, false);
    try std.testing.expect(diffs.len >= 2);
    try std.testing.expectEqualStrings("decision", diffs[0].field);
    try std.testing.expectEqualStrings("noop", diffs[0].in_use.?);
    try std.testing.expectEqualStrings("skip", diffs[0].file.?);
}

test "only a decision a SIGTERM stopped is terminated" {
    const stopped: guard.DryRunDecision = .{ .kind = .failed, .was_cpu = "x86_64/amd/zen2", .marker = "x86_64/amd/zen2->terminated" };
    try std.testing.expect(terminated(stopped));
    const timed_out: guard.DryRunDecision = .{ .kind = .failed, .was_cpu = "x86_64/amd/zen2", .marker = "x86_64/amd/zen2->timeout" };
    try std.testing.expect(!terminated(timed_out));
    try std.testing.expect(!terminated(noopDecision()));
    const skipped: guard.DryRunDecision = .{ .kind = .skip, .marker = "x86_64/amd/zen2->terminated", .detail = "EESSI is not loaded" };
    try std.testing.expect(!terminated(skipped));
}

test "an unset and a strict failure are differing fields" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const left: guard.DryRunDecision = .{ .kind = .failed, .marker = "zen2->restore-failed", .message = "left as it was" };
    const right = noopDecision();
    var left_c: envmap.Changes = .empty;
    try left_c.put(a, "EESSI_ARCH_GUARD_FAILED", null);
    const diffs = try diffDecision(a, left, left_c, right, .empty, true);
    var saw_exit = false;
    var saw_unset = false;
    for (diffs) |d| {
        if (std.mem.eql(u8, d.field, "exit")) {
            saw_exit = true;
            try std.testing.expectEqualStrings("78", d.in_use.?);
            try std.testing.expectEqualStrings("0", d.file.?);
        }
        if (std.mem.eql(u8, d.field, "env.EESSI_ARCH_GUARD_FAILED")) {
            saw_unset = true;
            try std.testing.expectEqualStrings("unset", d.in_use.?);
            try std.testing.expect(d.file == null);
        }
    }
    try std.testing.expect(saw_exit);
    try std.testing.expect(saw_unset);
}

test "a value of unset differs from removing the variable" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const d = noopDecision();
    var set_unset: envmap.Changes = .empty;
    try set_unset.put(a, "FOO", "unset");
    var removed: envmap.Changes = .empty;
    try removed.put(a, "FOO", null);
    const diffs = try diffDecision(a, d, set_unset, d, removed, false);
    try std.testing.expectEqual(@as(usize, 1), diffs.len);
    try std.testing.expectEqualStrings("env.FOO", diffs[0].field);
    try std.testing.expectEqualStrings("unset", diffs[0].in_use.?);
    try std.testing.expectEqualStrings("unset", diffs[0].file.?);
    const text = try renderText(a, diffs);
    try std.testing.expectEqualStrings("env.FOO: unset -> unset\n", text);
    var again: envmap.Changes = .empty;
    try again.put(a, "FOO", "unset");
    const same_value = try diffDecision(a, d, set_unset, d, again, false);
    try std.testing.expectEqual(@as(usize, 0), same_value.len);
    const same_removal = try diffDecision(a, d, removed, d, removed, false);
    try std.testing.expectEqual(@as(usize, 0), same_removal.len);
}
