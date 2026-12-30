//! `--check-config` reports each line of a configuration file that the guard
//! or the site package ignores or refuses.
//! The check reads the bytes it is given and writes no state.
const std = @import("std");
const common = @import("zig_common");
const main = @import("main.zig");
const text = @import("text.zig");
const syslog = @import("syslog.zig");
const jsonout = @import("jsonout.zig");
const jsonline = @import("jsonline.zig");

const json = common.json;
const Allocator = std.mem.Allocator;
const Py = json.Py;

/// Why a configuration line is reported.
pub const Reason = enum {
    no_equals,
    empty_key,
    key_not_utf8,
    unknown_key,
    duplicate_key,
    value_not_utf8,
    bad_value,
    unknown_section,
    ignored_section_line,
    invalid_variable,
    protected_variable,
    line_too_long,
    empty_env_block,

    /// The sentence `--check-config` prints for this reason.
    pub fn sentence(self: Reason) []const u8 {
        return switch (self) {
            .no_equals => "no equals sign on this line",
            .empty_key => "empty key",
            .key_not_utf8 => "key is not UTF-8",
            .unknown_key => "unknown key",
            .duplicate_key => "duplicate key",
            .value_not_utf8 => "value is not UTF-8",
            .bad_value => "invalid value",
            .unknown_section => "unknown section",
            .ignored_section_line => "line in an unknown section",
            .invalid_variable => "invalid variable name",
            .protected_variable => "protected variable",
            .line_too_long => "prolog line longer than 4094 bytes",
            .empty_env_block => "empty [[env]] block",
        };
    }
};

/// One reported line of a configuration file.
pub const Finding = struct {
    /// The line number, counted from 1.
    line: usize,
    /// Why this line is reported.
    reason: Reason,
};

/// The keys `share/lmod/SitePackage.lua` reads from the same file.
pub const site_package_keys = [_][]const u8{ "hide_toolchains", "warn_accel_mismatch", "usage_tracking" };

const guard_keys = [_][]const u8{ "chain", "timeout", "syslog", "syslog_all", "syslog_pen", "eb_stack" };
const submit_prefixes = [_][]const u8{ "submit_target.partition.", "submit_target.constraint." };

fn strip(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
}

fn unquote(v: []const u8) []const u8 {
    if (v.len >= 2 and (v[0] == '"' or v[0] == '\'') and v[v.len - 1] == v[0]) return v[1 .. v.len - 1];
    return v;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn inListIgnoreCase(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.ascii.eqlIgnoreCase(x, s)) return true;
    return false;
}

fn submitName(key: []const u8) ?[]const u8 {
    for (submit_prefixes) |prefix| {
        if (std.mem.startsWith(u8, key, prefix)) return key[prefix.len..];
    }
    return null;
}

fn selectorOk(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '.' and ch != '+' and ch != '-') return false;
    }
    return true;
}

fn submitTargetOk(target: []const u8) bool {
    if (target.len == 0 or !eql(text.pyStrip(target), target)) return false;
    for (target) |ch| if (ch >= 'A' and ch <= 'Z') return false;
    return text.safeRelSubdir(target);
}

/// Whether `key` is a top-level key of the guard or of the site package.
pub fn knownKey(key: []const u8) bool {
    if (text.inList(&guard_keys, key) or text.inList(&site_package_keys, key)) return true;
    const name = submitName(key) orelse return false;
    return selectorOk(name);
}

/// Whether `value` is one the guard or the site package uses for `key`.
/// An empty `chain`, `syslog`, `syslog_pen` or `eb_stack` is unset, as the guard reads it.
/// `chain` is checked for an absolute path only, so a draft can be checked on another host.
pub fn valueOk(arena: Allocator, key: []const u8, value: []const u8) bool {
    if (eql(key, "timeout")) return main.parseTimeout(arena, value) != null;
    if (eql(key, "chain")) return value.len == 0 or (value[0] == '/' and !text.hasLineBreakOrNul(value));
    if (eql(key, "syslog")) return value.len == 0 or syslog.parseTarget(value) != null;
    if (eql(key, "syslog_all")) return text.inList(&.{ "", "0", "1", "true", "false", "yes", "no" }, value);
    if (eql(key, "syslog_pen")) return value.len == 0 or syslog.parsePen(arena, value) != null;
    if (eql(key, "eb_stack")) return !text.hasLineBreakOrNul(value);
    if (eql(key, "hide_toolchains")) return !text.hasLineBreakOrNul(value);
    if (eql(key, "warn_accel_mismatch")) return text.inList(&.{ "", "0", "1", "true", "false", "on", "off" }, value);
    if (eql(key, "usage_tracking")) return inListIgnoreCase(&.{ "", "0", "1", "true", "false", "on", "off", "yes", "no" }, value);
    return submitTargetOk(value);
}

