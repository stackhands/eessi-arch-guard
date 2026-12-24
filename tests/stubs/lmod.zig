//! Test double of Lmod.
//! Speaks `python` and `bash` output for `--force purge` and `load`.
//! The tree under EESSI_PREFIX and eessi_archdetect.sh decide the target.
//! This is not Lmod.

const std = @import("std");
const linux = std.os.linux;
const Allocator = std.mem.Allocator;
const Env = *std.process.Environ.Map;

var python_mode = false;

pub fn main(init: std.process.Init) u8 {
    const a = init.arena.allocator();
    const args = init.minimal.args.toSlice(a) catch return 1;
    const env = init.environ_map;
    if (nonempty(env.get("EESSI_TEST_LMOD_HANG"))) |hang| {
        if (nonempty(env.get("EESSI_TEST_HANG_PID"))) |pid_path| {
            var buf: [32]u8 = undefined;
            const line = std.fmt.bufPrint(&buf, "{d}\n", .{linux.getpid()}) catch return 1;
            _ = writeFile(pid_path, line, false);
        }
        sleepSeconds(hang);
    }
    if (args.len < 2) return fail(env, "fake lmod: expected the python or bash shell name\n", 1);
    logged_args = args[1..];
    if (nonempty(env.get("EESSI_TEST_LMOD_RECORD"))) |record| {
        // The Python workspace wrapper read the --restore process, the helper
        // callRestore starts, not the module environment Lmod itself receives.
        const helper = restoreHelperEnv(a);
        for ([_][]const u8{ "HOME", "TMPDIR", "EESSI_ARCH_GUARD_WORKDIR" }) |key| {
            const value = if (helper) |block| envValue(block, key) orelse "" else env.get(key) orelse "";
            const line = std.fmt.allocPrint(a, "{s}={s}\n", .{ key, value }) catch return 1;
            _ = appendFile(record, line);
        }
        const mode_line = std.fmt.allocPrint(a, "MODE={s}\n", .{args[1]}) catch return 1;
        _ = appendFile(record, mode_line);
    }
    const mode = args[1];
    if (std.mem.eql(u8, mode, "python")) {
        python_mode = true;
        _ = writeFd(1, "import os\n");
    } else if (!std.mem.eql(u8, mode, "bash")) {
        return fail(env, "fake lmod: expected the python or bash shell name\n", 1);
    }
    const rest = args[2..];
    if (rest.len >= 2 and std.mem.eql(u8, rest[0], "--force") and std.mem.eql(u8, rest[1], "purge")) return purge(a, env);
    if (rest.len >= 1 and std.mem.eql(u8, rest[0], "purge")) return fail(env, "purge without --force refused\n", 1);
    if (rest.len >= 1 and std.mem.eql(u8, rest[0], "load")) return load(a, init, env, rest[1..]);
    const shown = std.mem.join(a, " ", rest) catch return 1;
    const msg = std.fmt.allocPrint(a, "fake lmod: unsupported argv {s}\n", .{shown}) catch return 1;
    return fail(env, msg, 1);
}

var logged_args: []const []const u8 = &.{};

fn logArgv(a: Allocator, env: Env) void {
    const joined = std.mem.join(a, " ", logged_args) catch return;
    const line = std.fmt.allocPrint(a, "argv {s}", .{joined}) catch return;
    log(env, line);
}

fn log(env: Env, line: []const u8) void {
    const path = nonempty(env.get("EESSI_TEST_EVENT_LOG")) orelse return;
    _ = appendFile(path, line);
    _ = appendFile(path, "\n");
}

fn emit(a: Allocator, name: []const u8, value: []const u8) void {
    if (python_mode) {
        _ = writeFd(1, "os.environ[");
        writeQuoted(a, name);
        _ = writeFd(1, "] = ");
        writeQuoted(a, value);
        _ = writeFd(1, "\n");
    } else {
        _ = writeFd(1, "export ");
        _ = writeFd(1, name);
        _ = writeFd(1, "=");
        writeShell(value);
        _ = writeFd(1, "\n");
    }
}

fn unset(a: Allocator, name: []const u8) void {
    if (python_mode) {
        _ = writeFd(1, "del os.environ[");
        writeQuoted(a, name);
        _ = writeFd(1, "]\n");
    } else {
        _ = writeFd(1, "unset ");
        _ = writeFd(1, name);
        _ = writeFd(1, "\n");
    }
}

