//! Fuzz tests for parseCpuSpec, cgroupCpusFrom and readCpuFlags of
//! zig/guard.zig.
const std = @import("std");
const testing = std.testing;
const Smith = testing.Smith;
const corpus = @import("fuzz_corpus.zig");
const guard = @import("guard.zig");
const text = @import("text.zig");
const scratch = @import("fuzz_scratch.zig");

const Allocator = std.mem.Allocator;
const max_input = 4096;

const cpu_seeds = [_][]const u8{
    corpus.seed("cpu-list.txt"),
    corpus.seed("cpu-mask.txt"),
    corpus.seed("cpu-hostlist.txt"),
    corpus.seed("empty.bin"),
};
const cpu_struct_seeds = [_][]const u8{
    corpus.seed("cpu-structured.bin"),
    corpus.seed("cpu-mask-structured.bin"),
    corpus.seed("cpu-host-structured.bin"),
    corpus.seed("cpu-mask-past.bin"),
    corpus.seed("cpu-mask-clipped.bin"),
    corpus.seed("cpu-mask-later.bin"),
};
const flag_seeds = [_][]const u8{
    corpus.seed("cpuinfo.txt"),
    corpus.seed("cpuinfo-long-s.txt"),
    corpus.seed("empty.bin"),
};
const cgroup_seeds = [_][]const u8{
    corpus.seed("cgroup-v2.txt"),
    corpus.seed("cgroup-climb.txt"),
    corpus.seed("empty.bin"),
};
const cgroup_op_seeds = [_][]const u8{
    corpus.seed("cgroup-ops.bin"),
    corpus.seed("cgroup-climb-ops.bin"),
    // Nested cpuset, a path inside the root, and a mount that climbs out.
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 2 },
        .{ .int = 3 },
        .{ .eos = false },
        .{ .int = 5 },
        .{ .int = 2 },
        .{ .eos = false },
        .{ .int = 6 },
        .{ .int = 2 },
        .{ .eos = true },
    }),
};

/// The CPU set as a comma list of ids.
fn renderList(arena: Allocator, set: guard.CpuSet) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    var cpu: usize = 0;
    while (cpu < guard.cpu_id_max) : (cpu += 1) {
        if (!set.has(cpu)) continue;
        if (out.items.len > 0) try out.append(arena, ',');
        try out.print(arena, "{d}", .{cpu});
    }
    return out.items;
}

/// A hex mask whose lowest set bit is `cpu_id_max`.
/// `addHexMask` refuses that bit, so the rendered piece is not a CPU set.
fn illegalMask(arena: Allocator) ![]u8 {
    const nibbles = guard.cpu_id_max / 4;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "0x1");
    try out.appendNTimes(arena, '0', nibbles);
    return out.items;
}

/// True when either mask draw is even and at or past `cpu_id_max`.
/// That draw is written as an illegal mask.
/// An odd out-of-range draw is left out of the mask.
fn namesPastBit(lo: u16, hi: u16) bool {
    if (lo >= guard.cpu_id_max and lo % 2 == 0) return true;
    if (hi >= guard.cpu_id_max and hi % 2 == 0) return true;
    return false;
}

/// The CPU set as one hex mask.
fn renderMask(arena: Allocator, set: guard.CpuSet) ![]u8 {
    var top: usize = 0;
    for (set.words, 0..) |w, i| if (w != 0) {
        top = i;
    };
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "0x");
    var i: usize = top + 1;
    while (i > 0) {
        i -= 1;
        if (i == top) {
            try out.print(arena, "{x}", .{set.words[i]});
        } else {
            try out.print(arena, "{x:0>16}", .{set.words[i]});
        }
    }
    return out.items;
}

fn checkCpuSpec(arena: Allocator, spec: []const u8) !void {
    const got = guard.parseCpuSpec(spec) orelse return;
    if (got.count() == 0) return;
    const list = try renderList(arena, got);
    const back = guard.parseCpuSpec(list) orelse return error.TestUnexpectedResult;
    try testing.expect(back.eql(got));
    const host = try std.fmt.allocPrint(arena, "cpu[{s}]", .{list});
    const host_back = guard.parseCpuSpec(host) orelse return error.TestUnexpectedResult;
    try testing.expect(host_back.eql(got));
    const mask = try renderMask(arena, got);
    const mask_back = guard.parseCpuSpec(mask) orelse return error.TestUnexpectedResult;
    try testing.expect(mask_back.eql(got));
}