fn variableReason(name: []const u8) ?Reason {
    if (!text.envName(name)) return .invalid_variable;
    if (text.neverTouch(name)) return .protected_variable;
    return null;
}

fn unsetReason(name: []const u8) ?Reason {
    if (variableReason(name)) |r| return r;
    if (!text.prologUnsetFits(name)) return .line_too_long;
    return null;
}

const Seen = std.StringArrayHashMapUnmanaged(void);

fn repeated(arena: Allocator, seen: *Seen, key: []const u8) Allocator.Error!bool {
    const slot = try seen.getOrPut(arena, key);
    return slot.found_existing;
}

const Block = struct {
    header: usize = 0,
    at: usize = 0,
    acts: bool = false,
    seen: Seen = .empty,
};

fn closeBlock(arena: Allocator, out: *std.ArrayList(Finding), block: *const Block) Allocator.Error!void {
    if (block.acts) return;
    try out.insert(arena, block.at, .{ .line = block.header, .reason = .empty_env_block });
}

fn sitePackageKey(key: []const u8) bool {
    return text.inList(&site_package_keys, key);
}

fn topReason(arena: Allocator, seen: *Seen, key: []const u8, value: []const u8) Allocator.Error!?Reason {
    const dup = try repeated(arena, seen, key);
    if (!knownKey(key)) return if (dup) .duplicate_key else .unknown_key;
    if (!std.unicode.utf8ValidateSlice(value)) return .value_not_utf8;
    if (!valueOk(arena, key, value)) return .bad_value;
    if (dup) return .duplicate_key;
    return null;
}

fn envReason(arena: Allocator, block: *Block, key: []const u8, raw: []const u8) Allocator.Error!?Reason {
    const val = unquote(raw);
    if (eql(key, "target") or eql(key, "accel")) {
        const dup = try repeated(arena, &block.seen, key);
        if (val.len == 0 or text.hasLineBreakOrNul(val)) return .bad_value;
        if (dup) return .duplicate_key;
        return null;
    }
    if (std.mem.startsWith(u8, key, "set.")) {
        const name = key["set.".len..];
        if (name.len > 0) block.acts = true;
        const dup = try repeated(arena, &block.seen, key);
        if (variableReason(name)) |r| return r;
        if (!text.valueEmitOk(val, false)) return .bad_value;
        if (!text.prologExportFits(name, val)) return .line_too_long;
        if (dup) return .duplicate_key;
        return null;
    }
    if (eql(key, "unset")) {
        var found: ?Reason = null;
        var named = false;
        var parts = std.mem.splitScalar(u8, val, ',');
        while (parts.next()) |part| {
            const name = unquote(strip(part));
            if (name.len == 0) continue;
            named = true;
            if (found == null) found = unsetReason(name);
        }
        if (!named) return .bad_value;
        block.acts = true;
        return found;
    }
    if (std.mem.startsWith(u8, key, "unset.")) {
        const name = key["unset.".len..];
        const on = text.inList(&.{ "true", "1", "yes" }, val);
        if (name.len > 0 and on) block.acts = true;
        const dup = try repeated(arena, &block.seen, key);
        if (unsetReason(name)) |r| return r;
        if (!on and !text.inList(&.{ "false", "0", "no" }, val)) return .bad_value;
        if (dup) return .duplicate_key;
        return null;
    }
    return .unknown_key;
}