fn writeQuoted(a: Allocator, value: []const u8) void {
    _ = a;
    _ = writeFd(1, "\"");
    for (value) |ch| {
        switch (ch) {
            '\"' => _ = writeFd(1, "\\\""),
            '\\' => _ = writeFd(1, "\\\\"),
            '\n' => _ = writeFd(1, "\\n"),
            '\r' => _ = writeFd(1, "\\r"),
            '\t' => _ = writeFd(1, "\\t"),
            else => {
                if (ch < 0x20 or ch >= 0x7f) {
                    var buf: [4]u8 = undefined;
                    const esc = std.fmt.bufPrint(&buf, "\\{d:0>3}", .{ch}) catch continue;
                    _ = writeFd(1, esc);
                } else {
                    _ = writeFd(1, &.{ch});
                }
            },
        }
    }
    _ = writeFd(1, "\"");
}

fn writeShell(value: []const u8) void {
    _ = writeFd(1, "'");
    for (value) |ch| {
        if (ch == '\'') {
            _ = writeFd(1, "'\\''");
        } else {
            _ = writeFd(1, &.{ch});
        }
    }
    _ = writeFd(1, "'");
}

/// EESSI_TEST_LMOD_SET is a list of NAME=VALUE assignments separated by ';'.
/// Each assignment is emitted after the double's own changes.
fn emitForced(a: Allocator, env: Env) void {
    const forced = nonempty(env.get("EESSI_TEST_LMOD_SET")) orelse return;
    var it = std.mem.splitScalar(u8, forced, ';');
    while (it.next()) |part| {
        const eq = std.mem.indexOfScalar(u8, part, '=') orelse continue;
        emit(a, part[0..eq], part[eq + 1 ..]);
    }
}

/// EESSI_TEST_LMOD_UNSET is a list of names separated by ';'.
/// Each name is removed after the double's own changes.
fn emitCleared(a: Allocator, env: Env) void {
    const forced = nonempty(env.get("EESSI_TEST_LMOD_UNSET")) orelse return;
    var it = std.mem.splitScalar(u8, forced, ';');
    while (it.next()) |name| {
        if (name.len == 0) continue;
        unset(a, name);
    }
}

fn fail(env: Env, stderr: []const u8, code: u8) u8 {
    if (env.get("EESSI_TEST_STDERR_INJECT")) |flag| {
        if (std.mem.eql(u8, flag, "1")) _ = writeFd(2, "export PWNED=1\n");
    }
    _ = writeFd(2, stderr);
    if (stderr.len == 0 or stderr[stderr.len - 1] != '\n') _ = writeFd(2, "\n");
    return code;
}

fn purge(a: Allocator, env: Env) u8 {
    logArgv(a, env);
    log(env, "purge");
    if (nonempty(env.get("EESSI_TEST_APPLY_HANG"))) |hang| sleepSeconds(hang);
    const base = env.get("EESSI_TEST_BASE_PATH") orelse "/usr/bin:/bin";
    emit(a, "LOADEDMODULES", "");
    emit(a, "_LMFILES_", "");
    emit(a, "MODULEPATH", purgedModulepath(a, env) catch return 1);
    emit(a, "PATH", base);
    emit(a, "_ModuleTable001_", "");
    for ([_][]const u8{ "EESSI_VERSION", "EESSI_SOFTWARE_SUBDIR", "EESSI_ACCEL_SUBDIR", "EESSI_ACCELERATOR_TARGET" }) |key| unset(a, key);
    for (env.keys()) |key| {
        if (std.mem.startsWith(u8, key, "EBROOT") or std.mem.startsWith(u8, key, "EBVERSION")) unset(a, key);
    }
    emitForced(a, env);
    emitCleared(a, env);
    return 0;
}

fn modulePaths(env: Env) bool {
    const v = env.get("EESSI_TEST_MODULE_PATHS") orelse return false;
    return std.mem.eql(u8, v, "1");
}