fn fuzzCpuSpec(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var buf: [512]u8 = undefined;
    try checkCpuSpec(a, buf[0..smith.slice(&buf)]);
}

test "fuzz parseCpuSpec round-trips through list, hostlist and mask" {
    try testing.fuzz({}, fuzzCpuSpec, .{ .corpus = &cpu_seeds });
}

const CpuForm = enum { list, mask, hostlist };

fn fuzzCpuStructured(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const form = smith.value(CpuForm);
    var want: guard.CpuSet = .{};
    var spec: std.ArrayList(u8) = .empty;
    var pieces: usize = 0;
    var refused = false;
    if (form == .hostlist) try spec.appendSlice(a, "cpu[");
    while (!smith.eos() and pieces < 16) : (pieces += 1) {
        const lo = smith.valueRangeAtMost(u16, 0, 4200);
        const hi = smith.valueRangeAtMost(u16, 0, 4200);
        if (pieces > 0) try spec.append(a, ',');
        switch (form) {
            .list, .hostlist => {
                if (lo == hi) {
                    try spec.print(a, "{d}", .{lo});
                } else {
                    try spec.print(a, "{d}-{d}", .{ lo, hi });
                }
                if (hi < lo or hi >= guard.cpu_id_max) refused = true;
                if (!refused) {
                    var c: usize = lo;
                    while (c <= hi) : (c += 1) want.add(c);
                }
            },
            .mask => {
                if (namesPastBit(lo, hi)) {
                    refused = true;
                    try spec.appendSlice(a, try illegalMask(a));
                } else {
                    var one: guard.CpuSet = .{};
                    if (lo < guard.cpu_id_max) one.add(lo);
                    if (hi != lo and hi < guard.cpu_id_max) one.add(hi);
                    try spec.appendSlice(a, try renderMask(a, one));
                    if (lo < guard.cpu_id_max) want.add(lo);
                    if (hi != lo and hi < guard.cpu_id_max) want.add(hi);
                }
            },
        }
    }
    if (form == .hostlist) try spec.append(a, ']');
    if (pieces == 0) {
        try testing.expect(guard.parseCpuSpec(spec.items) == null);
        return;
    }
    const got = guard.parseCpuSpec(spec.items);
    if (refused) {
        try testing.expect(got == null);
    } else {
        const set = got orelse return error.TestUnexpectedResult;
        try testing.expect(set.eql(want));
    }
    try checkCpuSpec(a, spec.items);
}

test "fuzz parseCpuSpec on structured lists against a bit-set oracle" {
    try testing.fuzz({}, fuzzCpuStructured, .{ .corpus = &cpu_struct_seeds });
}

test "a structured cpu mask keeps only bits below cpu_id_max" {
    try corpus.skipWhenFuzzing();
    // Smith bytes: mask, continue, bit 1, bit 4199, end.
    // 4199 is odd, inside the Smith range 0..=4200, and at or past cpu_id_max.
    const input = [_]u8{
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x67, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x01,
    };
    var probe: Smith = .{ .in = &input };
    try testing.expectEqual(CpuForm.mask, probe.value(CpuForm));
    try testing.expect(!probe.eos());
    try testing.expectEqual(@as(u16, 1), probe.valueRangeAtMost(u16, 0, 4200));
    try testing.expectEqual(@as(u16, 4199), probe.valueRangeAtMost(u16, 0, 4200));
    try testing.expect(probe.eos());
    var smith: Smith = .{ .in = &input };
    try fuzzCpuStructured({}, &smith);
    var clipped: Smith = .{ .in = corpus.seed("cpu-mask-clipped.bin") };
    try fuzzCpuStructured({}, &clipped);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var low: guard.CpuSet = .{};
    low.add(1);
    low.add(917);
    var high: guard.CpuSet = .{};
    high.add(1290);
    const spec = try std.fmt.allocPrint(a, "{s},{s}", .{ try renderMask(a, low), try renderMask(a, high) });
    const got = guard.parseCpuSpec(spec) orelse return error.TestUnexpectedResult;
    try testing.expect(got.has(1));
    try testing.expect(got.has(917));
    try testing.expect(got.has(1290));
    try testing.expect(!got.has(4169));
    try checkCpuSpec(a, spec);
}