/// Each line of `blob` that `parseConfigBytes`, `parseEnvRules`, `applyEnvRules` or
/// the site package ignores or refuses, in line order.
/// A site package key is read on every line, as `SitePackage.conf_value` reads the whole file.
/// A refused value is reported ahead of a duplicate key.
/// A line has at most one finding.
/// Line ends are those of `parseConfigBytes`: LF, CR and CRLF.
pub fn checkConfigBytes(arena: Allocator, blob: []const u8) Allocator.Error![]const Finding {
    var out: std.ArrayList(Finding) = .empty;
    var seen: Seen = .empty;
    var block: Block = .{};
    var section: enum { top, env, other } = .top;
    var number: usize = 0;
    var i: usize = 0;
    while (i < blob.len) {
        var j = i;
        while (j < blob.len and blob[j] != '\n' and blob[j] != '\r') j += 1;
        const raw = blob[i..j];
        i = if (j + 1 < blob.len and blob[j] == '\r' and blob[j + 1] == '\n') j + 2 else j + 1;
        number += 1;
        const line = strip(raw);
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            if (section == .env) try closeBlock(arena, &out, &block);
            if (eql(line, "[[env]]")) {
                section = .env;
                block = .{ .header = number, .at = out.items.len };
            } else {
                section = .other;
                try out.append(arena, .{ .line = number, .reason = .unknown_section });
            }
            continue;
        }
        const reason: ?Reason = reason: {
            const eq = std.mem.findScalar(u8, line, '=') orelse break :reason if (section == .other) .ignored_section_line else .no_equals;
            const key = strip(line[0..eq]);
            const value = strip(line[eq + 1 ..]);
            if (sitePackageKey(key)) break :reason try topReason(arena, &seen, key, value);
            if (section == .other) break :reason .ignored_section_line;
            if (key.len == 0) break :reason .empty_key;
            if (!std.unicode.utf8ValidateSlice(key)) break :reason .key_not_utf8;
            if (section == .env) break :reason try envReason(arena, &block, key, value);
            break :reason try topReason(arena, &seen, key, value);
        };
        if (reason) |r| try out.append(arena, .{ .line = number, .reason = r });
    }
    if (section == .env) try closeBlock(arena, &out, &block);
    return out.items;
}

/// 0 when `findings` is empty and 1 otherwise.
pub fn exitStatus(findings: []const Finding) u8 {
    return if (findings.len == 0) 0 else 1;
}

/// One `line N: reason` line for each finding.
pub fn renderText(arena: Allocator, findings: []const Finding) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (findings) |f| try out.print(arena, "line {d}: {s}\n", .{ f.line, f.reason.sentence() });
    return out.items;
}

fn exitSemantic(code: u8) []const u8 {
    return switch (code) {
        0 => "ok",
        1 => "findings",
        else => "invalid",
    };
}

/// The `--check-config --json` document, one line with `schema_version` 1.
pub fn renderJson(arena: Allocator, findings: []const Finding, status: u8, message: ?[]const u8) Allocator.Error![]u8 {
    var list: std.ArrayList(Py) = .empty;
    for (findings) |f| {
        var obj: std.ArrayList(Py.Entry) = .empty;
        try obj.append(arena, .{ .key = "line", .value = .{ .int = @intCast(f.line) } });
        try obj.append(arena, .{ .key = "reason", .value = Py.s(f.reason.sentence()) });
        try list.append(arena, .{ .dict = obj.items });
    }
    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "exit", .value = .{ .int = status } });
    try top.append(arena, .{ .key = "exit_semantic", .value = Py.s(exitSemantic(status)) });
    try top.append(arena, .{ .key = "findings", .value = .{ .list = list.items } });
    try top.append(arena, .{ .key = "kind", .value = Py.s("check-config") });
    try top.append(arena, .{ .key = "message", .value = Py.opt(message) });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = jsonout.schema_version } });
    const pretty = try json.dumps(arena, .{ .dict = top.items }, 0, true);
    const compact = try jsonline.compactJsonLine(arena, pretty);
    const line = try jsonline.pythonJsonCommas(arena, compact);
    return try std.fmt.allocPrint(arena, "{s}\n", .{line});
}

fn expectFindings(blob: []const u8, want: []const Finding) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const got = try checkConfigBytes(arena_state.allocator(), blob);
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try std.testing.expectEqual(w.line, g.line);
        try std.testing.expectEqual(w.reason, g.reason);
    }
}