fn eessiUnloadTree(a: Allocator, env: Env) ?[]const u8 {
    const options = nonempty(env.get("EESSI_ARCHDETECT_OPTIONS")) orelse (env.get("EESSI_ARCHDETECT_OPTIONS_OVERRIDE") orelse "");
    const prefix = env.get("EESSI_PREFIX") orelse "";
    const os_type = env.get("EESSI_OS_TYPE") orelse "linux";
    var it = std.mem.splitScalar(u8, options, ':');
    while (it.next()) |candidate| {
        if (candidate.len == 0) continue;
        const tree = std.fmt.allocPrint(a, "{s}/software/{s}/{s}", .{ prefix, os_type, candidate }) catch return null;
        const soft = std.fmt.allocPrint(a, "{s}/software", .{tree}) catch return null;
        if (isDir(a, soft)) return tree;
    }
    return null;
}

fn purgedModulepath(a: Allocator, env: Env) ![]const u8 {
    if (!modulePaths(env)) return "";
    const modulepath = env.get("MODULEPATH") orelse "";
    const tree = eessiUnloadTree(a, env) orelse {
        _ = writeFd(2, "Lmod Warning: Software directory check for the detected architecture failed\n");
        return joinNonempty(a, modulepath);
    };
    unset(a, "EESSI_ARCHDETECT_OPTIONS");
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, modulepath, ':');
    var first = true;
    const prefix = try std.fmt.allocPrint(a, "{s}/", .{tree});
    while (it.next()) |entry| {
        if (entry.len == 0) continue;
        if (std.mem.startsWith(u8, entry, prefix)) continue;
        if (!first) try out.append(a, ':');
        try out.appendSlice(a, entry);
        first = false;
    }
    return out.items;
}

fn joinNonempty(a: Allocator, modulepath: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, modulepath, ':');
    var first = true;
    while (it.next()) |entry| {
        if (entry.len == 0) continue;
        if (!first) try out.append(a, ':');
        try out.appendSlice(a, entry);
        first = false;
    }
    return out.items;
}

fn load(a: Allocator, init: std.process.Init, env: Env, names: []const []const u8) u8 {
    logArgv(a, env);
    if (names.len == 0) return fail(env, "Lmod has detected the following error: nothing to load\n", 1);
    if (names.len == 1 and std.mem.startsWith(u8, names[0], "EESSI/")) return loadEessi(a, init, env, names[0]);
    const loaded = env.get("LOADEDMODULES") orelse "";
    if (!hasEessi(loaded)) return fail(env, "Lmod has detected the following error: EESSI is not loaded\n", 1);
    var missing: std.ArrayList(u8) = .empty;
    for (names) |name| {
        if (findModule(a, env, name) == null) {
            if (missing.items.len > 0) missing.append(a, ' ') catch return 1;
            missing.append(a, '"') catch return 1;
            missing.appendSlice(a, name) catch return 1;
            missing.append(a, '"') catch return 1;
        }
    }
    if (missing.items.len > 0) {
        const msg = std.fmt.allocPrint(a, "Lmod has detected the following error: The following module(s) are unknown: {s}\n\nPlease check the spelling or version number.\n", .{missing.items}) catch return 1;
        return fail(env, msg, 1);
    }
    const prefix = env.get("EESSI_PREFIX") orelse "";
    const os_type = env.get("EESSI_OS_TYPE") orelse "linux";
    const cpu = env.get("EESSI_SOFTWARE_SUBDIR") orelse "";
    var modulepath: std.ArrayList(u8) = .empty;
    {
        var it = std.mem.splitScalar(u8, env.get("MODULEPATH") orelse "", ':');
        var first = true;
        while (it.next()) |entry| {
            if (entry.len == 0) continue;
            if (!first) modulepath.append(a, ':') catch return 1;
            modulepath.appendSlice(a, entry) catch return 1;
            first = false;
        }
    }
    var bins: std.ArrayList(u8) = .empty;
    for (names) |name| {
        if (findModule(a, env, name)) |module| {
            expose(a, &modulepath, module) catch return 1;
        }
        const slash = std.mem.indexOfScalar(u8, name, '/') orelse return 1;
        const soft = std.fmt.allocPrint(a, "{s}/software/{s}/{s}/software/{s}/{s}", .{ prefix, os_type, cpu, name[0..slash], name[slash + 1 ..] }) catch return 1;
        if (bins.items.len > 0) bins.append(a, ':') catch return 1;
        bins.appendSlice(a, soft) catch return 1;
        bins.appendSlice(a, "/bin") catch return 1;
        emit(a, ebKey(a, "EBROOT", name) catch return 1, soft);
        emit(a, ebKey(a, "EBVERSION", name) catch return 1, name[slash + 1 ..]);
    }
    const joined = std.mem.join(a, " ", names) catch return 1;
    log(env, std.fmt.allocPrint(a, "load {s}", .{joined}) catch return 1);
    const loaded_next = if (loaded.len == 0) (std.mem.join(a, ":", names) catch return 1) else std.fmt.allocPrint(a, "{s}:{s}", .{ loaded, std.mem.join(a, ":", names) catch return 1 }) catch return 1;
    emit(a, "LOADEDMODULES", loaded_next);
    const path_next = std.fmt.allocPrint(a, "{s}:{s}", .{ bins.items, env.get("PATH") orelse "" }) catch return 1;
    emit(a, "PATH", path_next);
    emit(a, "MODULEPATH", modulepath.items);
    emit(a, "EESSI_SOFTWARE_SUBDIR", cpu);
    emit(a, "EESSI_ACCEL_SUBDIR", env.get("EESSI_ACCEL_SUBDIR") orelse "");
    emit(a, "_ModuleTable001_", env.get("_ModuleTable001_") orelse "");
    emitForced(a, env);
    emitCleared(a, env);
    return 0;
}

