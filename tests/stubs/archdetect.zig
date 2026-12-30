//! Test double of eessi_archdetect.sh.
//! Same argv contract as eessi_archdetect.sh: [-a] cpupath|accelpath.
//! CPU candidates come from EESSI_PROC_CPUINFO.
//! Accel calls nvidia-smi.
//! This is not the EESSI script.

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

const Consider = struct {
    path: []const u8,
    vendor: []const u8,
    flags: []const []const u8,
};

const x86_table = [_]Consider{
    .{ .path = "x86_64/intel/haswell", .vendor = "GenuineIntel", .flags = &.{ "avx2", "fma" } },
    .{ .path = "x86_64/intel/skylake_avx512", .vendor = "GenuineIntel", .flags = &.{ "avx2", "fma", "avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl" } },
    .{ .path = "x86_64/intel/cascadelake", .vendor = "GenuineIntel", .flags = &.{ "avx2", "fma", "avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl", "avx512_vnni" } },
    .{ .path = "x86_64/intel/icelake", .vendor = "GenuineIntel", .flags = &.{ "avx2", "fma", "avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl", "avx512_vnni", "avx512_vbmi2" } },
    .{ .path = "x86_64/intel/sapphirerapids", .vendor = "GenuineIntel", .flags = &.{ "avx2", "fma", "avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl", "avx512_bf16", "amx_tile" } },
    .{ .path = "x86_64/amd/zen2", .vendor = "AuthenticAMD", .flags = &.{ "avx2", "fma" } },
    .{ .path = "x86_64/amd/zen3", .vendor = "AuthenticAMD", .flags = &.{ "avx2", "fma", "vaes" } },
    .{ .path = "x86_64/amd/zen4", .vendor = "AuthenticAMD", .flags = &.{ "avx2", "fma", "vaes", "avx512f", "avx512ifma" } },
    .{ .path = "x86_64/amd/zen5", .vendor = "AuthenticAMD", .flags = &.{ "avx2", "fma", "vaes", "avx512f", "avx512ifma", "avx512_vp2intersect", "avx_vnni", "movdiri" } },
};

