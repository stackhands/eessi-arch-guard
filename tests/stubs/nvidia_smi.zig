//! Test double of nvidia-smi.
//! Prints the CSV line eessi_archdetect.sh accelpath parses, or fails the way a node without a visible GPU fails.

const std = @import("std");
const linux = std.os.linux;

pub fn main(init: std.process.Init) u8 {
    const env = init.environ_map;
    if (nonempty(env.get("EESSI_TEST_GPU_HANG"))) |hang| {
        if (nonempty(env.get("EESSI_TEST_HANG_PID"))) |pid_path| {
            var buf: [32]u8 = undefined;
            const line = std.fmt.bufPrint(&buf, "{d}\n", .{linux.getpid()}) catch return 1;
            _ = writeFile(pid_path, line, false);
        }
        sleepSeconds(hang);
        return 3;
    }
    const gpu = env.get("EESSI_TEST_GPU") orelse "none";
    if (gpu.len == 0 or std.mem.eql(u8, gpu, "none") or std.mem.eql(u8, gpu, "missing")) {
        _ = writeFd(2, "No devices were found\n");
        return 6;
    }
    const cc = env.get("EESSI_TEST_GPU_CC") orelse "9.0";
    var out: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&out, "Test GPU, 1, 1.0, {s}\n", .{if (cc.len == 0) "9.0" else cc}) catch {
        _ = writeFd(1, "Test GPU, 1, 1.0, ");
        _ = writeFd(1, cc);
        _ = writeFd(1, "\n");
        return 0;
    };
    _ = writeFd(1, line);
    return 0;
}

fn nonempty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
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

fn writeFile(path: []const u8, data: []const u8, append: bool) bool {
    var buf: [4096]u8 = undefined;
    if (path.len + 1 > buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const flags: linux.O = if (append)
        .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }
    else
        .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true };
    const fd = linux.open(@ptrCast(buf[0..path.len :0]), flags, 0o644);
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