fn hasEessi(loaded: []const u8) bool {
    var it = std.mem.splitScalar(u8, loaded, ':');
    while (it.next()) |part| {
        if (std.mem.startsWith(u8, part, "EESSI/")) return true;
    }
    return false;
}

fn ebKey(a: Allocator, prefix: []const u8, name: []const u8) ![]u8 {
    const slash = std.mem.indexOfScalar(u8, name, '/') orelse name.len;
    const base = name[0..slash];
    var n: usize = 0;
    for (base) |ch| {
        if (std.ascii.isAlphanumeric(ch)) n += 1;
    }
    const out = try a.alloc(u8, prefix.len + n);
    @memcpy(out[0..prefix.len], prefix);
    var i: usize = prefix.len;
    for (base) |ch| {
        if (!std.ascii.isAlphanumeric(ch)) continue;
        out[i] = std.ascii.toUpper(ch);
        i += 1;
    }
    return out;
}

fn findModule(a: Allocator, env: Env, name: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, env.get("MODULEPATH") orelse "", ':');
    while (it.next()) |entry| {
        if (entry.len == 0) continue;
        const path = std.fmt.allocPrint(a, "{s}/{s}.lua", .{ entry, name }) catch return null;
        if (isFile(a, path)) return path;
    }
    return null;
}

