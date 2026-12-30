//! The read-only explanation of the guard decision.
const std = @import("std");
const common = @import("zig_common");
const guard = @import("guard.zig");
const jsonline = @import("jsonline.zig");
const text = @import("text.zig");

const json = common.json;
const Allocator = std.mem.Allocator;
const Py = json.Py;

/// The module-stack action of a guard decision.
pub const Stack = enum { reload, keep };

/// The action `decide` reaches once the targets are known.
/// A matching target is kept.
/// A differing target is reloaded only when the restore can be carried out.
/// Anything else keeps the stack the task arrived with.
pub fn guardAction(same: bool, restore_ready: bool) Stack {
    if (same or !restore_ready) return .keep;
    return .reload;
}

/// The action `--explain` prints.
/// It is the action `guardAction` reaches for the same inputs.
pub fn explainAction(same: bool, restore_ready: bool) Stack {
    return guardAction(same, restore_ready);
}

/// EX_CONFIG from sysexits.h.
/// `--strict` uses it when the decision is `failed`, for `--explain` and for `--dry-run`.
pub const strict_failure_exit: u8 = 78;

/// The exit status of `--explain`.
/// A failed decision with `--strict` exits 78, as `--dry-run --strict` does.
/// Every other explanation exits 0, including `--explain` together with `--shell`, `--dry-run` or `--check-submit`.
pub fn explainExit(strict: bool, kind: guard.Kind) u8 {
    if (strict and kind == .failed) return strict_failure_exit;
    return 0;
}

/// The recorded and detected targets and the stack action `--explain` prints.
pub const View = struct {
    recorded: []const u8,
    detected: []const u8,
    recorded_accel: []const u8,
    detected_accel: []const u8,
    stack: Stack,
};

/// The explanation of a read-only decision.
/// `recorded_env` is `EESSI_SOFTWARE_SUBDIR` when the decision did not record a CPU target, and `recorded_accel_env` is `EESSI_ACCEL_SUBDIR` when it did not record an accelerator target.
pub fn viewOf(d: guard.DryRunDecision, recorded_env: []const u8, recorded_accel_env: []const u8) View {
    const restore_ready = d.kind == .reloaded;
    const same = d.kind == .noop or d.kind == .skip;
    return .{
        .recorded = if (d.was_cpu.len > 0) d.was_cpu else recorded_env,
        .detected = d.now_cpu,
        .recorded_accel = if (d.was_accel.len > 0) d.was_accel else recorded_accel_env,
        .detected_accel = d.now_accel,
        .stack = explainAction(same, restore_ready),
    };
}

fn shown(arena: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (s.len == 0) return "none";
    return text.oneLine(arena, s, 500);
}

/// Text of `--explain`, one `key: value` line for each fact.
pub fn renderText(arena: Allocator, v: View) Allocator.Error![]u8 {
    return std.fmt.allocPrint(arena, "recorded: {s}\ndetected: {s}\nrecorded_accel: {s}\ndetected_accel: {s}\nstack: {s}\n", .{
        try shown(arena, v.recorded),
        try shown(arena, v.detected),
        try shown(arena, v.recorded_accel),
        try shown(arena, v.detected_accel),
        @tagName(v.stack),
    });
}

fn pyTarget(arena: Allocator, s: []const u8) Allocator.Error!Py {
    if (s.len == 0) return .null;
    return .{ .str = try text.oneLine(arena, s, 500) };
}

/// One JSON document of `--explain`, with kind `explain` and `schema_version` 1.
pub fn renderJson(arena: Allocator, v: View) Allocator.Error![]u8 {
    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "detected", .value = try pyTarget(arena, v.detected) });
    try top.append(arena, .{ .key = "detected_accel", .value = try pyTarget(arena, v.detected_accel) });
    try top.append(arena, .{ .key = "kind", .value = Py.s("explain") });
    try top.append(arena, .{ .key = "recorded", .value = try pyTarget(arena, v.recorded) });
    try top.append(arena, .{ .key = "recorded_accel", .value = try pyTarget(arena, v.recorded_accel) });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = 1 } });
    try top.append(arena, .{ .key = "stack", .value = Py.s(@tagName(v.stack)) });
    const pretty = try json.dumps(arena, .{ .dict = top.items }, 0, true);
    const compact = try jsonline.compactJsonLine(arena, pretty);
    const line = try jsonline.pythonJsonCommas(arena, compact);
    return std.fmt.allocPrint(arena, "{s}\n", .{line});
}