test "an even second mask draw past the maximum refuses that piece" {
    try corpus.skipWhenFuzzing();
    // Smith bytes: mask, continue, bit 4199, bit 4200, end.
    // 4199 is odd and past cpu_id_max. 4200 is even and past cpu_id_max.
    const input = corpus.seed("cpu-mask-later.bin");
    var probe: Smith = .{ .in = input };
    try testing.expectEqual(CpuForm.mask, probe.value(CpuForm));
    try testing.expect(!probe.eos());
    try testing.expectEqual(@as(u16, 4199), probe.valueRangeAtMost(u16, 0, 4200));
    try testing.expectEqual(@as(u16, 4200), probe.valueRangeAtMost(u16, 0, 4200));
    try testing.expect(probe.eos());
    var smith: Smith = .{ .in = input };
    try fuzzCpuStructured({}, &smith);
    try testing.expect(namesPastBit(4199, 4200));
    try testing.expect(namesPastBit(4200, 4199));
    try testing.expect(namesPastBit(1, 4200));
    try testing.expect(!namesPastBit(4199, 1));
    try testing.expect(!namesPastBit(1, 4199));
    try testing.expect(!namesPastBit(4199, 4199));
}

test "a mask draw past the maximum refuses that piece" {
    try corpus.skipWhenFuzzing();
    // Reproducer: mask, then bits 4128 and 3, then bits 2590 and 8.
    // 4128 is even and past cpu_id_max, so the piece names bit cpu_id_max.
    const input = corpus.seed("cpu-mask-past.bin");
    var smith: Smith = .{ .in = input };
    try fuzzCpuStructured({}, &smith);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const illegal = try illegalMask(a);
    try testing.expect(guard.parseCpuSpec(illegal) == null);
    const mixed = try std.fmt.allocPrint(a, "0x8,{s}", .{illegal});
    try testing.expect(guard.parseCpuSpec(mixed) == null);
}

/// The flags every `flags:` line of `body` shares, split on LF.
fn flagsOracle(arena: Allocator, body: []const u8) ![]const []const u8 {
    var common_set: ?std.StringArrayHashMapUnmanaged(void) = null;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |line| {
        const head = flagsHead(line) orelse continue;
        var i = head;
        while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
        if (i >= line.len or line[i] != ':') continue;
        const decoded = try text.decodeReplace(arena, line[i + 1 ..]);
        const words = try text.pySplit(arena, decoded);
        var set: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (words) |w| try set.put(arena, w, {});
        if (common_set) |*cs| {
            var keep: std.StringArrayHashMapUnmanaged(void) = .empty;
            for (cs.keys()) |k| if (set.contains(k)) try keep.put(arena, k, {});
            cs.* = keep;
        } else common_set = set;
    }
    return if (common_set) |cs| cs.keys() else &.{};
}

fn flagsHead(line: []const u8) ?usize {
    var at: usize = 0;
    for ("flags") |want| {
        if (at >= line.len) return null;
        if (want == 's' and at + 1 < line.len and line[at] == 0xc5 and line[at + 1] == 0xbf) {
            at += 2;
            continue;
        }
        if (std.ascii.toLower(line[at]) != want) return null;
        at += 1;
    }
    return at;
}

fn checkFlags(arena: Allocator, s: scratch.Scratch, body: []const u8) !void {
    try s.write("cpuinfo", body);
    const path = try s.path(arena, "cpuinfo");
    const got = guard.readCpuFlags(arena, path);
    const want = try flagsOracle(arena, body);
    try testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try testing.expectEqualStrings(w, g);
        try testing.expect(std.unicode.utf8ValidateSlice(g));
        try testing.expect(g.len > 0);
    }
    const twice = try std.fmt.allocPrint(arena, "{s}\n{s}", .{ body, body });
    try s.write("cpuinfo2", twice);
    const again = guard.readCpuFlags(arena, try s.path(arena, "cpuinfo2"));
    try testing.expectEqual(got.len, again.len);
}

fn fuzzFlags(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try scratch.Scratch.init(testing.allocator, "flags");
    defer s.deinit();
    var buf: [max_input]u8 = undefined;
    try checkFlags(a, s, buf[0..smith.slice(&buf)]);
}

test "fuzz readCpuFlags agrees with a flags-line oracle" {
    try testing.fuzz({}, fuzzFlags, .{ .corpus = &flag_seeds });
}

const flag_names = [_][]const u8{ "fpu", "sse", "avx2", "avx512f", "waitpkg", "sve" };
const flag_heads = [_][]const u8{ "flags", "FLAGS", "Flags", "flagſ", "features" };