fn expose(a: Allocator, modulepath: *std.ArrayList(u8), module: []const u8) !void {
    const body = readFile(a, module) orelse return;
    var found: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |line| {
        const marker = "prepend_path(\"MODULEPATH\", \"";
        const at = std.mem.indexOf(u8, line, marker) orelse continue;
        const rest = line[at + marker.len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"') orelse continue;
        try found.append(a, rest[0..end]);
    }
    var count = found.items.len;
    while (count > 0) {
        count -= 1;
        const entry = found.items[count];
        var next: std.ArrayList(u8) = .empty;
        try next.appendSlice(a, entry);
        var it = std.mem.splitScalar(u8, modulepath.items, ':');
        while (it.next()) |part| {
            if (part.len == 0 or std.mem.eql(u8, part, entry)) continue;
            try next.append(a, ':');
            try next.appendSlice(a, part);
        }
        modulepath.* = next;
    }
}

fn loadEessi(a: Allocator, init: std.process.Init, env: Env, version_name: []const u8) u8 {
    const log_line = std.fmt.allocPrint(a, "load {s}", .{version_name}) catch return 1;
    log(env, log_line);
    const cpu_result = archCpu(a, init, env);
    const cpu = cpu_result.path orelse {
        const msg = std.fmt.allocPrint(a, "Lmod has detected the following error: Software directory check failed while loading \"{s}\"\nPlease check the mount.\n", .{version_name}) catch return 1;
        return fail(env, msg, 1);
    };
    const prefix = env.get("EESSI_PREFIX") orelse "";
    const os_type = env.get("EESSI_OS_TYPE") orelse "linux";
    const slash = std.mem.indexOfScalar(u8, version_name, '/') orelse return 1;
    const version = version_name[slash + 1 ..];
    const accel = archAccel(a, init, env);
    const cpu_modules = std.fmt.allocPrint(a, "{s}/software/{s}/{s}/modules/all", .{ prefix, os_type, cpu }) catch return 1;
    var paths: std.ArrayList(u8) = .empty;
    const accel_modules = accelModulepath(a, prefix, os_type, cpu, accel) catch return 1;
    if (accel_modules.len > 0) {
        paths.appendSlice(a, accel_modules) catch return 1;
        paths.append(a, ':') catch return 1;
    }
    paths.appendSlice(a, cpu_modules) catch return 1;
    if (modulePaths(env)) {
        var it = std.mem.splitScalar(u8, env.get("MODULEPATH") orelse "", ':');
        while (it.next()) |entry| {
            if (entry.len == 0) continue;
            if (containsEntry(paths.items, entry)) continue;
            paths.append(a, ':') catch return 1;
            paths.appendSlice(a, entry) catch return 1;
        }
    }
    const base = env.get("EESSI_TEST_BASE_PATH") orelse "/usr/bin:/bin";
    emit(a, "EESSI_VERSION", version);
    emit(a, "EESSI_PREFIX", prefix);
    emit(a, "EESSI_OS_TYPE", os_type);
    emit(a, "EESSI_INIT_PREFIX", env.get("EESSI_INIT_PREFIX") orelse "");
    emit(a, "EESSI_SOFTWARE_SUBDIR", cpu);
    if (nonempty(env.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE")) != null) emit(a, "EESSI_ARCHDETECT_OPTIONS", cpu);
    emit(a, "EESSI_ACCEL_SUBDIR", accel);
    emit(a, "LOADEDMODULES", version_name);
    emit(a, "MODULEPATH", paths.items);
    const cpu_bin = std.fmt.allocPrint(a, "{s}/software/{s}/{s}/bin:{s}", .{ prefix, os_type, cpu, base }) catch return 1;
    emit(a, "PATH", cpu_bin);
    const table = std.fmt.allocPrint(a, "table-for-{s}", .{cpu}) catch return 1;
    for (table) |*ch| if (ch.* == '/') {
        ch.* = '-';
    };
    emit(a, "_ModuleTable001_", table);
    if (env.get("EESSI_TEST_INJECT_NEWLINE")) |flag| {
        if (std.mem.eql(u8, flag, "1")) emit(a, "UNSAFE_NEWLINE", "a\nexport EVIL=1");
    }
    if (nonempty(env.get("EESSI_TEST_SENTINEL"))) |sentinel| emit(a, "ROUNDTRIP", sentinel);
    emitForced(a, env);
    emitCleared(a, env);
    return 0;
}

fn containsEntry(paths: []const u8, entry: []const u8) bool {
    var it = std.mem.splitScalar(u8, paths, ':');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, entry)) return true;
    }
    return false;
}

fn accelModulepath(a: Allocator, prefix: []const u8, os_type: []const u8, cpu: []const u8, accel: []const u8) ![]const u8 {
    if (accel.len == 0) return "";
    const exact = try std.fmt.allocPrint(a, "{s}/software/{s}/{s}/{s}/modules/all", .{ prefix, os_type, cpu, accel });
    if (isDir(a, exact)) return exact;
    const folded_accel = try a.dupe(u8, accel);
    folded_accel[folded_accel.len - 1] = '0';
    const fallback = try std.fmt.allocPrint(a, "{s}/software/{s}/{s}/{s}/modules/all", .{ prefix, os_type, cpu, folded_accel });
    if (isDir(a, fallback)) return fallback;
    return "";
}

const Cpu = struct { path: ?[]const u8 };