pub fn main(init: std.process.Init) u8 {
    const a = init.arena.allocator();
    const args = init.minimal.args.toSlice(a) catch return 1;
    const env = init.environ_map;
    var action: []const u8 = "";
    if (args.len > 1 and std.mem.eql(u8, args[1], "-a")) {
        action = if (args.len > 2) args[2] else "";
    } else if (args.len > 1) {
        action = args[1];
    }

    if (nonempty(env.get("EESSI_TEST_ARCH_LOG"))) |log_path| {
        const line = std.fmt.allocPrint(a, "{s}\n", .{action}) catch return 1;
        _ = appendFile(log_path, line);
    }

    if (nonempty(env.get("EESSI_TEST_SETSID_HOLD"))) |hold| {
        const child = linux.fork();
        if (linux.errno(child) == .SUCCESS and child == 0) {
            _ = linux.setsid();
            sleepSeconds(hold);
            linux.exit(0);
        }
        if (nonempty(env.get("EESSI_TEST_HANG_PID"))) |pid_path| {
            const pid: i32 = if (linux.errno(child) == .SUCCESS) @intCast(child) else 0;
            var buf: [32]u8 = undefined;
            const line = std.fmt.bufPrint(&buf, "{d}\n", .{pid}) catch return 1;
            _ = writeFile(pid_path, line);
        }
        sleepSeconds(hold);
        return 0;
    }

    const cpuinfo = nonempty(env.get("EESSI_PROC_CPUINFO")) orelse "/proc/cpuinfo";
    if (nonempty(env.get("EESSI_TEST_RECORD_CPUINFO"))) |record| {
        const line = std.fmt.allocPrint(a, "{s}\n", .{cpuinfo}) catch return 1;
        _ = writeFile(record, line);
    }
    if (std.mem.eql(u8, action, "cpupath")) {
        if (nonempty(env.get("EESSI_TEST_HONOR_OVERRIDE")) != null) {
            if (nonempty(env.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE"))) |override| {
                _ = writeFd(1, override);
                _ = writeFd(1, "\n");
                return 0;
            }
        }
        return cpuPath(a, cpuinfo);
    }
    if (std.mem.eql(u8, action, "accelpath")) return accelPath(a, init, env);
    _ = writeFd(2, "usage: eessi_archdetect.sh [-a] cpupath|accelpath\n");
    return 1;
}

fn cpuPath(a: Allocator, cpuinfo: []const u8) u8 {
    const info = readFile(a, cpuinfo) orelse {
        _ = writeFd(2, "cannot read cpuinfo\n");
        return 1;
    };
    if (hasPrefixLine(info, "eessi_arch_fail:")) {
        _ = writeFd(2, "archdetect forced failure\n");
        return 1;
    }
    if (fieldOf(info, "eessi_arch_matches", true)) |listed_raw| {
        const listed = stripSpace(a, listed_raw) catch return 1;
        if (listed.len > 0) {
            _ = writeFd(1, listed);
            _ = writeFd(1, "\n");
            return 0;
        }
    }
    const model = fieldOf(info, "model name", false) orelse "";
    if (std.mem.indexOf(u8, model, "7702") != null or std.mem.indexOf(u8, model, "zen2") != null) {
        _ = writeFd(1, "x86_64/amd/zen2:x86_64/generic\n");
        return 0;
    }
    if (std.mem.indexOf(u8, model, "9654") != null or std.mem.indexOf(u8, model, "zen4") != null) {
        _ = writeFd(1, "x86_64/amd/zen4:x86_64/amd/zen3:x86_64/amd/zen2:x86_64/generic\n");
        return 0;
    }
    if (std.mem.indexOf(u8, model, "9755") != null or std.mem.indexOf(u8, model, "zen5") != null) {
        _ = writeFd(1, "x86_64/amd/zen5:x86_64/amd/zen4:x86_64/amd/zen3:x86_64/generic\n");
        return 0;
    }
    const chain = x86FlagCpupath(a, info) catch return 1;
    _ = writeFd(1, chain);
    _ = writeFd(1, "\n");
    return 0;
}

fn x86FlagCpupath(a: Allocator, info: []const u8) ![]const u8 {
    const vendor = std.mem.trim(u8, fieldOf(info, "vendor_id", false) orelse "", " \t");
    const flags = fieldOf(info, "flags", false) orelse "";
    var chain: []const u8 = "x86_64/generic";
    for (x86_table) |row| {
        chain = try consider(a, chain, row, vendor, flags);
    }
    if (std.mem.startsWith(u8, chain, "x86_64/intel/sapphirerapids:") or std.mem.eql(u8, chain, "x86_64/intel/sapphirerapids")) {
        const family = try stripSpace(a, fieldOf(info, "cpu family", false) orelse "");
        const model = try stripSpace(a, fieldOf(info, "model", false) orelse "");
        if (std.mem.eql(u8, family, "6") and (std.mem.eql(u8, model, "173") or std.mem.eql(u8, model, "174"))) {
            chain = try std.fmt.allocPrint(a, "x86_64/intel/graniterapids:{s}", .{chain});
        }
    }
    return chain;
}

fn consider(a: Allocator, chain: []const u8, row: Consider, vendor: []const u8, flags: []const u8) ![]const u8 {
    if (!std.mem.eql(u8, vendor, row.vendor)) return chain;
    for (row.flags) |flag| {
        if (!hasFlag(flags, flag)) return chain;
    }
    return std.fmt.allocPrint(a, "{s}:{s}", .{ row.path, chain });
}

fn hasFlag(flags: []const u8, flag: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, flags, " \t");
    while (it.next()) |word| {
        if (std.mem.eql(u8, word, flag)) return true;
    }
    return false;
}

/// grep -i '^name[[:space:]]*:' is case-insensitive on the key.
fn fieldOf(info: []const u8, name: []const u8, exact: bool) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, info, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const key = std.mem.trimEnd(u8, line[0..colon], " \t");
        const hit = if (exact) std.mem.eql(u8, key, name) else std.ascii.eqlIgnoreCase(key, name);
        if (hit) return line[colon + 1 ..];
    }
    return null;
}

fn hasPrefixLine(info: []const u8, prefix: []const u8) bool {
    var lines = std.mem.splitScalar(u8, info, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, prefix)) return true;
    }
    return false;
}

fn stripSpace(a: Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |ch| {
        if (ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == 0x0b or ch == 0x0c) continue;
        try out.append(a, ch);
    }
    return out.items;
}