fn fuzzFlagsStructured(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const s = try scratch.Scratch.init(testing.allocator, "flags-s");
    defer s.deinit();
    var body: std.ArrayList(u8) = .empty;
    var shared: [flag_names.len]bool = @splat(true);
    var seen_line = false;
    var n: usize = 0;
    while (!smith.eos() and n < 12) : (n += 1) {
        const head = smith.index(flag_heads.len);
        const mask = smith.value(u8);
        try body.print(a, "processor : {d}\n{s}\t:", .{ n, flag_heads[head] });
        for (flag_names, 0..) |f, i| {
            if (mask & (@as(u8, 1) << @intCast(i)) != 0) try body.print(a, " {s}", .{f});
        }
        try body.append(a, '\n');
        if (head != 4) {
            seen_line = true;
            for (0..flag_names.len) |i| {
                if (mask & (@as(u8, 1) << @intCast(i)) == 0) shared[i] = false;
            }
        }
    }
    try checkFlags(a, s, body.items);
    const got = guard.readCpuFlags(a, try s.path(a, "cpuinfo"));
    for (flag_names, 0..) |f, i| try testing.expectEqual(seen_line and shared[i], text.inList(got, f));
}

// Each pair draws an index into flag_heads and a mask over flag_names.
const flag_struct_seeds = [_][]const u8{
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 0 },
        .{ .int = 21 },
        .{ .eos = false },
        .{ .int = 1 },
        .{ .int = 5 },
        .{ .eos = true },
    }),
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 3 },
        .{ .int = 6 },
        .{ .eos = false },
        .{ .int = 4 },
        .{ .int = 1 },
        .{ .eos = false },
        .{ .int = 2 },
        .{ .int = 4 },
        .{ .eos = true },
    }),
    // A features line is not a flags line, so the reader returns nothing.
    corpus.draws(&.{
        .{ .eos = false },
        .{ .int = 4 },
        .{ .int = 1 },
        .{ .eos = true },
    }),
};

test "fuzz readCpuFlags on structured cpuinfo lines" {
    try testing.fuzz({}, fuzzFlagsStructured, .{ .corpus = &flag_struct_seeds });
}

const Mount = enum { none, clean, dotdot };

const Layout = struct {
    s: scratch.Scratch,
    cpus: [4]?u8 = .{ null, null, null, null },
};

const slot_dirs = [_][]const u8{ "cg", "cg/a", "cg/a/b", "outside" };

fn writeSlot(l: *Layout, arena: Allocator, slot: usize, cpu: ?u8) !void {
    const name = try std.fmt.allocPrint(arena, "{s}/cpuset.cpus.effective", .{slot_dirs[slot]});
    if (cpu) |c| {
        try l.s.write(name, try std.fmt.allocPrint(arena, "{d}\n", .{c}));
    } else {
        try l.s.remove(name);
    }
    l.cpus[slot] = cpu;
}

/// The slot a cgroup path reaches after resolving `..` under the root,
/// or null when the path climbs out of the root.
fn reach(path: []const u8) ?usize {
    var depth: usize = 0;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (depth == 0) return null;
            depth -= 1;
        } else depth += 1;
    }
    return depth;
}

/// The cpuset the walk from `depth` finds: the deepest written slot on
/// the chain cg/a/b, cg/a, cg.
fn walkOracle(l: Layout, depth: usize) ?u8 {
    var d = @min(depth, 2);
    while (true) {
        if (l.cpus[d]) |c| return c;
        if (d == 0) return null;
        d -= 1;
    }
}

fn expectCpu(got: ?guard.CpuSet, want: ?u8) !void {
    try testing.expectEqual(want == null, got == null);
    if (want) |w| {
        try testing.expectEqual(@as(usize, 1), got.?.count());
        try testing.expect(got.?.has(w));
    }
}

fn runLayout(l: *Layout, arena: Allocator, cgroup_path: []const u8, mount: Mount) !void {
    const proc_file = try l.s.path(arena, "proc/cgroup");
    const cg = try l.s.path(arena, "cg");
    try l.s.write("proc/cgroup", try std.fmt.allocPrint(arena, "0::{s}\n", .{cgroup_path}));
    switch (mount) {
        .none => try l.s.remove("proc/mountinfo"),
        .clean => try l.s.write("proc/mountinfo", try std.fmt.allocPrint(arena, "40 20 0:40 / {s} rw - cgroup2 cgroup2 rw\n", .{cg})),
        .dotdot => try l.s.write("proc/mountinfo", try std.fmt.allocPrint(arena, "40 20 0:40 / {s}/../outside rw - cgroup2 cgroup2 rw\n", .{cg})),
    }
    const got = guard.cgroupCpusFrom(arena, proc_file, cg);
    const depth = reach(cgroup_path) orelse {
        try testing.expect(got == null);
        return;
    };
    try expectCpu(got, walkOracle(l.*, depth));
}