fn archCpu(a: Allocator, init: std.process.Init, env: Env) Cpu {
    const prefix = env.get("EESSI_PREFIX") orelse return .{ .path = null };
    const os_type = env.get("EESSI_OS_TYPE") orelse "linux";
    if (nonempty(env.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE"))) |override| {
        const directory = std.fmt.allocPrint(a, "{s}/software/{s}/{s}/software", .{ prefix, os_type, override }) catch return .{ .path = null };
        if (isDir(a, directory)) return .{ .path = override };
        return .{ .path = null };
    }
    const script = std.fmt.allocPrint(a, "{s}/eessi_archdetect.sh", .{env.get("EESSI_INIT_PREFIX") orelse ""}) catch return .{ .path = null };
    const out = runArchdetect(a, init, env, &.{ script, "-a", "cpupath" }) orelse return .{ .path = null };
    var it = std.mem.splitScalar(u8, std.mem.trim(u8, out, " \n\r\t"), ':');
    while (it.next()) |candidate| {
        if (candidate.len == 0) continue;
        const directory = std.fmt.allocPrint(a, "{s}/software/{s}/{s}/software", .{ prefix, os_type, candidate }) catch return .{ .path = null };
        if (isDir(a, directory)) return .{ .path = candidate };
    }
    return .{ .path = null };
}

fn archAccel(a: Allocator, init: std.process.Init, env: Env) []const u8 {
    if (nonempty(env.get("EESSI_ACCELERATOR_TARGET_OVERRIDE"))) |override| return override;
    const script = std.fmt.allocPrint(a, "{s}/eessi_archdetect.sh", .{env.get("EESSI_INIT_PREFIX") orelse ""}) catch return "";
    const out = runArchdetect(a, init, env, &.{ script, "accelpath" }) orelse return "";
    return std.mem.trim(u8, out, " \n\r\t");
}

fn runArchdetect(a: Allocator, init: std.process.Init, env: Env, args: []const []const u8) ?[]const u8 {
    if (args.len == 0) return null;
    if (executableFile(a, args[0])) return runExternal(a, init, env, args);
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(a, &.{ "bash", "--noprofile", "--norc", "--" }) catch return null;
    argv.appendSlice(a, args) catch return null;
    return runExternal(a, init, env, argv.items);
}

fn executableFile(a: Allocator, path: []const u8) bool {
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    return linux.errno(linux.faccessat(linux.AT.FDCWD, z.ptr, linux.X_OK, 0)) == .SUCCESS;
}

fn runExternal(a: Allocator, init: std.process.Init, env: Env, argv: []const []const u8) ?[]const u8 {
    const ran = std.process.run(a, init.io, .{
        .argv = argv,
        .environ_map = env,
        .stdout_limit = .limited(1 << 20),
        .stderr_limit = .limited(1 << 16),
    }) catch return null;
    if (ran.term != .exited or ran.term.exited != 0) return null;
    return ran.stdout;
}

fn nonempty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

fn isDir(a: Allocator, path: []const u8) bool {
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return false;
    return linux.S.ISDIR(st.mode);
}

fn isFile(a: Allocator, path: []const u8) bool {
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    var st: linux.Statx = undefined;
    const rc = linux.statx(linux.AT.FDCWD, z.ptr, 0, .{ .TYPE = true }, &st);
    if (linux.errno(rc) != .SUCCESS) return false;
    return linux.S.ISREG(st.mode);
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

fn restoreHelperEnv(a: Allocator) ?[]const u8 {
    var pid: i32 = @intCast(linux.getpid());
    var hops: u8 = 0;
    while (pid > 1 and hops < 16) : (hops += 1) {
        const cmd_path = std.fmt.allocPrint(a, "/proc/{d}/cmdline", .{pid}) catch return null;
        const cmd = readFile(a, cmd_path) orelse return null;
        if (std.mem.indexOf(u8, cmd, "--restore") != null) {
            const env_path = std.fmt.allocPrint(a, "/proc/{d}/environ", .{pid}) catch return null;
            return readFile(a, env_path);
        }
        const stat_path = std.fmt.allocPrint(a, "/proc/{d}/stat", .{pid}) catch return null;
        const stat = readFile(a, stat_path) orelse return null;
        const paren = std.mem.lastIndexOfScalar(u8, stat, ')') orelse return null;
        var rest = stat[paren + 1 ..];
        if (rest.len > 0 and rest[0] == ' ') rest = rest[1..];
        var fields = std.mem.tokenizeScalar(u8, rest, ' ');
        _ = fields.next();
        const ppid = fields.next() orelse return null;
        pid = std.fmt.parseInt(i32, ppid, 10) catch return null;
    }
    return null;
}

fn envValue(block: []const u8, key: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, block, 0);
    while (it.next()) |entry| {
        if (std.mem.startsWith(u8, entry, key) and entry.len > key.len and entry[key.len] == '=') {
            return entry[key.len + 1 ..];
        }
    }
    return null;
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

fn writeFile(path: []const u8, data: []const u8, append: bool) bool {
    if (append) return appendFile(path, data);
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