fn accelPath(a: Allocator, init: std.process.Init, env: *std.process.Environ.Map) u8 {
    if (nonempty(env.get("EESSI_ACCELERATOR_TARGET_OVERRIDE"))) |override| {
        _ = writeFd(1, override);
        _ = writeFd(1, "\n");
        return 0;
    }
    const smi = nonempty(env.get("EESSI_TEST_NVIDIA_SMI")) orelse "nvidia-smi";
    const found = which(a, smi, env.get("PATH") orelse "/bin:/usr/bin") orelse return 2;
    const ran = std.process.run(a, init.io, .{
        .argv = &.{ found, "--query-gpu=gpu_name,count,driver_version,compute_cap", "--format=csv,noheader" },
        .environ_map = env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    }) catch return 3;
    if (ran.term != .exited or ran.term.exited != 0) return 3;
    const first = if (std.mem.indexOfScalar(u8, ran.stdout, '\n')) |nl| ran.stdout[0..nl] else ran.stdout;
    const cc = fourthField(a, first) catch return 3;
    if (cc.len == 0) return 3;
    _ = writeFd(1, "accel/nvidia/cc");
    _ = writeFd(1, cc);
    _ = writeFd(1, "\n");
    return 0;
}

fn fourthField(a: Allocator, line: []const u8) ![]u8 {
    var parts = std.mem.splitScalar(u8, line, ',');
    var index: usize = 0;
    while (parts.next()) |part| : (index += 1) {
        if (index != 3) continue;
        var out: std.ArrayList(u8) = .empty;
        const trimmed = std.mem.trim(u8, part, " \t");
        for (trimmed) |ch| {
            if (ch == '.') continue;
            try out.append(a, ch);
        }
        return out.items;
    }
    return a.dupe(u8, "");
}

fn nonempty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

fn which(a: Allocator, name: []const u8, path: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) {
        return if (executable(a, name)) name else null;
    }
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        const joined = std.fmt.allocPrint(a, "{s}/{s}", .{ if (dir.len == 0) "." else dir, name }) catch return null;
        if (executable(a, joined)) return joined;
    }
    return null;
}

fn executable(a: Allocator, path: []const u8) bool {
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    if (linux.errno(linux.access(z.ptr, linux.X_OK)) != .SUCCESS) return false;
    return true;
}

fn sleepSeconds(text: []const u8) void {
    const seconds = std.fmt.parseFloat(f64, text) catch return;
    if (!(seconds > 0)) return;
    const whole: i64 = @intFromFloat(@floor(seconds));
    const frac: i64 = @intFromFloat((seconds - @floor(seconds)) * 1_000_000_000.0);
    var req: linux.timespec = .{ .sec = @intCast(whole), .nsec = @intCast(frac) };
    var rem: linux.timespec = undefined;
    while (linux.errno(linux.nanosleep(&req, &rem)) == .INTR) req = rem;
}

fn readFile(a: Allocator, path: []const u8) ?[]u8 {
    const z = a.dupeSentinel(u8, path, 0) catch return null;
    const fd = linux.open(z.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(fd) != .SUCCESS) return null;
    defer _ = linux.close(@intCast(fd));
    var body: std.ArrayList(u8) = .empty;
    var tmp: [4096]u8 = undefined;
    while (true) {
        const n = linux.read(@intCast(fd), &tmp, tmp.len);
        switch (linux.errno(n)) {
            .SUCCESS => {
                if (n == 0) break;
                body.appendSlice(a, tmp[0..n]) catch return null;
            },
            .INTR => continue,
            else => return null,
        }
    }
    return body.items;
}

fn appendFile(path: []const u8, data: []const u8) bool {
    var buf: [4096]u8 = undefined;
    if (path.len + 1 > buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const fd = linux.open(@ptrCast(buf[0..path.len :0]), .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
    if (linux.errno(fd) != .SUCCESS) return false;
    defer _ = linux.close(@intCast(fd));
    return writeFd(@intCast(fd), data);
}

fn writeFile(path: []const u8, data: []const u8) bool {
    var buf: [4096]u8 = undefined;
    if (path.len + 1 > buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const fd = linux.open(@ptrCast(buf[0..path.len :0]), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o644);
    if (linux.errno(fd) != .SUCCESS) return false;
    defer _ = linux.close(@intCast(fd));
    return writeFd(@intCast(fd), data);
}

fn writeFd(fd: i32, bytes: []const u8) bool {
    var off: usize = 0;
    while (off < bytes.len) {
        const n = linux.write(fd, bytes[off..].ptr, bytes.len - off);
        switch (linux.errno(n)) {
            .SUCCESS => off += n,
            .INTR => continue,
            else => return false,
        }
    }
    return true;
}