fn newLayout() !Layout {
    const s = try scratch.Scratch.init(testing.allocator, "cgroup");
    errdefer s.deinit();
    try s.mkdir("cg/a/b");
    try s.mkdir("outside");
    try s.mkdir("proc");
    return .{ .s = s };
}

fn fuzzCgroup(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var l = try newLayout();
    defer l.s.deinit();
    try writeSlot(&l, a, 0, 0);
    try writeSlot(&l, a, 3, 9);
    var buf: [512]u8 = undefined;
    const raw = buf[0..smith.slice(&buf)];
    const proc_file = try l.s.path(a, "proc/cgroup");
    const cg = try l.s.path(a, "cg");
    try l.s.write("proc/cgroup", raw);
    const got = guard.cgroupCpusFrom(a, proc_file, cg);
    if (got) |set| {
        try testing.expect(!set.has(9));
        try testing.expect(set.has(0));
    }
    try l.s.write("proc/mountinfo", try std.fmt.allocPrint(a, "40 20 0:40 / {s} rw - cgroup2 cgroup2 rw\n", .{cg}));
    const mounted = guard.cgroupCpusFrom(a, proc_file, cg);
    if (mounted) |set| {
        try testing.expect(!set.has(9));
        try testing.expect(set.has(0));
    }
}

test "fuzz cgroupCpusFrom never reads a cpuset outside its root" {
    try testing.fuzz({}, fuzzCgroup, .{ .corpus = &cgroup_seeds });
}

const CgroupOp = enum { root_cpus, a_cpus, b_cpus, outside_cpus, clear, path, mount };
const path_choices = [_][]const u8{ "/", "/a", "/a/b", "/a/b/..", "/../outside", "/a/../../outside", "/a/./b", "//a//b", "/a/../a/b" };

fn fuzzCgroupOps(_: void, smith: *Smith) anyerror!void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var l = try newLayout();
    defer l.s.deinit();
    var path: []const u8 = "/";
    var mount: Mount = .none;
    var n: usize = 0;
    while (!smith.eos() and n < 20) : (n += 1) {
        const op = smith.value(CgroupOp);
        const arg = smith.value(u8);
        switch (op) {
            .root_cpus => try writeSlot(&l, a, 0, arg % 8),
            .a_cpus => try writeSlot(&l, a, 1, arg % 8),
            .b_cpus => try writeSlot(&l, a, 2, arg % 8),
            .outside_cpus => try writeSlot(&l, a, 3, 8 + arg % 8),
            .clear => try writeSlot(&l, a, arg % 4, null),
            .path => path = path_choices[arg % path_choices.len],
            .mount => mount = switch (arg % 3) {
                0 => .none,
                1 => .clean,
                else => .dotdot,
            },
        }
        try runLayout(&l, a, path, mount);
    }
}

test "fuzz cgroupCpusFrom operation sequences against a walk oracle" {
    try testing.fuzz({}, fuzzCgroupOps, .{ .corpus = &cgroup_op_seeds });
}

test "cgroupCpusFrom replays the cases the Lean 4 cgroup theorems state" {
    try corpus.skipWhenFuzzing();
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var l = try newLayout();
    defer l.s.deinit();
    try writeSlot(&l, a, 0, 1);
    try writeSlot(&l, a, 1, 2);
    try writeSlot(&l, a, 3, 9);
    try runLayout(&l, a, "/..", .none);
    try runLayout(&l, a, "/..", .clean);
    try runLayout(&l, a, "/a/..", .clean);
    try runLayout(&l, a, "/a", .none);
}

test "parseCpuSpec replays the cases the Lean 4 CPU theorem states" {
    try corpus.skipWhenFuzzing();
    const set = guard.parseCpuSpec("0,4095").?;
    try testing.expect(set.has(0) and set.has(4095));
    try testing.expect(guard.parseCpuSpec("4096") == null);
    try testing.expect(guard.parseCpuSpec("3-2") == null);
}