test "a clean configuration has no findings" {
    try expectFindings(
        \\# /etc/eessi-arch-guard.conf
        \\chain = /etc/slurm/task_prolog.site
        \\timeout = 60
        \\syslog = journald
        \\syslog_all = 1
        \\syslog_pen = 32473
        \\eb_stack = /opt/bin/eb-stack
        \\submit_target.partition.cpu = x86_64/amd/zen4
        \\submit_target.constraint.zen4 = x86_64/amd/zen4
        \\
        \\[[env]]
        \\target = x86_64/amd/*
        \\accel = none
        \\set.UCX_TLS = "rc,sm,self"
        \\unset = OMPI_MCA_btl_openib_allow_ib
        \\unset = OLD_VAR
        \\unset.OTHER_VAR = true
        \\[[env]]
        \\target = *
        \\set.UCX_TLS = tcp
        \\
    , &.{});
    try expectFindings("", &.{});
}

test "the site package keys are accepted" {
    try expectFindings("hide_toolchains = 1\nwarn_accel_mismatch = on\nusage_tracking = YES\n", &.{});
    try expectFindings("hide_toolchains = GCC, foss/2025a\nwarn_accel_mismatch = off\nusage_tracking = 0\n", &.{});
    for (site_package_keys) |key| try std.testing.expect(knownKey(key));
}

test "the site package reads its keys on any line" {
    try expectFindings("[[env]]\nset.A = 1\nhide_toolchains = 1\nwarn_accel_mismatch = on\nusage_tracking = yes\n", &.{});
    try expectFindings("[[env]]\nhide_toolchains = 1\n", &.{.{ .line = 1, .reason = .empty_env_block }});
    try expectFindings("[site]\nhide_toolchains = GCC\ntimeout = 5\n", &.{
        .{ .line = 1, .reason = .unknown_section },
        .{ .line = 3, .reason = .ignored_section_line },
    });
    try expectFindings("hide_toolchains = 0\n[[env]]\nset.A = 1\nhide_toolchains = 1\n", &.{
        .{ .line = 4, .reason = .duplicate_key },
    });
    try expectFindings("[[env]]\nwarn_accel_mismatch = yes\n", &.{
        .{ .line = 1, .reason = .empty_env_block },
        .{ .line = 2, .reason = .bad_value },
    });
}

test "a refused value is reported ahead of a duplicate key" {
    try expectFindings("timeout = 60\ntimeout = 0\n", &.{.{ .line = 2, .reason = .bad_value }});
    try expectFindings("[[env]]\nset.A = 1\nset.A = x\x00y\n", &.{.{ .line = 3, .reason = .bad_value }});
    try expectFindings("[[env]]\ntarget = x\ntarget =\nset.A = 1\n", &.{.{ .line = 3, .reason = .bad_value }});
    try expectFindings("[[env]]\nunset.FOO = true\nunset.FOO = maybe\n", &.{.{ .line = 3, .reason = .bad_value }});
}

test "each kind of top-level problem names its line" {
    try expectFindings(
        "timeout 60\n= 3\ncolour = blue\ntimeout = 0\ntimeout = 5\nsyslog = nowhere\n",
        &.{
            .{ .line = 1, .reason = .no_equals },
            .{ .line = 2, .reason = .empty_key },
            .{ .line = 3, .reason = .unknown_key },
            .{ .line = 4, .reason = .bad_value },
            .{ .line = 5, .reason = .duplicate_key },
            .{ .line = 6, .reason = .bad_value },
        },
    );
    try expectFindings("\xffk = 1\r\nchain = /a\xff\rchain2", &.{
        .{ .line = 1, .reason = .key_not_utf8 },
        .{ .line = 2, .reason = .value_not_utf8 },
        .{ .line = 3, .reason = .no_equals },
    });
}

test "values the guard refuses are reported" {
    const bad = [_][]const u8{
        "chain = relative/prolog",
        "syslog_all = maybe",
        "syslog_pen = 0",
        "submit_target.partition.cpu = X86_64/amd/zen4",
        "submit_target.constraint.gpu = ",
        "warn_accel_mismatch = yes",
        "usage_tracking = sometimes",
    };
    for (bad) |line| try expectFindings(line, &.{.{ .line = 1, .reason = .bad_value }});
    try expectFindings("submit_target.partition. = x86_64", &.{.{ .line = 1, .reason = .unknown_key }});
}

test "env rule variables are checked" {
    try expectFindings(
        "[[env]]\nset.1BAD = x\nset.SLURM_JOB_ID = 1\nunset = OK_VAR, PWD\nunset.FOO = maybe\ncolour = red\ntarget = a\ntarget = b\nset.A = 1\nset.A = 2\nunset = ,\n",
        &.{
            .{ .line = 2, .reason = .invalid_variable },
            .{ .line = 3, .reason = .protected_variable },
            .{ .line = 4, .reason = .protected_variable },
            .{ .line = 5, .reason = .bad_value },
            .{ .line = 6, .reason = .unknown_key },
            .{ .line = 8, .reason = .duplicate_key },
            .{ .line = 10, .reason = .duplicate_key },
            .{ .line = 11, .reason = .bad_value },
        },
    );
    try expectFindings("[[env]]\nset.A = x\x00y\n", &.{.{ .line = 2, .reason = .bad_value }});
}

test "a prolog line of 4094 bytes is kept" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const fit = try a.alloc(u8, 4084);
    @memset(fit, 'v');
    const kept = try std.fmt.allocPrint(a, "[[env]]\nset.V = {s}\n", .{fit});
    try std.testing.expectEqual(@as(usize, 0), (try checkConfigBytes(a, kept)).len);
    const over = try a.alloc(u8, 4085);
    @memset(over, 'v');
    const blob = try std.fmt.allocPrint(a, "[[env]]\nset.V = {s}\n", .{over});
    const got = try checkConfigBytes(a, blob);
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqual(@as(usize, 2), got[0].line);
    try std.testing.expectEqual(Reason.line_too_long, got[0].reason);
}

test "a prolog line past 4094 bytes is reported" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const value = try a.alloc(u8, text.prolog_line_max);
    @memset(value, 'v');
    const blob = try std.fmt.allocPrint(a, "[[env]]\nset.V = {s}\n", .{value});
    const got = try checkConfigBytes(a, blob);
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqual(Reason.line_too_long, got[0].reason);
}

test "an empty [[env]] block is reported on its header" {
    try expectFindings("timeout = 5\n[[env]]\ntarget = x\n[[env]]\nset.A = 1\n[[env]]", &.{
        .{ .line = 2, .reason = .empty_env_block },
        .{ .line = 6, .reason = .empty_env_block },
    });
    try expectFindings("[[env]]\nnothing\n", &.{
        .{ .line = 1, .reason = .empty_env_block },
        .{ .line = 2, .reason = .no_equals },
    });
}

test "an unknown section and its lines are reported" {
    try expectFindings("[site]\ntimeout = 5\n", &.{
        .{ .line = 1, .reason = .unknown_section },
        .{ .line = 2, .reason = .ignored_section_line },
    });
}

test "a missing equals, a duplicate key, a bad variable and an empty block name their lines" {
    try expectFindings(
        "timeout 60\ncolour = blue\ntimeout = 30\ntimeout = 20\n[[env]]\nset.1BAD = x\nset.SLURM_JOB_ID = 1\n[[env]]\n",
        &.{
            .{ .line = 1, .reason = .no_equals },
            .{ .line = 2, .reason = .unknown_key },
            .{ .line = 4, .reason = .duplicate_key },
            .{ .line = 6, .reason = .invalid_variable },
            .{ .line = 7, .reason = .protected_variable },
            .{ .line = 8, .reason = .empty_env_block },
        },
    );
}

test "a repeated unknown key is a duplicate" {
    try expectFindings("colour = blue\ncolour = red\n", &.{
        .{ .line = 1, .reason = .unknown_key },
        .{ .line = 2, .reason = .duplicate_key },
    });
}

test "the thirteen reasons have distinct sentences" {
    const reasons = std.enums.values(Reason);
    try std.testing.expectEqual(@as(usize, 13), reasons.len);
    for (reasons, 0..) |reason, i| {
        try std.testing.expect(reason.sentence().len > 0);
        for (reasons[0..i]) |earlier| {
            try std.testing.expect(!std.mem.eql(u8, reason.sentence(), earlier.sentence()));
        }
    }
}

test "exit status and output follow the findings" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqual(@as(u8, 0), exitStatus(&.{}));
    try std.testing.expectEqualStrings("", try renderText(a, &.{}));
    const found = [_]Finding{.{ .line = 3, .reason = .unknown_key }};
    try std.testing.expectEqual(@as(u8, 1), exitStatus(&found));
    try std.testing.expectEqualStrings("line 3: unknown key\n", try renderText(a, &found));
    try std.testing.expectEqualStrings(
        "{\"exit\": 1, \"exit_semantic\": \"findings\", \"findings\": [{\"line\": 3, \"reason\": \"unknown key\"}], \"kind\": \"check-config\", \"message\": null, \"schema_version\": 1}\n",
        try renderJson(a, &found, 1, null),
    );
}