test "explainExit is 78 only for a failed decision with strict" {
    try std.testing.expectEqual(strict_failure_exit, explainExit(true, .failed));
    try std.testing.expectEqual(@as(u8, 0), explainExit(false, .failed));
    try std.testing.expectEqual(@as(u8, 0), explainExit(true, .reloaded));
    try std.testing.expectEqual(@as(u8, 0), explainExit(true, .noop));
    try std.testing.expectEqual(@as(u8, 0), explainExit(true, .skip));
}

test "explainAction is guardAction" {
    const cases = [_]struct { same: bool, ready: bool, stack: Stack }{
        .{ .same = false, .ready = true, .stack = .reload },
        .{ .same = true, .ready = false, .stack = .keep },
        .{ .same = false, .ready = false, .stack = .keep },
        .{ .same = true, .ready = true, .stack = .keep },
    };
    for (cases) |case| {
        try std.testing.expectEqual(case.stack, guardAction(case.same, case.ready));
        try std.testing.expectEqual(guardAction(case.same, case.ready), explainAction(case.same, case.ready));
    }
}

test "viewOf reports reload, keep, and the recorded environment" {
    const reload = viewOf(.{ .kind = .reloaded, .was_cpu = "x86_64/amd/zen4", .now_cpu = "x86_64/amd/zen2" }, "", "");
    try std.testing.expectEqual(Stack.reload, reload.stack);
    try std.testing.expectEqualStrings("x86_64/amd/zen4", reload.recorded);
    try std.testing.expectEqualStrings("x86_64/amd/zen2", reload.detected);

    const keep = viewOf(.{ .kind = .noop, .was_cpu = "x86_64/amd/zen2", .now_cpu = "x86_64/amd/zen2" }, "", "");
    try std.testing.expectEqual(Stack.keep, keep.stack);

    const failed = viewOf(.{ .kind = .failed, .was_cpu = "x86_64/amd/zen4", .now_cpu = "x86_64/amd/zen2" }, "", "");
    try std.testing.expectEqual(Stack.keep, failed.stack);

    const skipped = viewOf(.{ .kind = .skip }, "x86_64/amd/zen4", "");
    try std.testing.expectEqualStrings("x86_64/amd/zen4", skipped.recorded);
    try std.testing.expectEqual(Stack.keep, skipped.stack);

    const off = viewOf(.{ .kind = .skip }, "x86_64/amd/zen4", "nvidia/cc80");
    try std.testing.expectEqualStrings("x86_64/amd/zen4", off.recorded);
    try std.testing.expectEqualStrings("nvidia/cc80", off.recorded_accel);
    try std.testing.expectEqualStrings("", off.detected);
    try std.testing.expectEqualStrings("", off.detected_accel);
    try std.testing.expectEqual(Stack.keep, off.stack);

    const pinned = viewOf(.{ .kind = .skip, .was_cpu = "x86_64/amd/zen4" }, "ignored", "nvidia/cc80");
    try std.testing.expectEqualStrings("x86_64/amd/zen4", pinned.recorded);
    try std.testing.expectEqualStrings("nvidia/cc80", pinned.recorded_accel);

    const known = viewOf(.{ .kind = .noop, .was_cpu = "x86_64/amd/zen2", .now_cpu = "x86_64/amd/zen2", .was_accel = "nvidia/cc80", .now_accel = "nvidia/cc90" }, "", "other");
    try std.testing.expectEqualStrings("nvidia/cc80", known.recorded_accel);
    try std.testing.expectEqualStrings("nvidia/cc90", known.detected_accel);
}

test "renderText and renderJson" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const v = viewOf(.{ .kind = .noop, .was_cpu = "x86_64/amd/zen2", .now_cpu = "x86_64/amd/zen2" }, "", "");
    const text_out = try renderText(arena, v);
    try std.testing.expectEqualStrings(
        "recorded: x86_64/amd/zen2\ndetected: x86_64/amd/zen2\nrecorded_accel: none\ndetected_accel: none\nstack: keep\n",
        text_out,
    );
    const json_out = try renderJson(arena, v);
    try std.testing.expectEqualStrings(
        "{\"detected\": \"x86_64/amd/zen2\", \"detected_accel\": null, \"kind\": \"explain\", \"recorded\": \"x86_64/amd/zen2\", \"recorded_accel\": null, \"schema_version\": 1, \"stack\": \"keep\"}\n",
        json_out,
    );
}