test "the CPU set, cpuinfo and cgroup seeds reach their readers" {
    try corpus.skipWhenFuzzing();
    try corpus.replaySlices(&cpu_seeds, 512, fuzzCpuSpec);
    try corpus.replay(&cpu_struct_seeds, fuzzCpuStructured);
    try corpus.replaySlices(&flag_seeds, max_input, fuzzFlags);
    try corpus.replay(&flag_struct_seeds, fuzzFlagsStructured);
    try corpus.replaySlices(&cgroup_seeds, 512, fuzzCgroup);
    try corpus.replay(&cgroup_op_seeds, fuzzCgroupOps);

    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try testing.expectEqual(@as(usize, 7), guard.parseCpuSpec(corpus.payload("cpu-list.txt")).?.count());
    const mask = guard.parseCpuSpec(corpus.payload("cpu-mask.txt")).?;
    try testing.expectEqual(@as(usize, 8), mask.count());
    try testing.expect(mask.has(0) and mask.has(7) and !mask.has(8));
    try testing.expectEqual(@as(usize, 4), guard.parseCpuSpec(corpus.payload("cpu-hostlist.txt")).?.count());

    var l = try newLayout();
    defer l.s.deinit();
    const cpuinfo = try l.s.path(a, "cpuinfo");
    try l.s.write("cpuinfo", corpus.payload("cpuinfo.txt"));
    const shared = guard.readCpuFlags(a, cpuinfo);
    try testing.expectEqual(@as(usize, 2), shared.len);
    try testing.expect(text.inList(shared, "fpu") and text.inList(shared, "avx2"));
    try l.s.write("cpuinfo", corpus.payload("cpuinfo-long-s.txt"));
    const folded = guard.readCpuFlags(a, cpuinfo);
    try testing.expectEqual(@as(usize, 1), folded.len);
    try testing.expectEqualStrings("avx2", folded[0]);

    try writeSlot(&l, a, 0, 0);
    try writeSlot(&l, a, 3, 9);
    const proc_file = try l.s.path(a, "proc/cgroup");
    const cg = try l.s.path(a, "cg");
    try l.s.write("proc/cgroup", corpus.payload("cgroup-v2.txt"));
    try expectCpu(guard.cgroupCpusFrom(a, proc_file, cg), 0);
    try l.s.write("proc/cgroup", corpus.payload("cgroup-climb.txt"));
    try expectCpu(guard.cgroupCpusFrom(a, proc_file, cg), null);

    var with_flags: usize = 0;
    var without_flags: usize = 0;
    for (flag_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var seen = false;
        var ran = false;
        while (!smith.eos()) {
            ran = true;
            const head = smith.index(flag_heads.len);
            _ = smith.value(u8);
            if (head != 4) seen = true;
        }
        try testing.expect(ran);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
        if (seen) with_flags += 1 else without_flags += 1;
    }
    try testing.expect(with_flags > 0 and without_flags > 0);

    var cgroup_ops: [7]bool = @splat(false);
    var climbed = false;
    var stayed = false;
    for (cgroup_op_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        var path: usize = 0;
        var ran = false;
        while (!smith.eos()) {
            ran = true;
            const op = smith.value(CgroupOp);
            const arg = smith.value(u8);
            cgroup_ops[@backingInt(op)] = true;
            if (op == .path) path = arg % path_choices.len;
        }
        try testing.expect(ran);
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
        if (std.mem.indexOf(u8, path_choices[path], "..") != null) climbed = true else stayed = true;
    }
    for (cgroup_ops) |hit| try testing.expect(hit);
    try testing.expect(climbed and stayed);

    var forms: [3]bool = @splat(false);
    var cpu_accepted = false;
    var cpu_refused = false;
    for (cpu_struct_seeds) |entry| {
        var smith: Smith = .{ .in = entry };
        const form = smith.value(CpuForm);
        forms[@backingInt(form)] = true;
        var pieces: usize = 0;
        var refused = false;
        while (!smith.eos() and pieces < 16) : (pieces += 1) {
            const lo = smith.valueRangeAtMost(u16, 0, 4200);
            const hi = smith.valueRangeAtMost(u16, 0, 4200);
            switch (form) {
                .list, .hostlist => if (hi < lo or hi >= guard.cpu_id_max) {
                    refused = true;
                },
                .mask => if (namesPastBit(lo, hi)) {
                    refused = true;
                },
            }
        }
        try testing.expectEqual(@as(usize, 0), smith.in.?.len);
        if (pieces == 0 or refused) cpu_refused = true else cpu_accepted = true;
    }
    try testing.expect(forms[0] and forms[1] and forms[2]);
    try testing.expect(cpu_accepted and cpu_refused);
}
