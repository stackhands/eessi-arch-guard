//! The decision: compare the loaded EESSI target with this node, and when
//! they differ reload the module environment through the restore helper
//! (this program run again with --restore) and return the delta. One
//! deadline, which main starts before the chained prolog, covers the cache
//! lock, both archdetect runs and the helper; a SIGTERM during the decision
//! kills the running child's process group.
const std = @import("std");
const linux = std.os.linux;
const common = @import("zig_common");
const main_mod = @import("main.zig");
const text = @import("text.zig");
const pydecode = @import("pydecode.zig");
const envmap = @import("envmap.zig");
const json = common.json;

const sys = common.sys;
const fsx = common.fsx;
const proc = common.proc;
const pytext = common.pytext;
const state = common.state;
const Allocator = std.mem.Allocator;
const empty: []const u8 = "";
const Map = envmap.Map;
const Changes = envmap.Changes;

/// DIAGNOSE_LIMIT: the most failed modules the one-call-each load collects
/// before it stops; the message then says "(stopped after 32)".
pub const diagnose_limit = 32;
const max_arch_stdout = 65536;
const cpuinfo_read_max = 16 * 1024 * 1024;
const cache_read_max = 8 * 1024 * 1024;

/// The variables whose values, with the task's processors and visible GPUs,
/// make up the digest in a cache file's name.
pub const key_fields = [_][]const u8{
    "EESSI_SOFTWARE_SUBDIR", "EESSI_ACCEL_SUBDIR", "LOADEDMODULES", "MODULEPATH",
    "EESSI_INIT_PREFIX",     "EESSI_PROC_CPUINFO", "PATH",
};

pub const waitpkg_marches = [_][]const u8{
    "alderlake",
    "arrowlake",
    "arrowlake_s",
    "clearwaterforest",
    "diamondrapids",
    "emeraldrapids",
    "gracemont",
    "grandridge",
    "graniterapids",
    "graniterapids_d",
    "lunarlake",
    "meteorlake",
    "novalake",
    "pantherlake",
    "raptorlake",
    "sapphirerapids",
    "sierraforest",
    "tremont",
    "wildcatlake",
};

/// What a decision came to.
pub const Kind = enum {
    /// Nothing was compared: EESSI is not loaded, the guard is turned off,
    /// the detection is pinned, or EESSI_ARCH_GUARD_MISSING=ignore covers a
    /// node with no software directory.
    skip,
    /// The node's targets are the loaded ones.
    noop,
    /// The modules were loaded again for this node.
    reloaded,
    /// A reload was needed and could not be made; only
    /// EESSI_ARCH_GUARD_FAILED changes.
    failed,
};

/// A decision's result, as the cache stores it.
pub const Outcome = struct {
    /// The variables to set, or to unset where the value is null.
    changes: Changes = .empty,
    /// The message: a print line in the prolog output, a line on stderr with
    /// --shell.
    message: ?[]const u8 = null,
    /// What the decision came to.
    kind: Kind,
    /// The reason EESSI_ARCH_GUARD_VERBOSE=1 writes to stderr.
    detail: ?[]const u8 = null,
};

/// The decision ran out of time, or SIGTERM arrived; neither is cached.
/// Deadline and Terminated stop a decision; Os is an OSError the Python
/// guard does not catch on the way up, which main reports as a skip, with
/// its text in `os_failure`.
pub const Stop = error{ Deadline, Terminated, Os };

/// The OSError behind error.Os, as Python's main names it on the skip line:
/// the class Python raises for its errno, and its str(), "[Errno N] text",
/// with ": 'PATH'" after it for an error on a path.
pub var os_failure: OsFailure = .{};
pub var last_cached: bool = false;

pub const OsFailure = struct { class: []const u8 = "OSError", text: []const u8 = "" };

/// The OSError subclass Python raises for errno `e` (PEP 3151).
fn osErrorClass(e: linux.E) []const u8 {
    return switch (e) {
        .PERM, .ACCES => "PermissionError",
        .NOENT => "FileNotFoundError",
        .NOTDIR => "NotADirectoryError",
        .ISDIR => "IsADirectoryError",
        .EXIST => "FileExistsError",
        .INTR => "InterruptedError",
        .SRCH => "ProcessLookupError",
        .CHILD => "ChildProcessError",
        .AGAIN, .ALREADY, .INPROGRESS => "BlockingIOError",
        .PIPE, .SHUTDOWN => "BrokenPipeError",
        .CONNABORTED => "ConnectionAbortedError",
        .CONNREFUSED => "ConnectionRefusedError",
        .CONNRESET => "ConnectionResetError",
        .TIMEDOUT => "TimeoutError",
        else => "OSError",
    };
}

// ---- the deadline and SIGTERM ------------------------------------------

/// DecisionLimit: the deadline of one decision and the SIGTERM it may get.
pub const Limit = struct {
    /// The `nowMs` reading at which the decision stops.
    deadline_ms: i64,
    /// Set by the SIGTERM handler.
    terminated: std.atomic.Value(bool) = .init(false),
    /// Set while a finished decision is written to the cache, which neither
    /// the deadline nor SIGTERM interrupts.
    committing: std.atomic.Value(bool) = .init(false),
    /// The SIGTERM action to put back when the decision ends.
    previous: linux.Sigaction = undefined,

    /// Milliseconds left before the deadline; zero or less once it passed.
    pub fn remainingMs(l: *const Limit) i64 {
        return l.deadline_ms - nowMs();
    }

    /// error.Terminated after a SIGTERM, error.Deadline once no time is
    /// left; neither while the result is being written to the cache.
    pub fn check(l: *const Limit) Stop!void {
        if (l.committing.load(.seq_cst)) return;
        if (l.terminated.load(.seq_cst)) return error.Terminated;
        if (l.remainingMs() <= 0) return error.Deadline;
    }
};

var active_limit: ?*Limit = null;

/// The process group of the command the decision is running, 0 for none.
/// It is not a field of `Limit`: the watchdog thread reads it, and a
/// `Limit` is gone from the stack once its decision has returned.
var child_pgid: std.atomic.Value(i32) = .init(0);

/// Stop the process group of a command the decision is running, if any,
/// before an emergency exit; system calls only, safe in a handler.
pub fn stopChild() void {
    common.proc.stopGroup(child_pgid.load(.seq_cst));
}

/// Kill the process group of a command the decision is running, if any,
/// without waiting for it to end: only kill system calls on one atomic
/// value, so the watchdog thread may call it while the main thread is
/// blocked.
pub fn killChild() void {
    common.proc.killGroup(child_pgid.load(.seq_cst), .KILL);
}

fn onTerm(_: linux.SIG) callconv(.c) void {
    const l = active_limit orelse return;
    l.terminated.store(true, .seq_cst);
    if (l.committing.load(.seq_cst)) return;
    common.proc.killGroup(child_pgid.load(.seq_cst), .KILL);
}

fn blockTerm(old: *linux.sigset_t) void {
    var set = linux.sigemptyset();
    linux.sigaddset(&set, .TERM);
    _ = linux.sigprocmask(linux.SIG.BLOCK, &set, old);
}

fn installLimit(l: *Limit) void {
    var old: linux.sigset_t = undefined;
    blockTerm(&old);
    defer _ = linux.sigprocmask(linux.SIG.SETMASK, &old, null);
    active_limit = l;
    var act: linux.Sigaction = .{ .handler = .{ .handler = onTerm }, .mask = linux.sigfillset(), .flags = 0 };
    const rc = linux.sigaction(.TERM, &act, &l.previous);
    if (linux.errno(rc) != .SUCCESS) active_limit = null;
}

fn removeLimit(l: *Limit) void {
    var old: linux.sigset_t = undefined;
    blockTerm(&old);
    defer _ = linux.sigprocmask(linux.SIG.SETMASK, &old, null);
    if (active_limit == l) {
        _ = linux.sigaction(.TERM, &l.previous, null);
        active_limit = null;
    }
}

/// The monotonic clock in milliseconds, as Python's time.monotonic() counts.
pub fn nowMs() i64 {
    var ts: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

// ---- context -----------------------------------------------------------

/// What every step of a decision needs.
pub const Ctx = struct {
    /// Holds everything the decision allocates; freed when the program ends.
    arena: Allocator,
    /// The task's environment.
    env: Map,
    /// --strict is on the command line: the restore and the cache use only a
    /// private workspace.
    strict: bool,
    /// Absolute path of this program, for the restore helper.
    self_exe: []const u8,
    /// The deadline while `limitedDecide` runs; null otherwise, as in the
    /// restore helper, which its parent's deadline covers.
    limit: ?*Limit = null,
    /// The temporary directory `tempfile.gettempdir` settles on, chosen once.
    temp_dir: fsx.TempDir = .{},
};

// ---- running programs ----------------------------------------------------

/// Why a command gave no result: the decision stopped, the command could not
/// be started, or something no message was written for.
pub const RunError = Stop || error{ CannotRun, Unexpected };

/// A command that ran to the end.
pub const Ran = struct {
    /// The exit status, or 128 plus the signal that ended it.
    code: u32,
    /// What the command wrote to stdout; more than 64 MiB is an error.
    stdout: []const u8,
    /// What the command wrote to stderr; more than 1 MiB is an error.
    stderr: []const u8,
};

/// Default search path matching Python `os.defpath` (`Lib/posixpath.py`)
/// and `shutil.which` (`Lib/shutil.py`) when `PATH` is unset.
pub const default_path = "/bin:/usr/bin";

/// Look up `name` along `env`'s `PATH`, defaulting to `default_path` when
/// `PATH` is unset. `proc.which` skips an empty `:`-delimited entry, as in
/// `:/bin` or `/usr/bin:`, and finds nothing along an empty `PATH=""`, where
/// `execvp` and Python `shutil.which` read such an entry as the working
/// directory. A relative entry that is not empty, such as `.`, is searched
/// from the working directory.
pub fn resolvePath(arena: Allocator, name: []const u8, env: Map) ?[]const u8 {
    const path = env.get("PATH") orelse default_path;
    return proc.which(arena, name, path) catch null;
}

/// The message subprocess raises for a program that cannot be found.
fn notFound(c: *Ctx, name: []const u8) []const u8 {
    return pytext.osErrorErrno(c.arena, .NOENT, name) catch main_mod.oom();
}

/// run_captured: under the decision limit with `new_session`, the child's
/// session is killed at the deadline or on SIGTERM. A name without a slash
/// is tried along PATH the way subprocess tries it: each entry in turn, on
/// to the next after a failed exec, and when none runs the first error
/// other than ENOENT and ENOTDIR is the one reported, else the last
/// entry's error.
fn runCaptured(c: *Ctx, argv: []const []const u8, env: Map, input: ?[]const u8, new_session: bool, why: *[]const u8) RunError!Ran {
    const envp = envmap.toEnvp(c.arena, env) catch {
        why.* = "embedded null byte";
        return error.CannotRun;
    };
    // The process library wants an absolute path where Python hands a
    // relative one to exec. When the current directory cannot be read,
    // fsx.absPath fails and the path stays relative, and then exec finds no
    // file.
    var absent = false;
    if (std.mem.findScalar(u8, argv[0], '/') != null) {
        const exe = fsx.absPath(c.arena, argv[0]) catch |err| switch (err) {
            error.OutOfMemory => main_mod.oom(),
            else => argv[0],
        };
        if (!std.fs.path.isAbsolute(exe)) {
            why.* = notFound(c, argv[0]);
            return error.CannotRun;
        }
        return runExe(c, exe, argv, envp, input, new_session, why, &absent);
    }
    var saved: ?[]const u8 = null;
    var last: ?[]const u8 = null;
    var entries = std.mem.splitScalar(u8, env.get("PATH") orelse default_path, ':');
    while (entries.next()) |dir| {
        const joined = std.fs.path.join(c.arena, &.{ dir, argv[0] }) catch main_mod.oom();
        const exe = fsx.absPath(c.arena, joined) catch |err| switch (err) {
            error.OutOfMemory => main_mod.oom(),
            else => joined,
        };
        if (!std.fs.path.isAbsolute(exe)) continue;
        return runExe(c, exe, argv, envp, input, new_session, why, &absent) catch |err| switch (err) {
            error.CannotRun => {
                if (absent) last = why.* else if (saved == null) saved = why.*;
                continue;
            },
            else => return err,
        };
    }
    why.* = saved orelse last orelse notFound(c, argv[0]);
    return error.CannotRun;
}

/// One exec of `exe`. A failed exec is `CannotRun` with the error text in
/// `why`, and `absent` tells whether it was ENOENT or ENOTDIR.
fn runExe(c: *Ctx, exe: []const u8, argv: []const []const u8, envp: proc.Envp, input: ?[]const u8, new_session: bool, why: *[]const u8, absent: *bool) RunError!Ran {
    const limited = c.limit != null and new_session;
    if (limited) try c.limit.?.check();
    var opts: proc.Options = .{
        .stdin = input,
        .stdout_limit = 64 << 20,
        .stderr_limit = 1 << 20,
        .timeout_ms = null,
        .new_session = limited,
        .exec_error = true,
    };
    if (limited) {
        const l = c.limit.?;
        const left = l.remainingMs();
        if (left <= 0) return error.Deadline;
        opts.timeout_ms = @intCast(@min(left, std.math.maxInt(u32)));
        opts.grace_ms = 0;
        opts.cancel = &l.terminated;
        opts.pgid_out = &child_pgid;
    }
    const r = proc.run(c.arena, exe, argv, envp, opts) catch |err| {
        if (limited) child_pgid.store(0, .seq_cst);
        switch (err) {
            error.TimedOut => return error.Deadline,
            error.Canceled => return error.Terminated,
            else => {
                absent.* = err == error.NotFound or err == error.NotDir;
                why.* = pytext.osError(c.arena, err, argv[0]) catch main_mod.oom();
                return error.CannotRun;
            },
        }
    };
    if (limited) {
        child_pgid.store(0, .seq_cst);
        const l = c.limit.?;
        if (!l.committing.load(.seq_cst)) {
            if (l.terminated.load(.seq_cst)) return error.Terminated;
            if (l.remainingMs() <= 0) return error.Deadline;
        }
    }
    return .{ .code = r.term.code(), .stdout = r.stdout, .stderr = r.stderr };
}

fn executableFile(path: []const u8) bool {
    var zb: [sys.path_max:0]u8 = undefined;
    const z = sys.z(&zb, path) catch return false;
    return linux.errno(linux.faccessat(linux.AT.FDCWD, z.ptr, linux.X_OK, 0)) == .SUCCESS;
}

/// EESSI's own eessi_archdetect.sh stays an external Bash program.
/// An executable file is executed as itself, so the kernel follows its interpreter.
/// A file this user may not execute is handed to `bash --noprofile --norc --`.
fn runArchdetect(c: *Ctx, args: []const []const u8, env: Map, why: *[]const u8) RunError!Ran {
    const stripped = envmap.stripStartup(c.arena, env) catch return error.Unexpected;
    const script = args[0];
    if (executableFile(script)) {
        return runCaptured(c, args, stripped, null, c.limit != null, why);
    }
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(c.arena, &.{ "bash", "--noprofile", "--norc", "--" }) catch return error.Unexpected;
    argv.appendSlice(c.arena, args) catch return error.Unexpected;
    return runCaptured(c, argv.items, stripped, null, c.limit != null, why);
}

// ---- probes ------------------------------------------------------------

/// What `probeCpu` found.
pub const CpuProbe = struct {
    /// `ok`: a target was found; `none`: no candidate has a software
    /// directory; `error`: the detection could not be run or read.
    status: enum { ok, none, @"error" },
    /// This node's CPU target, set when the status is `ok`.
    target: []const u8 = "",
    /// The detection's candidates, best first, without those the waitpkg rule
    /// drops.
    candidates: []const []const u8 = &.{},
    /// Why the status is `error`.
    err: []const u8 = "",
    /// The target again when the waitpkg rule changed the choice, for the
    /// reload to pin with EESSI_SOFTWARE_SUBDIR_OVERRIDE; empty otherwise.
    override: []const u8 = "",
};

/// What `probeAccel` found.
pub const AccelProbe = struct {
    /// `ok`: an accelerator subdirectory; `none`: no accelerator; `error`:
    /// the detection could not be run or printed something else.
    status: enum { ok, none, @"error" },
    /// The accelerator subdirectory, such as accel/nvidia/cc90.
    subdir: []const u8 = "",
    /// Why the status is `error`.
    err: []const u8 = "",
};

fn isFile(path: []const u8) bool {
    const st = fsx.statAtFlags(fsx.cwd, path, linux.AT.STATX_DONT_SYNC, fsx.type_statx_mask) catch return false;
    return st.isReg();
}

fn isDir(path: []const u8) bool {
    const st = fsx.statAtFlags(fsx.cwd, path, linux.AT.STATX_DONT_SYNC, fsx.type_statx_mask) catch return false;
    return st.isDir();
}

/// A directory this user owns that no other user can write to, or a
/// sticky directory owned by root or this user. A shared writable parent
/// without the sticky bit lets another user rename a new workspace out
/// from under the restore.
fn stickyOrPrivateDir(path: []const u8) bool {
    if (!text.safeAbsolute(path)) return false;
    const st = fsx.statAtFlags(
        fsx.cwd,
        path,
        linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT | linux.AT.STATX_DONT_SYNC,
        fsx.default_statx_mask,
    ) catch return false;
    if (!st.isDir()) return false;
    const uid = sys.getuid();
    if (st.uid == uid and st.mode & 0o022 == 0) return true;
    return (st.uid == 0 or st.uid == uid) and (st.mode & 0o1000 != 0);
}

fn charCount(s: []const u8) usize {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += text.nextChar(s[i..]).len;
    return n;
}

/// parse_cpu_line: exactly one non-empty line without controls, split at ':'.
fn parseCpuLine(arena: Allocator, stdout: []const u8) Allocator.Error!?[]const []const u8 {
    if (std.mem.findScalar(u8, stdout, 0) != null or charCount(stdout) > max_arch_stdout) return null;
    var nonempty: std.ArrayList([]const u8) = .empty;
    var lines = text.splitLines(stdout);
    while (lines.next()) |l| if (l.len > 0) try nonempty.append(arena, l);
    if (nonempty.items.len != 1) return null;
    const line = nonempty.items[0];
    for (line) |b| if (b < 32) return null;
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, line, ':');
    while (it.next()) |p| try parts.append(arena, p);
    return parts.items;
}

fn completeCpuinfo(data: []const u8, saw_past_cap: bool) []const u8 {
    if (!saw_past_cap or data.len == 0 or data[data.len - 1] == '\n') return data;
    const nl = std.mem.lastIndexOfScalar(u8, data, '\n') orelse return data[0..0];
    return data[0 .. nl + 1];
}

/// read_cpu_flags: the flags every complete `flags:` line of a cpuinfo file shares.
/// The read keeps at most 16 MiB.
/// A line the cap cuts is left out.
pub fn readCpuFlags(arena: Allocator, path: []const u8) []const []const u8 {
    if (path.len == 0) return &.{};
    const fd = sys.openat(fsx.cwd, path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .NOFOLLOW = true }, 0) catch return &.{};
    defer sys.close(fd);
    const st = fsx.fstat(fd) catch return &.{};
    if (!st.isReg() or st.nlink != 1 or st.mode & 0o002 != 0) return &.{};
    if (st.uid != sys.getuid() and st.uid != 0) return &.{};
    var data: std.ArrayList(u8) = .empty;
    var buf: [64 * 1024]u8 = undefined;
    var saw_past_cap = false;
    while (data.items.len < cpuinfo_read_max) {
        const n = sys.read(fd, &buf) catch return &.{};
        if (n == 0) break;
        const room = cpuinfo_read_max - data.items.len;
        const take = @min(n, room);
        data.appendSlice(arena, buf[0..take]) catch return &.{};
        if (n > room) {
            saw_past_cap = true;
            break;
        }
    }
    if (!saw_past_cap and data.items.len == cpuinfo_read_max) {
        var probe: [1]u8 = undefined;
        const extra = sys.read(fd, &probe) catch return &.{};
        if (extra != 0) saw_past_cap = true;
    }
    const body = completeCpuinfo(data.items, saw_past_cap);
    var common_set: ?std.StringArrayHashMapUnmanaged(void) = null;
    var it = std.mem.splitScalar(u8, body, '\n');
    while (it.next()) |line| {
        var i: usize = foldedWord(line, "flags") orelse continue;
        while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
        if (i >= line.len or line[i] != ':') continue;
        i += 1;
        var set: std.StringArrayHashMapUnmanaged(void) = .empty;
        // The file is decoded with 'replace' and split on Unicode whitespace.
        const rest = text.decodeReplace(arena, line[i..]) catch return &.{};
        for (text.pySplit(arena, rest) catch return &.{}) |flag| set.put(arena, flag, {}) catch return &.{};
        if (common_set) |*cs| {
            var keep: std.StringArrayHashMapUnmanaged(void) = .empty;
            for (cs.keys()) |k| if (set.contains(k)) keep.put(arena, k, {}) catch return &.{};
            cs.* = keep;
        } else common_set = set;
    }
    return if (common_set) |cs| cs.keys() else &.{};
}

pub fn candidateSupportsCpu(candidate: []const u8, flags: []const []const u8) bool {
    const leaf = candidate[if (std.mem.findScalarLast(u8, candidate, '/')) |i| i + 1 else 0..];
    var buf: [128]u8 = undefined;
    if (leaf.len > buf.len) return true;
    const march = buf[0..leaf.len];
    for (leaf, 0..) |ch, i| march[i] = if (ch == '-') '_' else ch;
    if (!text.inList(&waitpkg_marches, march)) return true;
    return text.inList(flags, "waitpkg");
}

fn decodeReplace(c: *Ctx, s: []const u8) []const u8 {
    return text.decodeReplace(c.arena, s) catch s;
}

fn line1(c: *Ctx, s: []const u8, limit: usize) []const u8 {
    return text.oneLine(c.arena, s, limit) catch s;
}

// sched_getaffinity and cpuset lists name processors in this range. A bind
// mask with a bit past it is not a CPU set: applying the low bits alone
// would hide a processor the mask named.
pub const cpu_id_max: usize = 4096;

pub const CpuSet = struct {
    words: [cpu_id_max / 64]u64 = std.mem.zeroes([cpu_id_max / 64]u64),

    pub fn add(s: *CpuSet, cpu: usize) void {
        if (cpu >= cpu_id_max) return;
        s.words[cpu / 64] |= @as(u64, 1) << @intCast(cpu % 64);
    }

    pub fn has(s: CpuSet, cpu: usize) bool {
        if (cpu >= cpu_id_max) return false;
        return s.words[cpu / 64] & (@as(u64, 1) << @intCast(cpu % 64)) != 0;
    }

    pub fn bitAnd(a: CpuSet, b: CpuSet) CpuSet {
        var out: CpuSet = .{};
        for (a.words, 0..) |word, i| out.words[i] = word & b.words[i];
        return out;
    }

    pub fn count(s: CpuSet) usize {
        var n: usize = 0;
        for (s.words) |w| n += @popCount(w);
        return n;
    }

    pub fn eql(a: CpuSet, b: CpuSet) bool {
        return std.mem.eql(u64, &a.words, &b.words);
    }

    fn sortedIds(s: CpuSet, arena: Allocator) Allocator.Error![]usize {
        var out: std.ArrayList(usize) = .empty;
        for (s.words, 0..) |word, wi| {
            var w = word;
            while (w != 0) : (w &= w - 1) try out.append(arena, wi * 64 + @ctz(w));
        }
        return out.toOwnedSlice(arena);
    }
};

fn parseUsize(s: []const u8) ?usize {
    if (s.len == 0) return null;
    var n: usize = 0;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return null;
        const d: usize = ch - '0';
        if (n > (std.math.maxInt(usize) - d) / 10) return null;
        n = n * 10 + d;
    }
    return n;
}

/// The characters int() skips around its text: ASCII whitespace and the
/// whitespace outside ASCII. It does not skip U+001C to U+001F, which
/// str.strip() removes.
fn intSpace(cp: u21) bool {
    return switch (cp) {
        ' ', '\t', '\n', 0x0b, 0x0c, '\r' => true,
        0x1c...0x1f => false,
        else => cp >= 0x80 and text.pyWhitespace(cp),
    };
}

fn hexDigitValue(cp: u21) ?u4 {
    return switch (cp) {
        'a'...'f' => @intCast(cp - 'a' + 10),
        'A'...'F' => @intCast(cp - 'A' + 10),
        else => text.decimalDigit(cp),
    };
}

/// Bits of one hex mask, the text after the `0x` prefix, read as int(text,
/// 16) reads it: a decimal digit of any script is that digit, one underscore
/// may follow the prefix and sit between digits, and whitespace may follow
/// the digits. False when the text is not such a number, or names a bit at
/// or past `cpu_id_max`.
fn addHexMask(set: *CpuSet, tail: []const u8) bool {
    var end: usize = 0;
    var i: usize = 0;
    while (i < tail.len) {
        const ch = text.nextChar(tail[i..]);
        const cp = ch.cp orelse return false;
        i += ch.len;
        if (!intSpace(cp)) end = i;
    }
    var body = tail[0..end];
    if (body.len > 0 and body[0] == '_') body = body[1..];
    var count: usize = 0;
    var after_digit = false;
    i = 0;
    while (i < body.len) {
        const ch = text.nextChar(body[i..]);
        const cp = ch.cp orelse return false;
        i += ch.len;
        if (cp == '_') {
            if (!after_digit) return false;
            after_digit = false;
            continue;
        }
        if (hexDigitValue(cp) == null) return false;
        count += 1;
        after_digit = true;
    }
    if (!after_digit) return false;
    var seen: usize = 0;
    i = 0;
    while (i < body.len) {
        const ch = text.nextChar(body[i..]);
        i += ch.len;
        const val = hexDigitValue(ch.cp orelse return false) orelse continue;
        const first_bit = (count - 1 - seen) * 4;
        seen += 1;
        for (0..4) |b| {
            if (val & (@as(u4, 1) << @intCast(b)) != 0) {
                if (first_bit + b >= cpu_id_max) return false;
                set.add(first_bit + b);
            }
        }
    }
    return true;
}

/// parse_cpu_spec: a hex mask, a 0-3,8 list, or a cpu[0-3] hostlist.
/// A comma-separated list of hex masks is their union, which is the string
/// Slurm stores for --cpu-bind=mask_cpu.
pub fn parseCpuSpec(spec: []const u8) ?CpuSet {
    const raw = text.pyStrip(spec);
    if (raw.len == 0) return null;
    if (std.mem.startsWith(u8, raw, "0x") or std.mem.startsWith(u8, raw, "0X")) {
        var set: CpuSet = .{};
        var parts = std.mem.splitScalar(u8, raw, ',');
        while (parts.next()) |part| {
            const piece = std.mem.trim(u8, part, " ");
            if (!std.mem.startsWith(u8, piece, "0x") and !std.mem.startsWith(u8, piece, "0X")) return null;
            if (!addHexMask(&set, piece[2..])) return null;
        }
        return set;
    }
    var body = raw;
    if (std.mem.endsWith(u8, raw, "]")) {
        const open = std.mem.indexOfScalar(u8, raw, '[') orelse return null;
        if (std.mem.indexOfScalar(u8, raw[open + 1 ..], '[') != null) return null;
        const name = raw[0..open];
        if (name.len != 0 and !std.ascii.eqlIgnoreCase(name, "cpu")) return null;
        body = raw[open + 1 .. raw.len - 1];
    } else if (std.mem.indexOfScalar(u8, raw, '[') != null) {
        return null;
    }
    if (body.len == 0) return null;
    var set: CpuSet = .{};
    var i: usize = 0;
    var saw = false;
    var trailing_comma = false;
    while (i < body.len) {
        if (body[i] == ' ') {
            i += 1;
            continue;
        }
        trailing_comma = false;
        const start_i = i;
        while (i < body.len and body[i] >= '0' and body[i] <= '9') i += 1;
        const start = parseUsize(body[start_i..i]) orelse return null;
        if (start >= cpu_id_max) return null;
        if (i < body.len and body[i] == '-') {
            i += 1;
            const end_i = i;
            while (i < body.len and body[i] >= '0' and body[i] <= '9') i += 1;
            const end = parseUsize(body[end_i..i]) orelse return null;
            if (end < start or end >= cpu_id_max) return null;
            var cpu = start;
            while (cpu <= end) : (cpu += 1) set.add(cpu);
        } else set.add(start);
        saw = true;
        if (i < body.len and body[i] == ' ') {
            while (i < body.len and body[i] == ' ') i += 1;
        }
        if (i < body.len) {
            if (body[i] != ',') return null;
            trailing_comma = true;
            i += 1;
        }
    }
    if (!saw or trailing_comma) return null;
    return set;
}

fn readFile(arena: Allocator, path: []const u8, max: usize) ?[]u8 {
    const opened = fsx.openRegularNoAtime(fsx.cwd, path, true) catch return null;
    defer sys.close(opened.fd);
    defer fsx.adviseDontNeed(opened.fd);
    return fsx.readAll(arena, opened.fd, max) catch null;
}

fn hasCgroupController(controllers: []const u8, wanted: []const u8) bool {
    var it = std.mem.splitScalar(u8, controllers, ',');
    while (it.next()) |name| if (std.mem.eql(u8, name, wanted)) return true;
    return false;
}

/// The directory that `rel` names under `base`, with empty, `.` and `..`
/// components resolved. Null when a `..` climbs above `base` or `rel` holds
/// a NUL byte.
fn confinedDir(arena: Allocator, base: []const u8, rel: []const u8) ?[]const u8 {
    if (std.mem.findScalar(u8, rel, 0) != null) return null;
    var kept: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (kept.items.len == 0) return null;
            _ = kept.pop();
            continue;
        }
        kept.append(arena, part) catch return null;
    }
    const root = trimMount(base);
    var out: std.ArrayList(u8) = .empty;
    if (!std.mem.eql(u8, root, "/")) out.appendSlice(arena, root) catch return null;
    for (kept.items) |part| {
        out.append(arena, '/') catch return null;
        out.appendSlice(arena, part) catch return null;
    }
    if (out.items.len == 0) return "/";
    return out.items;
}

/// True when a component of `path` is `..` or `path` holds a NUL byte.
fn climbsOut(path: []const u8) bool {
    if (std.mem.findScalar(u8, path, 0) != null) return true;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| if (std.mem.eql(u8, part, "..")) return true;
    return false;
}

fn cgroupDirectoriesFrom(arena: Allocator, cgroup_text: []const u8, cgroup_root: []const u8) []const []const u8 {
    const trimmed_root = std.mem.trimEnd(u8, cgroup_root, "/");
    const root = if (trimmed_root.len == 0) "/" else trimmed_root;
    var dirs: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, cgroup_text, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        var parts = std.mem.splitScalar(u8, line, ':');
        const hier = parts.next() orelse continue;
        const controllers = parts.next() orelse continue;
        _ = parts.peek() orelse continue;
        var path = parts.rest();
        if (path.len == 0 or path[0] != '/') {
            path = std.fmt.allocPrint(arena, "/{s}", .{path}) catch return &.{};
        }
        const rel = if (std.mem.eql(u8, path, "/")) "" else path;
        if (std.mem.eql(u8, hier, "0") and controllers.len == 0) {
            const full = confinedDir(arena, root, rel) orelse continue;
            dirs.append(arena, full) catch return &.{};
        } else if (hasCgroupController(controllers, "cpuset")) {
            const cpuset_root = if (std.mem.eql(u8, root, "/")) "/cpuset" else std.fmt.allocPrint(arena, "{s}/cpuset", .{root}) catch return &.{};
            const cpuset_dir = confinedDir(arena, cpuset_root, rel) orelse continue;
            const full = confinedDir(arena, root, rel) orelse continue;
            dirs.append(arena, cpuset_dir) catch return &.{};
            dirs.append(arena, full) catch return &.{};
        }
    }
    return dirs.items;
}

fn cgroupDirectories(arena: Allocator, cgroup_text: []const u8) []const []const u8 {
    return cgroupDirectoriesFrom(arena, cgroup_text, "/sys/fs/cgroup");
}

const CgroupLine = struct {
    hier: []const u8,
    controllers: []const u8,
    path: []const u8,
};

fn parseCgroupLine(arena: Allocator, line: []const u8) ?CgroupLine {
    var parts = std.mem.splitScalar(u8, line, ':');
    const hier = parts.next() orelse return null;
    const controllers = parts.next() orelse return null;
    _ = parts.peek() orelse return null;
    var path = parts.rest();
    if (path.len == 0 or path[0] != '/') {
        path = std.fmt.allocPrint(arena, "/{s}", .{path}) catch return null;
    }
    return .{ .hier = hier, .controllers = controllers, .path = path };
}

const CgroupMount = struct {
    root: []const u8,
    point: []const u8,
    v2: bool,
    cpuset: bool,
};

/// Mirrors share/sitepath.py _unescape. The guard is one file and does not
/// import that script. mountinfo writes space, tab, newline and backslash
/// as \ooo.
fn unescapeMountinfo(arena: Allocator, raw: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '\\') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (raw[i] == '\\' and i + 4 <= raw.len) {
            if (octalByte(raw[i + 1 .. i + 4])) |value| {
                out.append(arena, value) catch return null;
                i += 4;
                continue;
            }
        }
        out.append(arena, raw[i]) catch return null;
        i += 1;
    }
    return out.items;
}

fn octalByte(digits: []const u8) ?u8 {
    if (digits.len != 3) return null;
    var value: u16 = 0;
    for (digits) |ch| {
        if (ch < '0' or ch > '7') return null;
        value = value * 8 + (ch - '0');
    }
    if (value > 255) return null;
    return @intCast(value);
}

fn absMountPath(path: []const u8) bool {
    if (path.len == 0 or path[0] != '/') return false;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| if (std.mem.eql(u8, part, "..")) return false;
    return true;
}

fn trimMount(path: []const u8) []const u8 {
    if (std.mem.eql(u8, path, "/")) return path;
    const trimmed = std.mem.trimEnd(u8, path, "/");
    return if (trimmed.len == 0) "/" else trimmed;
}

fn controllersAllow(arena: Allocator, directory: []const u8) bool {
    const dir = if (std.mem.eql(u8, directory, "/")) "" else directory;
    const path = std.fmt.allocPrint(arena, "{s}/cgroup.controllers", .{dir}) catch return false;
    const raw = readFile(arena, path, 65536) orelse return true;
    const decoded = text.decodeReplace(arena, raw) catch return false;
    const words = text.pySplit(arena, decoded) catch return false;
    for (words) |word| if (std.mem.eql(u8, word, "cpuset")) return true;
    return false;
}

fn mountRel(mount_root: []const u8, cgroup_path: []const u8) ?[]const u8 {
    const root = trimMount(mount_root);
    if (std.mem.eql(u8, root, "/")) return if (std.mem.eql(u8, cgroup_path, "/")) "" else cgroup_path;
    if (std.mem.eql(u8, cgroup_path, root)) return "";
    if (cgroup_path.len > root.len and std.mem.startsWith(u8, cgroup_path, root) and cgroup_path[root.len] == '/') {
        return cgroup_path[root.len..];
    }
    return null;
}

fn parseCgroupMounts(arena: Allocator, mount_text: []const u8) ?[]const CgroupMount {
    var mounts: std.ArrayList(CgroupMount) = .empty;
    const sep = common.simd.Finder.init(" - ");
    var it = std.mem.splitScalar(u8, mount_text, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        const cut = sep.find(line) orelse continue;
        const head = line[0..cut];
        const tail = line[cut + 3 ..];
        var head_it = std.mem.tokenizeScalar(u8, head, ' ');
        var n: usize = 0;
        var root_field: []const u8 = "";
        var point_field: []const u8 = "";
        while (head_it.next()) |field| {
            if (n == 3) root_field = field;
            if (n == 4) point_field = field;
            n += 1;
        }
        if (n < 6) continue;
        var tail_it = std.mem.tokenizeScalar(u8, tail, ' ');
        const fstype = tail_it.next() orelse continue;
        if (!std.mem.eql(u8, fstype, "cgroup") and !std.mem.eql(u8, fstype, "cgroup2")) continue;
        _ = tail_it.next();
        const opts = tail_it.next() orelse "";
        const root = trimMount(unescapeMountinfo(arena, root_field) orelse return null);
        const point = trimMount(unescapeMountinfo(arena, point_field) orelse return null);
        mounts.append(arena, .{
            .root = root,
            .point = point,
            .v2 = std.mem.eql(u8, fstype, "cgroup2"),
            .cpuset = hasCgroupController(opts, "cpuset"),
        }) catch return null;
    }
    return mounts.items;
}

const MountHit = struct { set: ?CpuSet = null, dotdot: bool = false };

fn tryCgroupMounts(
    arena: Allocator,
    mounts: []const CgroupMount,
    v2: bool,
    cgroup_path: []const u8,
) ?MountHit {
    var matches: std.ArrayList(usize) = .empty;
    for (mounts, 0..) |mount, index| {
        if (mount.v2 != v2) continue;
        if (!v2 and !mount.cpuset) continue;
        if (mountRel(mount.root, cgroup_path) == null) continue;
        matches.append(arena, index) catch return null;
    }
    var cursor: usize = 1;
    while (cursor < matches.items.len) : (cursor += 1) {
        var slot = cursor;
        while (slot > 0 and mounts[matches.items[slot]].root.len > mounts[matches.items[slot - 1]].root.len) : (slot -= 1) {
            const tmp = matches.items[slot - 1];
            matches.items[slot - 1] = matches.items[slot];
            matches.items[slot] = tmp;
        }
    }
    var hit: MountHit = .{};
    var usable = false;
    for (matches.items) |index| {
        const mount = mounts[index];
        if (!absMountPath(mount.root) or !absMountPath(mount.point)) {
            hit.dotdot = true;
            continue;
        }
        usable = true;
        const rel = mountRel(mount.root, cgroup_path) orelse continue;
        const directory = confinedDir(arena, mount.point, rel) orelse continue;
        if (walkCpuset(arena, directory, trimMount(mount.point))) |set| {
            hit.set = set;
            return hit;
        }
    }
    if (usable) hit.dotdot = false;
    return hit;
}

/// The cgroup v2 boundary: at most 64 parents, and the directory stays
/// equal to `root` or inside `root` + "/". `root` "/" allows any absolute path.
fn walkCpuset(arena: Allocator, start: []const u8, root: []const u8) ?CpuSet {
    if (climbsOut(start)) return null;
    var directory = start;
    var hop: usize = 0;
    while (hop < 64 and (std.mem.eql(u8, directory, root) or std.mem.startsWith(u8, directory, root) and (std.mem.eql(u8, root, "/") or directory[root.len] == '/'))) : (hop += 1) {
        const eff_dir = if (std.mem.eql(u8, directory, "/")) "" else directory;
        const eff = std.fmt.allocPrint(arena, "{s}/cpuset.cpus.effective", .{eff_dir}) catch return null;
        if (readFile(arena, eff, 65536)) |raw| {
            const trimmed = text.pyStrip(raw);
            if (trimmed.len > 0 and controllersAllow(arena, directory)) {
                if (parseCpuSpec(trimmed)) |set| return set;
            }
        }
        const parent = std.fs.path.dirname(directory) orelse break;
        if (std.mem.eql(u8, parent, directory)) break;
        directory = parent;
    }
    return null;
}

fn cgroupCpusLegacy(arena: Allocator, cgroup_text: []const u8, root: []const u8) ?CpuSet {
    for (cgroupDirectoriesFrom(arena, cgroup_text, root)) |start| {
        if (walkCpuset(arena, start, root)) |set| return set;
    }
    return null;
}

fn mountinfoBeside(arena: Allocator, proc_cgroup_path: []const u8) ?[]const u8 {
    const dir = std.fs.path.dirname(proc_cgroup_path) orelse ".";
    return std.fmt.allocPrint(arena, "{s}/mountinfo", .{dir}) catch null;
}

fn cgroupCpusMounted(
    arena: Allocator,
    root: []const u8,
    cgroup_text: []const u8,
    mount_text: []const u8,
) ?CpuSet {
    const mounts = parseCgroupMounts(arena, mount_text) orelse return null;
    var dotdot = false;
    var it = std.mem.splitScalar(u8, cgroup_text, '\n');
    while (it.next()) |raw_line| {
        const parsed = parseCgroupLine(arena, std.mem.trimEnd(u8, raw_line, "\r")) orelse continue;
        const v2 = std.mem.eql(u8, parsed.hier, "0") and parsed.controllers.len == 0;
        if (!v2 and !hasCgroupController(parsed.controllers, "cpuset")) continue;
        const hit = tryCgroupMounts(arena, mounts, v2, parsed.path) orelse return null;
        if (hit.set) |set| return set;
        if (hit.dotdot) dotdot = true;
    }
    if (dotdot) return cgroupCpusLegacy(arena, cgroup_text, root);
    return null;
}

/// The cpuset of the cgroup named by `proc_cgroup_path`, read under `cgroup_root`.
/// A NUL byte is refused.
/// A `..` that climbs above the cgroup root or the cgroup mount is refused.
/// A `..` that stays inside that root is resolved.
pub fn cgroupCpusFrom(arena: Allocator, proc_cgroup_path: []const u8, cgroup_root: []const u8) ?CpuSet {
    const trimmed_root = std.mem.trimEnd(u8, cgroup_root, "/");
    const root = if (trimmed_root.len == 0) "/" else trimmed_root;
    const cgroup_text = readFile(arena, proc_cgroup_path, 1 << 20) orelse return null;
    const mount_path = mountinfoBeside(arena, proc_cgroup_path) orelse
        return cgroupCpusLegacy(arena, cgroup_text, root);
    const mount_text = readFile(arena, mount_path, 1 << 20) orelse
        return cgroupCpusLegacy(arena, cgroup_text, root);
    return cgroupCpusMounted(arena, root, cgroup_text, mount_text);
}

pub fn cgroupCpus(arena: Allocator) ?CpuSet {
    return cgroupCpusFrom(arena, "/proc/self/cgroup", "/sys/fs/cgroup");
}

test "cgroupDirectories preserves colons in paths and requires exact cpuset controller" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const dirs = cgroupDirectories(a, "2:mycpuset:/ignored\n0::/system.slice/job:42\n");
    try std.testing.expectEqual(@as(usize, 1), dirs.len);
    try std.testing.expectEqualStrings("/sys/fs/cgroup/system.slice/job:42", dirs[0]);
}

pub fn schedCpus() ?CpuSet {
    var buf: [cpu_id_max / 8]u8 = std.mem.zeroes([cpu_id_max / 8]u8);
    const rc = linux.syscall3(.sched_getaffinity, 0, buf.len, @intFromPtr(&buf));
    const signed: isize = @bitCast(rc);
    if (signed < 0) return null;
    const n: usize = @min(@as(usize, @intCast(signed)), buf.len);
    var set: CpuSet = .{};
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var b: u3 = 0;
        while (true) : (b += 1) {
            if (buf[i] & (@as(u8, 1) << b) != 0) set.add(i * 8 + b);
            if (b == 7) break;
        }
    }
    return set;
}

pub fn bindCpus(env: Map) ?CpuSet {
    const listed = text.pyStrip(env.get("SLURM_CPU_BIND_LIST") orelse "");
    if (listed.len > 0) return parseCpuSpec(listed);
    const verbose = text.pyStrip(env.get("SLURM_CPU_BIND") orelse "");
    const colon = std.mem.lastIndexOfScalar(u8, verbose, ':') orelse return null;
    return parseCpuSpec(text.pyStrip(verbose[colon + 1 ..]));
}

pub const TaskCpuBounds = struct { allowed: ?CpuSet, base_cpus: ?CpuSet };

pub fn taskCpuBounds(env: Map, affinity: ?CpuSet, cgroup: ?CpuSet) TaskCpuBounds {
    const base_cpus: ?CpuSet = cgroup orelse affinity;
    const bind = bindCpus(env);
    var allowed = affinity orelse cgroup orelse bind orelse return .{ .allowed = null, .base_cpus = null };
    if (affinity) |a| allowed = allowed.bitAnd(a);
    if (cgroup) |cg| allowed = allowed.bitAnd(cg);
    if (bind) |bd| allowed = allowed.bitAnd(bd);
    return .{ .allowed = allowed, .base_cpus = base_cpus };
}

/// task_cpu_ids: the intersection of affinity, cpuset, and the Slurm bind list.
fn taskCpuIds(arena: Allocator, env: Map) ?CpuSet {
    return taskCpuBounds(env, schedCpus(), cgroupCpus(arena)).allowed;
}

/// `"_".join(key.split()).lower()`.
fn normKey(arena: Allocator, key: []const u8) []const u8 {
    const words = text.pySplit(arena, key) catch return key;
    const joined = std.mem.join(arena, "_", words) catch return key;
    return text.pyLower(arena, joined) catch key;
}

const ProcessorId = struct { id: ?usize };

/// The bytes at the start of `line` that spell the lower case ASCII `word`,
/// as a case-insensitive Python regular expression matches it: a letter
/// matches its other case, and U+017F, the long s, matches an s. Null when
/// the line does not start with the word.
fn foldedWord(line: []const u8, word: []const u8) ?usize {
    var at: usize = 0;
    for (word) |want| {
        if (at >= line.len) return null;
        if (want == 's' and line.len - at >= 2 and line[at] == 0xc5 and line[at + 1] == 0xbf) {
            at += 2;
            continue;
        }
        if (std.ascii.toLower(line[at]) != want) return null;
        at += 1;
    }
    return at;
}

/// The value of a run of decimal digits of any script, null when it does not
/// fit in a usize.
fn decimalRun(digits: []const u8) ??usize {
    var value: usize = 0;
    var overflow = false;
    var i: usize = 0;
    if (digits.len == 0) return null;
    while (i < digits.len) {
        const ch = text.nextChar(digits[i..]);
        const digit = text.decimalDigit(ch.cp orelse return null) orelse return null;
        i += ch.len;
        if (overflow) continue;
        const scaled = std.math.mul(usize, value, 10) catch {
            overflow = true;
            continue;
        };
        value = std.math.add(usize, scaled, digit) catch {
            overflow = true;
            continue;
        };
    }
    return if (overflow) @as(?usize, null) else value;
}

fn processorId(line: []const u8) ?ProcessorId {
    const t = text.pyStrip(line);
    var i: usize = foldedWord(t, "processor") orelse return null;
    while (i < t.len and (t[i] == ' ' or t[i] == '\t')) i += 1;
    if (i >= t.len or t[i] != ':') return null;
    i += 1;
    while (i < t.len and (t[i] == ' ' or t[i] == '\t')) i += 1;
    const id = decimalRun(t[i..]) orelse return null;
    return .{ .id = id };
}

const CpuField = struct { norm: []const u8, raw: []const u8, value: []const u8 };

fn cpuField(arena: Allocator, line: []const u8) ?CpuField {
    const trimmed = text.pyStrip(line);
    const colon = std.mem.indexOfScalar(u8, trimmed, ':') orelse return null;
    const raw = text.pyStrip(trimmed[0..colon]);
    if (raw.len == 0) return null;
    return .{
        .norm = normKey(arena, raw),
        .raw = raw,
        .value = text.pyStrip(trimmed[colon + 1 ..]),
    };
}

fn isFlagKey(norm: []const u8) bool {
    return std.mem.eql(u8, norm, "flags") or std.mem.eql(u8, norm, "features") or std.mem.eql(u8, norm, "isa");
}

fn fieldValue(fields: []const CpuField, norm: []const u8) ?[]const u8 {
    for (fields) |f| if (std.mem.eql(u8, f.norm, norm)) return f.value;
    return null;
}

fn sameFields(a: []const CpuField, b: []const CpuField) bool {
    for (a) |f| {
        const first_a = fieldValue(a, f.norm) orelse continue;
        if (!std.mem.eql(u8, f.value, first_a)) continue;
        const first_b = fieldValue(b, f.norm) orelse return false;
        if (!std.mem.eql(u8, first_a, first_b)) return false;
    }
    for (b) |f| {
        if (fieldValue(a, f.norm) == null) return false;
    }
    return true;
}

fn tokenSet(arena: Allocator, value: []const u8) std.BufSet {
    var set = std.BufSet.init(arena);
    const tokens = text.pySplit(arena, value) catch return set;
    for (tokens) |tok| set.insert(tok) catch {};
    return set;
}

fn flagTokens(arena: Allocator, fields: []const CpuField, norm: []const u8) std.BufSet {
    // fieldValue keeps the first line. A rewritten record has to intersect
    // every flags, features, or isa line in the block, then across blocks.
    var shared: ?std.BufSet = null;
    var saw = false;
    for (fields) |f| {
        if (!std.mem.eql(u8, f.norm, norm)) continue;
        saw = true;
        var tokens = tokenSet(arena, f.value);
        if (shared) |*got| {
            var next = std.BufSet.init(arena);
            var kit = got.iterator();
            while (kit.next()) |tok| if (tokens.contains(tok.*)) next.insert(tok.*) catch {};
            shared = next;
        } else shared = tokens;
    }
    if (!saw) return std.BufSet.init(arena);
    return shared orelse std.BufSet.init(arena);
}

const CpuBlock = struct { id: ?usize, fields: []const CpuField };

fn resolveLxcfsLogicalIds(arena: Allocator, blocks: []const CpuBlock, base_cpus: ?CpuSet) ?[]?usize {
    const out = arena.alloc(?usize, blocks.len) catch return null;
    var raw_set: CpuSet = .{};
    var seq = true;
    for (blocks, 0..) |b, idx| {
        out[idx] = b.id;
        const id = b.id orelse {
            seq = false;
            continue;
        };
        if (id >= cpu_id_max or id != idx) {
            seq = false;
        } else raw_set.add(id);
    }
    if (base_cpus) |bc| {
        if (seq and blocks.len > 0 and blocks.len == bc.count() and !raw_set.eql(bc)) {
            const ids = bc.sortedIds(arena) catch return null;
            if (ids.len == blocks.len) for (ids, 0..) |lid, idx| {
                out[idx] = lid;
            };
        }
    }
    return out;
}

/// scope_cpuinfo: null when the text is already the allowed processors.
pub fn scopeCpuinfoWithBase(arena: Allocator, cpuinfo: []const u8, allowed: CpuSet, base_cpus: ?CpuSet) ?[]const u8 {
    var blocks: std.ArrayList(CpuBlock) = .empty;
    var cur_id: ?ProcessorId = null;
    var cur: std.ArrayList(CpuField) = .empty;
    var lines = text.splitLines(cpuinfo);
    while (lines.next()) |line| {
        // The header line is read as a field too, as Python reads it: a
        // header spelled with a long s keeps that letter in its field name,
        // so the field is not dropped as the processor one.
        if (processorId(line)) |pid| {
            if (cur_id) |prev| blocks.append(arena, .{ .id = prev.id, .fields = cur.toOwnedSlice(arena) catch return null }) catch return null;
            cur = .empty;
            cur_id = pid;
        }
        if (cur_id == null) continue;
        if (cpuField(arena, line)) |f| {
            if (!std.mem.eql(u8, f.norm, "processor")) cur.append(arena, f) catch return null;
        }
    }
    if (cur_id) |prev| blocks.append(arena, .{ .id = prev.id, .fields = cur.toOwnedSlice(arena) catch return null }) catch return null;
    if (blocks.items.len == 0) return null;
    const logical_ids = resolveLxcfsLogicalIds(arena, blocks.items, base_cpus) orelse return null;
    var kept: std.ArrayList(CpuBlock) = .empty;
    for (blocks.items, logical_ids) |b, maybe_lid| if (maybe_lid) |lid| if (allowed.has(lid)) kept.append(arena, b) catch return null;
    if (kept.items.len == blocks.items.len and kept.items.len > 0) {
        const base = kept.items[0].fields;
        var same = true;
        for (kept.items[1..]) |b| if (!sameFields(base, b.fields)) {
            same = false;
            break;
        };
        if (same) return null;
    }
    if (kept.items.len == 0) return arena.dupe(u8, "processor : 0\nflags :\n") catch null;
    const first = kept.items[0];
    var out: std.ArrayList(u8) = .empty;
    out.print(arena, "processor : {d}\n", .{first.id.?}) catch return null;
    var seen: std.BufSet = .init(arena);
    for (first.fields) |f| {
        if (seen.contains(f.norm)) continue;
        seen.insert(f.norm) catch return null;
        if (isFlagKey(f.norm)) {
            var shared: ?std.BufSet = null;
            for (kept.items) |b| {
                var tokens = flagTokens(arena, b.fields, f.norm);
                if (shared) |*got| {
                    var next = std.BufSet.init(arena);
                    var kit = got.iterator();
                    while (kit.next()) |tok| if (tokens.contains(tok.*)) next.insert(tok.*) catch return null;
                    shared = next;
                } else shared = tokens;
            }
            out.print(arena, "{s} :", .{f.raw}) catch return null;
            if (shared) |got| {
                var names: std.ArrayList([]const u8) = .empty;
                var kit = got.iterator();
                while (kit.next()) |tok| names.append(arena, tok.*) catch return null;
                std.mem.sort([]const u8, names.items, {}, struct {
                    fn less(_: void, a: []const u8, b: []const u8) bool {
                        return std.mem.lessThan(u8, a, b);
                    }
                }.less);
                for (names.items) |name| out.print(arena, " {s}", .{name}) catch return null;
            }
            out.append(arena, '\n') catch return null;
            continue;
        }
        const value = fieldValue(first.fields, f.norm) orelse continue;
        var agree = true;
        for (kept.items) |b| {
            const other = fieldValue(b.fields, f.norm) orelse {
                agree = false;
                break;
            };
            if (!std.mem.eql(u8, other, value)) {
                agree = false;
                break;
            }
        }
        if (!agree) continue;
        out.print(arena, "{s} : {s}\n", .{ f.raw, value }) catch return null;
    }
    return out.toOwnedSlice(arena) catch null;
}

pub fn scopeCpuinfo(arena: Allocator, cpuinfo: []const u8, allowed: CpuSet) ?[]const u8 {
    return scopeCpuinfoWithBase(arena, cpuinfo, allowed, null);
}

fn unlinkPath(path: []const u8) void {
    var zb: [sys.path_max:0]u8 = undefined;
    const z = sys.z(&zb, path) catch return;
    _ = linux.unlinkat(linux.AT.FDCWD, z.ptr, 0);
}

/// Why `tempCpuFile` gave up: the Python exception class and its text.
const TempFailure = struct { class: []const u8 = "OSError", text: []const u8 = "" };

/// tempfile.mkstemp(prefix="eessi-arch-guard-cpu-") followed by one
/// os.write; a short write is not an error there, nor here.
fn tempCpuFile(c: *Ctx, env: Map, data: []const u8, failure: *TempFailure) error{TempFile}![]const u8 {
    const base = c.temp_dir.get(c.arena, env) catch |err| switch (err) {
        error.OutOfMemory => main_mod.oom(),
        error.NoTempDir => {
            failure.* = .{ .class = "FileNotFoundError", .text = c.temp_dir.message };
            return error.TempFile;
        },
    };
    var refused: ?[]u8 = null;
    const made = fsx.mkstemp(c.arena, base, "eessi-arch-guard-cpu-", &refused) catch |err| switch (err) {
        error.OutOfMemory => main_mod.oom(),
        else => |e| {
            const errno = sys.last_errno;
            if (refused) |path| {
                failure.* = .{ .class = osErrorClass(errno), .text = common.pytext.osError(c.arena, e, path) catch main_mod.oom() };
            } else if (e == error.Exists) {
                failure.* = .{ .class = "FileExistsError", .text = "[Errno 17] No usable temporary file name found" };
            } else {
                failure.* = .{ .class = osErrorClass(errno), .text = sys.describe(e) };
            }
            return error.TempFile;
        },
    };
    const wrote = sys.call(linux.write, .{ made.fd, data.ptr, data.len });
    const write_errno = sys.last_errno;
    // os.close runs in a finally block, so its error replaces that of
    // os.write.
    if (closeFd(made.fd)) |e| {
        failure.* = .{ .class = osErrorClass(e), .text = sys.describeErrno(e) };
        unlinkPath(made.path);
        return error.TempFile;
    }
    _ = wrote catch |err| {
        failure.* = .{ .class = osErrorClass(write_errno), .text = sys.describe(err) };
        unlinkPath(made.path);
        return error.TempFile;
    };
    return made.path;
}

/// os.close: the errno of a failed close(2), or null. EINTR is an error,
/// as os.close raises InterruptedError for it: PEP 475 leaves close out of
/// its retries, because the descriptor is gone on Linux and a second close
/// could hit a descriptor opened since. So the close is not retried here
/// either.
pub fn closeFd(fd: linux.fd_t) ?linux.E {
    const e = linux.errno(linux.close(fd));
    return if (e == .SUCCESS) null else e;
}

const PreparedCpu = struct { path: []const u8, cleanup: ?[]const u8 = null, child: Map };

fn prepareCpuinfoWithTemp(c: *Ctx, env: Map, temp_env: Map, failure: *TempFailure) error{TempFile}!PreparedCpu {
    const explicit = env.get("EESSI_PROC_CPUINFO") orelse "";
    const path: []const u8 = if (explicit.len > 0) explicit else "/proc/cpuinfo";
    const bounds = taskCpuBounds(env, schedCpus(), cgroupCpus(c.arena));
    const allowed = bounds.allowed orelse return .{ .path = path, .child = env };
    const blob = readFile(c.arena, path, cpuinfo_read_max) orelse return .{ .path = path, .child = env };
    const scoped = scopeCpuinfoWithBase(c.arena, blob, allowed, bounds.base_cpus) orelse return .{ .path = path, .child = env };
    const tmp = try tempCpuFile(c, temp_env, scoped, failure);
    var child = envmap.clone(c.arena, env) catch {
        unlinkPath(tmp);
        return .{ .path = path, .child = env };
    };
    child.put(c.arena, "EESSI_PROC_CPUINFO", tmp) catch {
        unlinkPath(tmp);
        return .{ .path = path, .child = env };
    };
    return .{ .path = tmp, .cleanup = tmp, .child = child };
}

fn prepareCpuinfo(c: *Ctx, env: Map, failure: *TempFailure) error{TempFile}!PreparedCpu {
    return prepareCpuinfoWithTemp(c, env, env, failure);
}

/// probe_cpu: this node's CPU target. Runs `eessi_archdetect.sh -a cpupath`
/// from EESSI_INIT_PREFIX on the processors the task may use, drops the
/// candidates whose -march needs waitpkg when a kept processor lacks it, and
/// takes the first candidate with a directory
/// `$EESSI_PREFIX/software/$EESSI_OS_TYPE/<candidate>/software`.
pub fn probeCpu(c: *Ctx, env: Map) Stop!CpuProbe {
    const prefix = env.get("EESSI_PREFIX") orelse empty;
    const os_type = env.get("EESSI_OS_TYPE") orelse empty;
    const init = env.get("EESSI_INIT_PREFIX") orelse empty;
    if (!text.safeAbsolute(prefix) or !text.safeRelSubdir(os_type) or !text.safeAbsolute(init))
        return .{ .status = .@"error", .err = "EESSI_PREFIX, EESSI_OS_TYPE, or EESSI_INIT_PREFIX is missing or unsafe" };
    const script = std.fs.path.join(c.arena, &.{ init, "eessi_archdetect.sh" }) catch return .{ .status = .@"error", .err = "out of memory" };
    if (!isFile(script)) return .{ .status = .@"error", .err = "eessi_archdetect.sh is not available" };
    var temp_failure: TempFailure = .{};
    const prepared = prepareCpuinfo(c, env, &temp_failure) catch {
        os_failure = .{ .class = temp_failure.class, .text = temp_failure.text };
        return error.Os;
    };
    defer if (prepared.cleanup) |p| unlinkPath(p);
    var why: []const u8 = "";
    // The script prints EESSI_SOFTWARE_SUBDIR_OVERRIDE and exits when it is
    // set, ahead of the CPU it would detect. A value that is not a pin is
    // still in this environment; drop it so it cannot replace that CPU.
    var detect = prepared.child;
    if ((detect.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE") orelse empty).len > 0) {
        detect = envmap.clone(c.arena, prepared.child) catch return .{ .status = .@"error", .err = "out of memory" };
        _ = detect.orderedRemove("EESSI_SOFTWARE_SUBDIR_OVERRIDE");
    }
    const r = runArchdetect(c, &.{ script, "-a", "cpupath" }, detect, &why) catch |err| switch (err) {
        error.Deadline, error.Terminated => |e| return e,
        else => return .{ .status = .@"error", .err = c.arena.print("could not run archdetect: {s}", .{why}) catch "could not run archdetect" },
    };
    if (r.code != 0) {
        var stderr_lines = text.splitLines(decodeReplace(c, r.stderr));
        const detail = stderr_lines.next() orelse (c.arena.print("exit {d}", .{exitShown(r.code)}) catch "exit");
        return .{ .status = .@"error", .err = line1(c, detail, 200) };
    }
    const parsed = (parseCpuLine(c.arena, decodeReplace(c, r.stdout)) catch null) orelse
        return .{ .status = .@"error", .err = "cpupath output is not a single line" };
    var cands: std.ArrayList([]const u8) = .empty;
    for (parsed) |p| if (p.len > 0) cands.append(c.arena, p) catch main_mod.oom();
    if (cands.items.len == 0) return .{ .status = .@"error", .err = "cpupath returned no candidates" };
    for (cands.items) |cand| if (!text.safeRelSubdir(cand))
        return .{ .status = .@"error", .candidates = cands.items, .err = "cpupath returned an unsafe candidate" };
    const flags = readCpuFlags(c.arena, prepared.path);
    if (c.limit) |l| try l.check();
    var compatible: std.ArrayList([]const u8) = .empty;
    for (cands.items) |cand| if (candidateSupportsCpu(cand, flags)) compatible.append(c.arena, cand) catch main_mod.oom();
    const chosen = installed(c, prefix, os_type, compatible.items);
    const raw = installed(c, prefix, os_type, cands.items);
    const override = if (chosen.len > 0 and !std.mem.eql(u8, chosen, raw)) chosen else "";
    if (c.limit) |l| try l.check();
    if (chosen.len > 0) return .{ .status = .ok, .target = chosen, .candidates = compatible.items, .override = override };
    return .{ .status = .none, .candidates = compatible.items };
}

/// A signal-killed child shows as a negative return code in Python.
fn exitShown(code: u32) i64 {
    return if (code > 128 and code < 128 + 65) -@as(i64, code - 128) else code;
}

fn installed(c: *Ctx, prefix: []const u8, os_type: []const u8, items: []const []const u8) []const u8 {
    for (items) |item| {
        const d = std.fs.path.join(c.arena, &.{ prefix, "software", os_type, item, "software" }) catch continue;
        if (isDir(d)) return item;
    }
    return "";
}

/// probe_accel: this node's accelerator subdirectory from
/// `eessi_archdetect.sh accelpath`. A nonzero exit or empty output is no
/// accelerator; other output must be one accel/nvidia/ccN or accel/amd/gfxN.
pub fn probeAccel(c: *Ctx, env: Map) Stop!AccelProbe {
    const init = env.get("EESSI_INIT_PREFIX") orelse empty;
    if (!text.safeAbsolute(init)) return .{ .status = .@"error", .err = "EESSI_INIT_PREFIX is missing or unsafe" };
    const script = std.fs.path.join(c.arena, &.{ init, "eessi_archdetect.sh" }) catch return .{ .status = .@"error", .err = "out of memory" };
    if (!isFile(script)) return .{ .status = .@"error", .err = "eessi_archdetect.sh is not available" };
    var why: []const u8 = "";
    const r = runArchdetect(c, &.{ script, "accelpath" }, env, &why) catch |err| switch (err) {
        error.Deadline, error.Terminated => |e| return e,
        else => return .{ .status = .@"error", .err = c.arena.print("could not run archdetect: {s}", .{why}) catch "could not run archdetect" },
    };
    if (r.code != 0) return .{ .status = .none };
    const out = text.pyStrip(decodeReplace(c, r.stdout));
    if (out.len == 0) return .{ .status = .none };
    if (std.mem.findAny(u8, out, "\n\r") != null or !text.accelSubdir(out))
        return .{ .status = .@"error", .err = "accelpath output is not an accelerator subdirectory" };
    if (c.limit) |l| try l.check();
    return .{ .status = .ok, .subdir = out };
}

/// lmod_invocable: whether LMOD_CMD can be run as given: not empty, not an
/// option, no line break or NUL, and a regular file this user may execute.
pub fn lmodInvocable(path: []const u8) bool {
    if (path.len == 0 or path[0] == '-' or text.hasLineBreakOrNul(path)) return false;
    if (!isFile(path)) return false;
    var zb: [sys.path_max:0]u8 = undefined;
    const z = sys.z(&zb, path) catch return false;
    return linux.errno(linux.faccessat(linux.AT.FDCWD, z.ptr, linux.X_OK, 0)) == .SUCCESS;
}

// ---- workspaces --------------------------------------------------------

/// _private_directory: an existing directory, not a symbolic link, owned by
/// this user with no group or other bits; its resolved path.
fn privateDirectory(c: *Ctx, path: []const u8) ?[]const u8 {
    if (!text.safeAbsolute(path)) return null;
    const fd = fsx.openDir(fsx.cwd, path, false) catch return null;
    defer sys.close(fd);
    const st = fsx.fstat(fd) catch return null;
    if (st.uid != sys.getuid() or st.mode & 0o077 != 0) return null;
    var rb: [sys.path_max]u8 = undefined;
    const real = fsx.realpathFd(fd, &rb) catch return null;
    return c.arena.dupe(u8, real) catch null;
}

/// No directory the restore may work in; the reason is in `why`.
pub const WorkError = error{Unavailable};

/// restore_work_base: EESSI_ARCH_GUARD_WORKDIR when set (must be private),
/// else a private TMPDIR, else in strict mode the private state directory,
/// else TMPDIR as it is, else the system temporary directory.
pub fn restoreWorkBase(c: *Ctx, env: Map, why: *[]const u8) WorkError![]const u8 {
    const explicit = env.get("EESSI_ARCH_GUARD_WORKDIR") orelse empty;
    if (explicit.len > 0) {
        if (privateDirectory(c, explicit)) |d| return d;
        why.* = "EESSI_ARCH_GUARD_WORKDIR is not an existing private owned directory";
        return error.Unavailable;
    }
    const temporary = env.get("TMPDIR") orelse empty;
    if (privateDirectory(c, temporary)) |d| return d;
    if (c.strict) {
        var st_dir = env.get("XDG_STATE_HOME") orelse empty;
        if (st_dir.len == 0) st_dir = std.fs.path.join(c.arena, &.{ env.get("HOME") orelse empty, ".local", "state" }) catch "";
        const p = std.fs.path.join(c.arena, &.{ st_dir, "eessi-arch-guard" }) catch "";
        if (privateDirectory(c, p)) |d| return d;
        why.* = "strict mode needs an existing private job or state workspace";
        return error.Unavailable;
    }
    if (stickyOrPrivateDir(temporary)) return temporary;
    const got = c.temp_dir.get(c.arena, env) catch |err| switch (err) {
        error.OutOfMemory => main_mod.oom(),
        error.NoTempDir => {
            why.* = c.temp_dir.message;
            return error.Unavailable;
        },
    };
    if (stickyOrPrivateDir(got)) return got;
    why.* = "no sticky or private temporary directory";
    return error.Unavailable;
}

/// tempfile.mkdtemp(prefix="eessi-arch-guard-", dir=base): a new 0700
/// directory with a random suffix. When it cannot be made, `why` is the
/// OSError text Python gives, with the path that was tried.
fn mkdtemp(c: *Ctx, base: []const u8, why: *[]const u8) ?[]const u8 {
    var report: common.atomic.Why = .{};
    return fsx.mkdtempReport(c.arena, base, "eessi-arch-guard-", &report) catch |err| {
        why.* = switch (err) {
            error.OutOfMemory => main_mod.oom(),
            else => |e| if (report.msg.len > 0) report.msg else sys.describe(e),
        };
        return null;
    };
}

fn rmtree(c: *Ctx, p: []const u8) void {
    fsx.deleteTree(c.arena, fsx.cwd, p) catch {};
}

// ---- the restore helper, caller side -------------------------------------

/// RestoreResult. `ran` is false when the restore stopped before Lmod could
/// answer: no workspace, no helper, or no usable reply from it.
pub const Restore = struct {
    /// The helper loaded every module.
    ok: bool,
    /// The environment after the loads, when `ok`.
    env: ?Map = null,
    /// The modules the helper names as not loading for this node.
    missing: []const []const u8 = &.{},
    /// The first line of the helper's error, or why the restore did not run.
    err: []const u8 = "",
    ran: bool = true,
};

fn notRun(err: []const u8) Restore {
    return .{ .ok = false, .err = err, .ran = false };
}

fn wireMap(c: *Ctx, out: *std.ArrayList(u8), m: Map) Allocator.Error!void {
    try out.append(c.arena, '{');
    var it = m.iterator();
    var first = true;
    while (it.next()) |kv| {
        if (!first) try out.appendSlice(c.arena, ", ");
        first = false;
        try json.writeWireString(out, c.arena, kv.key_ptr.*);
        try out.appendSlice(c.arena, ": ");
        try json.writeWireString(out, c.arena, kv.value_ptr.*);
    }
    try out.append(c.arena, '}');
}

fn callRestore(c: *Ctx, env: Map, eessi: []const u8, modules: []const []const u8, pin: []const u8) Stop!Restore {
    const a = c.arena;
    var req: std.ArrayList(u8) = .empty;
    buildRequest(c, &req, env, eessi, modules, pin) catch return notRun("out of memory");
    var why: []const u8 = "";
    const base = restoreWorkBase(c, env, &why) catch
        return notRun(a.print("restore workspace unavailable: {s}", .{why}) catch "restore workspace unavailable");
    const work = mkdtemp(c, base, &why) orelse
        return notRun(a.print("restore workspace unavailable: {s}", .{why}) catch "restore workspace unavailable");
    defer rmtree(c, work);
    var clean: Map = .empty;
    clean.put(a, "PATH", "/usr/bin:/bin") catch main_mod.oom();
    clean.put(a, "LC_ALL", "C") catch main_mod.oom();
    clean.put(a, "LANG", "C") catch main_mod.oom();
    clean.put(a, "HOME", work) catch main_mod.oom();
    clean.put(a, "TMPDIR", work) catch main_mod.oom();
    clean.put(a, "EESSI_ARCH_GUARD_WORKDIR", work) catch main_mod.oom();
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(a, &.{ c.self_exe, "--restore" }) catch main_mod.oom();
    if (c.strict) argv.append(a, "--strict") catch main_mod.oom();
    const r = runCaptured(c, argv.items, clean, req.items, c.limit != null, &why) catch |err| switch (err) {
        error.Deadline, error.Terminated => |e| return e,
        else => return notRun(a.print("could not start restore helper: {s}", .{why}) catch "could not start restore helper"),
    };
    if (r.code != 0 or r.stdout.len == 0) {
        const e = decodeReplace(c, r.stderr);
        return notRun(line1(c, if (e.len > 0) e else "restore helper failed", 300));
    }
    const data = json.parse(a, r.stdout) catch return notRun("restore helper returned invalid output");
    var missing: std.ArrayList([]const u8) = .empty;
    if (data.get("missing")) |m| if (m == .array) for (m.array) |item| {
        if (item != .string) continue;
        const name = json.decodeCache(a, item.string) catch continue;
        if (text.moduleName(name)) missing.append(a, name) catch main_mod.oom();
    };
    const ok = if (data.get("ok")) |v| v == .bool and v.bool else false;
    if (!ok) {
        const e: []const u8 = if (data.get("error")) |v| (if (v == .string) json.decodeCache(a, v.string) catch "" else "") else "";
        return .{ .ok = false, .missing = missing.items, .err = line1(c, e, 300) };
    }
    const no_env = "restore helper returned no environment";
    const restored = data.get("env") orelse return notRun(no_env);
    if (restored != .object) return notRun(no_env);
    var m: Map = .empty;
    for (restored.object) |mem| {
        const k = json.decodeWire(a, mem.key) catch return notRun(no_env);
        if (text.reloadDenied(k)) continue;
        if (mem.value != .string) return notRun(no_env);
        const v = json.decodeWire(a, mem.value.string) catch return notRun(no_env);
        m.put(a, k, v) catch main_mod.oom();
    }
    return .{ .ok = true, .env = m, .missing = missing.items };
}

fn buildRequest(c: *Ctx, out: *std.ArrayList(u8), env: Map, eessi: []const u8, modules: []const []const u8, pin: []const u8) Allocator.Error!void {
    const a = c.arena;
    try out.appendSlice(a, "{\"v\": 1, \"env\": ");
    try wireMap(c, out, env);
    try out.appendSlice(a, ", \"eessi\": ");
    try json.writeWireString(out, a, eessi);
    try out.appendSlice(a, ", \"modules\": [");
    for (modules, 0..) |m, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try json.writeWireString(out, a, m);
    }
    try out.appendSlice(a, "], \"lmod\": ");
    try json.writeWireString(out, a, env.get("LMOD_CMD") orelse empty);
    try out.appendSlice(a, ", \"pin\": ");
    try json.writeWireString(out, a, pin);
    try out.append(a, '}');
}

// ---- the restore helper, helper side -------------------------------------

const Applied = struct { env: ?Map, err: []const u8 };

/// Which call of `writePrivate` failed.
const PrivateStep = enum { open, write, close, chmod };

/// `_write_private` and the chmod after it: a new private file at `path`,
/// made with `mode`. On a failure `step` says which call it was. The data
/// goes out in one write(2), as Python's os.write does it: a short write is
/// not an error and leaves a short file. A failed close is an error, as
/// os.close raises it, and it replaces that of the write, as the `finally`
/// block does. Python chmods the file by name after the close, so a failed
/// close comes before a failed chmod too. A failed close, EINTR included,
/// leaves its errno in `sys.last_errno` for `privateFailure`.
fn writePrivate(path: []const u8, data: []const u8, mode: u32, step: *PrivateStep) sys.Error!void {
    step.* = .open;
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .NOFOLLOW = true }, 0o600);
    const wrote = sys.call(linux.write, .{ fd, data.ptr, data.len });
    const write_errno = sys.last_errno;
    var chmodded: sys.Error!void = {};
    if (wrote) |_| {
        if (mode != 0o600) chmodded = sys.fchmod(fd, mode);
    } else |_| {}
    const chmod_errno = sys.last_errno;
    if (closeFd(fd)) |e| {
        step.* = .close;
        sys.last_errno = e;
        return error.Unexpected;
    }
    step.* = .write;
    sys.last_errno = write_errno;
    _ = try wrote;
    step.* = .chmod;
    sys.last_errno = chmod_errno;
    try chmodded;
}

/// The OSError text Python gives for the failed `step` of a private write.
/// The open and the chmod name the file, and the write and the close do
/// not, because Python's os.write and os.close raise without one. Call it
/// straight after the failure, while `sys.last_errno` is still that of the
/// call. A failed close is described from that errno alone, because
/// `sys.describe` has no text for EINTR.
fn privateFailure(c: *Ctx, err: sys.Error, path: []const u8, step: PrivateStep) []const u8 {
    return switch (step) {
        .close => sys.describeErrno(sys.last_errno),
        .write => sys.describe(err),
        .open, .chmod => pytext.osError(c.arena, err, path) catch main_mod.oom(),
    };
}

fn writePrivateNew(path: []const u8, data: []const u8, mode: u32) bool {
    var step: PrivateStep = .open;
    writePrivate(path, data, mode, &step) catch return false;
    return true;
}

const HelperError = error{Raise};

/// apply_lmod: one Lmod operation through zig_common.lmod.
/// Lmod is asked for python output, and Zig applies the environment changes.
fn applyLmod(c: *Ctx, module_env: Map, lmod: []const u8, args: []const []const u8, raised: *[]const u8) HelperError!Applied {
    const a = c.arena;
    const stripped = envmap.stripStartup(a, module_env) catch return error.Raise;
    const envp = envmap.toEnvp(a, stripped) catch {
        raised.* = "embedded null byte";
        return error.Raise;
    };
    const exe = fsx.absPath(a, lmod) catch |err| switch (err) {
        error.OutOfMemory => main_mod.oom(),
        else => lmod,
    };
    if (!std.fs.path.isAbsolute(exe)) {
        raised.* = notFound(c, lmod);
        return error.Raise;
    }
    const res = common.lmod.runOp(a, exe, envp, args[0], args[1..], .{
        .stdout_limit = 64 << 20,
        .stderr_limit = 1 << 20,
        .timeout_ms = null,
    }) catch |err| {
        raised.* = pytext.osError(a, err, lmod) catch main_mod.oom();
        return error.Raise;
    };
    if (res.term.code() != 0) return .{ .env = null, .err = decodeReplace(c, res.stderr) };
    var next = envmap.clone(a, stripped) catch main_mod.oom();
    var touch: ShlvlTouch = .keep;
    var pwd_touched = false;
    for (res.changes) |change| {
        if (std.mem.eql(u8, change.name, "SHLVL")) {
            touch = if (change.value) |value| .{ .set = value } else .clear;
        } else if (std.mem.eql(u8, change.name, "PWD")) {
            pwd_touched = true;
        }
        if (change.value) |value| {
            next.put(a, change.name, value) catch main_mod.oom();
        } else {
            _ = next.orderedRemove(change.name);
        }
    }
    const level = hostShlvlAfter(a, stripped, stripped.get("SHLVL"), touch);
    next.put(a, "SHLVL", formatLevel(a, level)) catch main_mod.oom();
    // zig_common.lmod.parsePython skips os.chdir.
    // A PWD assignment in the fragment is the directory change this helper applies.
    // Bash 5.2 keeps an absolute PWD whose st_dev and st_ino match `.`.
    // A symlink path, a trailing slash, and `/./` stay.
    // Bash 5.2.21 enters POSIX mode and binds the canonical PWD when
    // POSIXLY_CORRECT or POSIX_PEDANTIC is set in the environment at
    // startup, so `/x/link/` and `/x/link/./` become `/x/link`.
    // The symlink component stays.
    // This helper keeps the trailing slash and `/./`.
    if (!pwd_touched and !namesWorkingDirectory(next.get("PWD"))) {
        var cwd_buf: [sys.path_max]u8 = undefined;
        const got = linux.getcwd(&cwd_buf, cwd_buf.len);
        if (linux.errno(got) == .SUCCESS) {
            const cwd = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&cwd_buf)), 0);
            next.put(a, "PWD", a.dupe(u8, cwd) catch main_mod.oom()) catch main_mod.oom();
        }
    }
    return .{ .env = next, .err = "" };
}

/// What the sourced fragment did to SHLVL. `keep` means the name was absent
/// from Lmod's python output.
const ShlvlTouch = union(enum) { keep, clear, set: []const u8 };

/// SHLVL after Bash 5.2 runs `bash --noprofile --norc -- apply.sh`.
/// Bash binds the level at startup, the sourced fragment may replace it, and
/// exec adjusts it. An unreadable level counts as 0.
fn shlvlAfter(incoming: ?[]const u8, touch: ShlvlTouch) i64 {
    return shlvlAfterFor(incoming, touch, .bash52);
}

/// SHLVL after `release` runs the same apply script.
fn shlvlAfterFor(incoming: ?[]const u8, touch: ShlvlTouch, release: BashRelease) i64 {
    var level: ?i64 = adjustLevel(if (incoming) |raw| bashNumber(raw, release) else null, 1);
    switch (touch) {
        .keep => {},
        .clear => level = null,
        .set => |raw| level = bashNumber(raw, release),
    }
    return adjustLevel(level, -1);
}

/// SHLVL after the Bash that `env`'s PATH names.
/// That Bash is read only when Bash 5.2 and Bash 5.3 leave different levels.
fn hostShlvlAfter(a: Allocator, env: Map, incoming: ?[]const u8, touch: ShlvlTouch) i64 {
    const old = shlvlAfterFor(incoming, touch, .bash52);
    const new = shlvlAfterFor(incoming, touch, .bash53);
    if (old == new) return old;
    return switch (hostBashRelease(a, env)) {
        .bash52 => old,
        .bash53 => new,
    };
}

/// The Bash release whose number parser reads SHLVL.
/// `bash52` stands for every release before 5.3.
/// `bash53` stands for 5.3 and later.
pub const BashRelease = enum { bash52, bash53 };

/// The release of the `bash` on `env`'s PATH.
/// A missing or unreadable `bash`, or one without a version string, is `bash52`.
fn hostBashRelease(a: Allocator, env: Map) BashRelease {
    const path = resolvePath(a, "bash", env) orelse return .bash52;
    const opened = fsx.openRegularNoAtime(fsx.cwd, path, true) catch return .bash52;
    defer sys.close(opened.fd);
    var buf: [64 * 1024]u8 = undefined;
    var held: usize = 0;
    var total: usize = 0;
    while (total < bash_read_max) {
        const n = sys.read(opened.fd, buf[held..]) catch return .bash52;
        if (n == 0) return bashReleaseIn(buf[0..held]) orelse .bash52;
        total += n;
        const filled = held + n;
        if (std.mem.indexOf(u8, buf[0..filled], bash_version_mark)) |at| {
            if (filled - at >= bash_version_span) return bashReleaseIn(buf[at..filled]) orelse .bash52;
            std.mem.copyForwards(u8, &buf, buf[at..filled]);
            held = filled - at;
            continue;
        }
        held = @min(filled, bash_version_mark.len - 1);
        std.mem.copyForwards(u8, &buf, buf[filled - held .. filled]);
    }
    return bashReleaseIn(buf[0..held]) orelse .bash52;
}

const bash_read_max = 64 << 20;
const bash_version_mark = "@(#)Bash version ";
const bash_version_span = bash_version_mark.len + 16;

/// The release named by the `@(#)Bash version MAJOR.MINOR.` string that
/// Bash's `support/mkversion.sh` writes into the binary.
/// Null when `bytes` holds no such string.
pub fn bashReleaseIn(bytes: []const u8) ?BashRelease {
    const at = std.mem.indexOf(u8, bytes, bash_version_mark) orelse return null;
    var i = at + bash_version_mark.len;
    const major = versionPart(bytes, &i) orelse return null;
    const minor = versionPart(bytes, &i) orelse return null;
    if (major > 5 or (major == 5 and minor >= 3)) return .bash53;
    return .bash52;
}

fn versionPart(bytes: []const u8, i: *usize) ?u32 {
    const start = i.*;
    var value: u32 = 0;
    while (i.* < bytes.len and std.ascii.isDigit(bytes[i.*])) : (i.* += 1) {
        if (i.* - start >= 4) return null;
        value = value * 10 + (bytes[i.*] - '0');
    }
    if (i.* == start or i.* >= bytes.len or bytes[i.*] != '.') return null;
    i.* += 1;
    return value;
}

/// Bash `adjust_shell_level`.
/// The level is the low 32 bits as a signed int.
/// `delta` is added with 32-bit wrap.
/// A negative sum becomes 0 and a sum of 1000 or more becomes 1.
fn adjustLevel(parsed: ?i64, delta: i32) i64 {
    const n = parsed orelse 0;
    const bits: i32 = @truncate(n);
    const sum: i32 = bits +% delta;
    if (sum < 0) return 0;
    if (sum >= 1000) return 1;
    return sum;
}

/// Bash keeps an absolute PWD whose stat matches stat of the working directory.
fn namesWorkingDirectory(pwd: ?[]const u8) bool {
    const path = pwd orelse return false;
    if (!std.fs.path.isAbsolute(path)) return false;
    const named = fsx.statAtCached(fsx.cwd, path, true) catch return false;
    const here = fsx.statAtCached(fsx.cwd, ".", true) catch return false;
    return named.dev == here.dev and named.ino == here.ino;
}

/// Bash 5.2 `legal_number` or Bash 5.3 `valid_number`.
/// Both skip C-locale space at the start and read an optional sign and base-10 digits.
/// `bash52` skips only trailing space and tab.
/// `bash53` skips any trailing C-locale space.
/// Overflow and a trailing word are unreadable.
pub fn bashNumber(raw: []const u8, release: BashRelease) ?i64 {
    var i: usize = 0;
    while (i < raw.len and bashSpace(raw[i])) i += 1;
    if (i >= raw.len) return null;
    var negative = false;
    if (raw[i] == '+' or raw[i] == '-') {
        negative = raw[i] == '-';
        i += 1;
    }
    if (i >= raw.len or !std.ascii.isDigit(raw[i])) return null;
    var value: i64 = 0;
    while (i < raw.len and std.ascii.isDigit(raw[i])) {
        const digit: i64 = raw[i] - '0';
        if (value > @divFloor(std.math.maxInt(i64) - digit, 10)) return null;
        value = value * 10 + digit;
        i += 1;
    }
    while (i < raw.len and trailingSpace(raw[i], release)) i += 1;
    if (i != raw.len) return null;
    if (negative and value != 0) return -value;
    return value;
}

fn trailingSpace(ch: u8, release: BashRelease) bool {
    return switch (release) {
        .bash52 => ch == ' ' or ch == '\t',
        .bash53 => bashSpace(ch),
    };
}

fn bashSpace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == 0x0b or ch == 0x0c;
}

fn formatLevel(a: Allocator, level: i64) []const u8 {
    return std.fmt.allocPrint(a, "{d}", .{level}) catch main_mod.oom();
}

test "apply script shell level matches bash exec" {
    const Row = struct { incoming: ?[]const u8, set: ?[]const u8, clear: bool, want: i64 };
    const rows = [_]Row{
        .{ .incoming = null, .set = null, .clear = false, .want = 0 },
        .{ .incoming = "5", .set = null, .clear = false, .want = 5 },
        .{ .incoming = "0", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "998", .set = null, .clear = false, .want = 998 },
        .{ .incoming = "999", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "1000", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "-3", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "abc", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "", .set = null, .clear = false, .want = 0 },
        .{ .incoming = " 5", .set = null, .clear = false, .want = 5 },
        .{ .incoming = "5 ", .set = null, .clear = false, .want = 5 },
        .{ .incoming = "+5", .set = null, .clear = false, .want = 5 },
        .{ .incoming = "08", .set = null, .clear = false, .want = 8 },
        .{ .incoming = "0005", .set = null, .clear = false, .want = 5 },
        .{ .incoming = "5abc", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "7", .clear = false, .want = 6 },
        .{ .incoming = null, .set = "7", .clear = false, .want = 6 },
        .{ .incoming = "5", .set = "0", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "1", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "999", .clear = false, .want = 998 },
        .{ .incoming = "5", .set = "998", .clear = false, .want = 997 },
        .{ .incoming = "5", .set = "1000", .clear = false, .want = 999 },
        .{ .incoming = "5", .set = "abc", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "-4", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "-0", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "+8", .clear = false, .want = 7 },
        .{ .incoming = "5", .set = "08", .clear = false, .want = 7 },
        .{ .incoming = "5", .set = " 5", .clear = false, .want = 4 },
        .{ .incoming = "5", .set = "5 ", .clear = false, .want = 4 },
        .{ .incoming = "5", .set = "0005", .clear = false, .want = 4 },
        .{ .incoming = "5", .set = " 08", .clear = false, .want = 7 },
        .{ .incoming = "5", .set = null, .clear = true, .want = 0 },
        .{ .incoming = "5", .set = "1001", .clear = false, .want = 1 },
        .{ .incoming = "5", .set = "2147483648", .clear = false, .want = 1 },
        .{ .incoming = "5", .set = "2147483649", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "5\n", .clear = false, .want = 0 },
        .{ .incoming = "5", .set = "9223372036854775807", .clear = false, .want = 0 },
        .{ .incoming = "9223372036854775807", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "5\n", .set = null, .clear = false, .want = 0 },
        .{ .incoming = "5\t", .set = null, .clear = false, .want = 5 },
        .{ .incoming = "\n5", .set = null, .clear = false, .want = 5 },
    };
    for (rows) |row| {
        const touch: ShlvlTouch = if (row.clear) .clear else if (row.set) |raw| .{ .set = raw } else .keep;
        try std.testing.expectEqual(row.want, shlvlAfter(row.incoming, touch));
    }
}

test "bash 5.3 reads a shell level with any trailing space" {
    const Row = struct { incoming: ?[]const u8, set: ?[]const u8, old: i64, new: i64 };
    const rows = [_]Row{
        .{ .incoming = "5", .set = "5\n", .old = 0, .new = 4 },
        .{ .incoming = "5", .set = "5\r", .old = 0, .new = 4 },
        .{ .incoming = "5", .set = "5\x0b", .old = 0, .new = 4 },
        .{ .incoming = "5", .set = "5\x0c", .old = 0, .new = 4 },
        .{ .incoming = "5", .set = "5 \n\t", .old = 0, .new = 4 },
        .{ .incoming = "5\n", .set = null, .old = 0, .new = 5 },
        .{ .incoming = "5", .set = "5 \t", .old = 4, .new = 4 },
        .{ .incoming = "5", .set = "5\nx", .old = 0, .new = 0 },
        .{ .incoming = "5", .set = "5\n6", .old = 0, .new = 0 },
        .{ .incoming = "5", .set = "9223372036854775808\n", .old = 0, .new = 0 },
    };
    for (rows) |row| {
        const touch: ShlvlTouch = if (row.set) |raw| .{ .set = raw } else .keep;
        try std.testing.expectEqual(row.old, shlvlAfterFor(row.incoming, touch, .bash52));
        try std.testing.expectEqual(row.new, shlvlAfterFor(row.incoming, touch, .bash53));
    }
}

test "the bash version string names the release" {
    try std.testing.expectEqual(@as(?BashRelease, .bash52), bashReleaseIn("\x00@(#)Bash version 5.2.37(1) release GNU\x00"));
    try std.testing.expectEqual(@as(?BashRelease, .bash53), bashReleaseIn("\x00@(#)Bash version 5.3.9(1) release GNU\x00"));
    try std.testing.expectEqual(@as(?BashRelease, .bash53), bashReleaseIn("@(#)Bash version 6.0.0(1) release GNU"));
    try std.testing.expectEqual(@as(?BashRelease, .bash52), bashReleaseIn("@(#)Bash version 4.4.20(1) release GNU"));
    try std.testing.expectEqual(@as(?BashRelease, null), bashReleaseIn("@(#)Bash version 5.x"));
    try std.testing.expectEqual(@as(?BashRelease, null), bashReleaseIn("@(#)Bash version 5.3"));
    try std.testing.expectEqual(@as(?BashRelease, null), bashReleaseIn("GNU bash, version 5.3.9"));
}

test "the bash on PATH decides a trailing newline in the shell level" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-bash");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    var env: Map = .empty;
    try env.put(a, "PATH", base);
    const touch: ShlvlTouch = .{ .set = "5\n" };
    try std.testing.expectEqual(@as(i64, 0), hostShlvlAfter(a, env, "5", touch));

    const path = try std.fmt.allocPrint(a, "{s}/bash", .{base});
    const Case = struct { pad: usize, version: []const u8, want: i64 };
    const cases = [_]Case{
        .{ .pad = 10, .version = "@(#)Bash version 5.2.21(1) release GNU", .want = 0 },
        .{ .pad = 10, .version = "@(#)Bash version 5.3.9(1) release GNU", .want = 4 },
        .{ .pad = 64 * 1024 - 5, .version = "@(#)Bash version 5.3.9(1) release GNU", .want = 4 },
        .{ .pad = 64 * 1024 - 20, .version = "@(#)Bash version 5.3.9(1) release GNU", .want = 4 },
        .{ .pad = 10, .version = "no version", .want = 0 },
    };
    for (cases) |case| {
        const body = try a.alloc(u8, case.pad + case.version.len);
        @memset(body[0..case.pad], 0);
        @memcpy(body[case.pad..], case.version);
        const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o700);
        try sys.writeAll(fd, body);
        try sys.fchmod(fd, 0o700);
        sys.close(fd);
        try std.testing.expectEqual(case.want, hostShlvlAfter(a, env, "5", touch));
        try std.testing.expectEqual(@as(i64, 6), hostShlvlAfter(a, env, "5", .{ .set = "7" }));
    }
}

/// pinned_env: the environment for loading EESSI pinned to one CPU
/// subdirectory. A login-node EESSI_ARCHDETECT_OPTIONS would outrank the pin
/// inside the EESSI module; the purge before this load still needs it, as
/// the module's unload computes the tree to remove from it.
fn pinnedEnv(c: *Ctx, env: Map, pin: []const u8) Map {
    if (pin.len == 0) return env;
    var m = env.clone(c.arena) catch main_mod.oom();
    _ = m.orderedRemove("EESSI_ARCHDETECT_OPTIONS");
    m.put(c.arena, "EESSI_SOFTWARE_SUBDIR_OVERRIDE", pin) catch main_mod.oom();
    return m;
}

const InOrder = struct {
    env: Map,
    missing: []const []const u8,
    err: []const u8,
};

/// load_in_order: one Lmod call per module, in order, past any that fail.
/// One call finds every name before it loads any, so a module from a tree an
/// earlier module adds loads only in a later call. Stops at diagnose_limit
/// failures; the error is the first failure's.
fn loadInOrder(c: *Ctx, start: Map, lmod: []const u8, modules: []const []const u8, raised: *[]const u8) HelperError!InOrder {
    var current = start;
    var missing: std.ArrayList([]const u8) = .empty;
    var first_err: []const u8 = "";
    for (modules) |name| {
        const l = try applyLmod(c, current, lmod, &.{ "load", name }, raised);
        if (l.env) |next| {
            current = next;
            continue;
        }
        missing.append(c.arena, name) catch main_mod.oom();
        if (first_err.len == 0) first_err = l.err;
        if (missing.items.len == diagnose_limit) break;
    }
    return .{ .env = current, .missing = missing.items, .err = first_err };
}

const Reply = struct {
    ok: bool,
    env: ?Map = null,
    missing: []const []const u8 = &.{},
    err: []const u8 = "",
};

fn malformed() Reply {
    return .{ .ok = false, .err = "restore request is malformed" };
}

fn doRestore(c: *Ctx, payload: json.Value, raised: *[]const u8) HelperError!Reply {
    const a = c.arena;
    const env_v = payload.get("env") orelse return malformed();
    const eessi_v = payload.get("eessi") orelse return malformed();
    const modules_v = payload.get("modules") orelse return malformed();
    const lmod_v = payload.get("lmod") orelse return malformed();
    if (env_v != .object or eessi_v != .string or modules_v != .array or lmod_v != .string) return malformed();
    const eessi = json.decodeWire(a, eessi_v.string) catch return malformed();
    const lmod = json.decodeWire(a, lmod_v.string) catch return malformed();
    var pin: []const u8 = "";
    if (payload.get("pin")) |pin_v| {
        if (pin_v != .string) return malformed();
        pin = json.decodeWire(a, pin_v.string) catch return malformed();
    }
    var modules: std.ArrayList([]const u8) = .empty;
    var module_bad = false;
    for (modules_v.array) |m| {
        if (m != .string) {
            module_bad = true;
            continue;
        }
        modules.append(a, json.decodeWire(a, m.string) catch return malformed()) catch main_mod.oom();
    }
    var module_env: Map = .empty;
    for (env_v.object) |mem| {
        if (mem.value != .string) return malformed();
        const k = json.decodeWire(a, mem.key) catch return malformed();
        const v = json.decodeWire(a, mem.value.string) catch return malformed();
        module_env.put(a, k, v) catch main_mod.oom();
    }
    if (pin.len > 0 and !text.safeRelSubdir(pin)) return malformed();
    if (!lmodInvocable(lmod)) return .{ .ok = false, .err = "LMOD_CMD is not executable" };
    if (!text.moduleName(eessi) or !text.eessiModule(eessi)) return .{ .ok = false, .err = "unsafe-module-name" };
    if (module_bad) return .{ .ok = false, .err = "unsafe-module-name" };
    for (modules.items) |m| if (!text.moduleName(m)) return .{ .ok = false, .err = "unsafe-module-name" };

    const p = try applyLmod(c, module_env, lmod, &.{ "--force", "purge" }, raised);
    var current = p.env orelse return .{ .ok = false, .err = line1(c, if (p.err.len > 0) p.err else "purge failed", 300) };
    const orig_cpuinfo = current.get("EESSI_PROC_CPUINFO");
    var temp_failure: TempFailure = .{};
    const prepared = prepareCpuinfoWithTemp(c, pinnedEnv(c, current, pin), c.env, &temp_failure) catch {
        raised.* = temp_failure.text;
        return error.Raise;
    };
    const e = applyLmod(c, prepared.child, lmod, &.{ "load", eessi }, raised) catch |err| {
        if (prepared.cleanup) |cp| unlinkPath(cp);
        return err;
    };
    if (prepared.cleanup) |cp| unlinkPath(cp);
    var next_env = e.env orelse {
        const miss = a.dupe([]const u8, &.{eessi}) catch &.{};
        return .{ .ok = false, .missing = miss, .err = line1(c, if (e.err.len > 0) e.err else "EESSI load failed", 300) };
    };
    if (orig_cpuinfo) |orig| {
        next_env.put(a, "EESSI_PROC_CPUINFO", orig) catch main_mod.oom();
    } else {
        _ = next_env.orderedRemove("EESSI_PROC_CPUINFO");
    }
    current = next_env;
    if (modules.items.len > 0) {
        var args: std.ArrayList([]const u8) = .empty;
        args.append(a, "load") catch main_mod.oom();
        args.appendSlice(a, modules.items) catch main_mod.oom();
        const n = try applyLmod(c, current, lmod, args.items, raised);
        current = n.env orelse blk: {
            const seq = try loadInOrder(c, current, lmod, modules.items, raised);
            if (seq.missing.len > 0)
                return .{ .ok = false, .missing = seq.missing, .err = line1(c, if (seq.err.len > 0) seq.err else "module load failed", 300) };
            break :blk seq.env;
        };
    }
    return .{ .ok = true, .env = current };
}

/// restore_main: one JSON request on stdin, one JSON reply on stdout; 1 with
/// a message on stderr when the request cannot be handled at all.
pub fn restoreMain(c: *Ctx) u8 {
    const a = c.arena;
    const input = fsx.readAll(a, 0, 256 << 20) catch {
        writeErr("eessi-arch-guard: restore failed: could not read the request\n");
        return 1;
    };
    const loaded = pydecode.load(a, input) catch main_mod.oom();
    const payload = switch (loaded) {
        .failure => |msg| {
            writeErr(msg);
            return 1;
        },
        .object => |value| value,
    };
    var raised: []const u8 = "";
    const reply = doRestore(c, payload, &raised) catch {
        const msg = a.print("eessi-arch-guard: restore failed: {s}\n", .{line1(c, raised, 300)}) catch "eessi-arch-guard: restore failed\n";
        writeErr(msg);
        return 1;
    };
    var out: std.ArrayList(u8) = .empty;
    writeReply(c, &out, reply) catch return 1;
    common.cli.put(1, out.items);
    return 0;
}

fn writeReply(c: *Ctx, out: *std.ArrayList(u8), r: Reply) Allocator.Error!void {
    const a = c.arena;
    try out.appendSlice(a, if (r.ok) "{\"ok\": true" else "{\"ok\": false");
    if (r.env) |e| {
        try out.appendSlice(a, ", \"env\": ");
        try wireMap(c, out, e);
    }
    try out.appendSlice(a, ", \"missing\": [");
    for (r.missing, 0..) |m, i| {
        if (i > 0) try out.appendSlice(a, ", ");
        try json.writeCacheString(out, a, m);
    }
    try out.appendSlice(a, "], \"error\": ");
    try json.writeCacheString(out, a, r.err);
    try out.append(a, '}');
}

fn writeErr(s: []const u8) void {
    common.cli.put(2, s);
}

// ---- the decision ------------------------------------------------------

fn side(s: []const u8) []const u8 {
    if (s.len == 0 or text.hasLineBreakOrNul(s)) return "unrecognized";
    return s;
}

/// A failed decision, as ``--json`` and syslog report it.
pub fn failureOutcome(a: Allocator, was: []const u8, now: []const u8, message: []const u8, detail: ?[]const u8) Outcome {
    var ch: Changes = .empty;
    const token = a.print("{s}->{s}", .{ side(was), side(now) }) catch "unrecognized->unrecognized";
    ch.put(a, "EESSI_ARCH_GUARD_FAILED", token) catch main_mod.oom();
    const msg = text.oneLine(a, message, 500) catch message;
    const det = if (detail) |d| (if (d.len > 0) (text.oneLine(a, d, 500) catch d) else null) else null;
    return .{ .changes = ch, .message = msg, .kind = .failed, .detail = det };
}

fn failed(c: *Ctx, was: []const u8, now: []const u8, message: []const u8, detail: ?[]const u8) Outcome {
    return failureOutcome(c.arena, was, now, message, detail);
}

fn fmt(c: *Ctx, comptime f: []const u8, args: anytype) []const u8 {
    return c.arena.print(f, args) catch "eessi-arch-guard: out of memory";
}

const Loaded = struct { eessi: []const u8 = "", others: []const []const u8 = &.{}, err: []const u8 = "" };

fn parseLoaded(c: *Ctx, env: Map) Loaded {
    const raw = env.get("LOADEDMODULES") orelse empty;
    var names: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, raw, ':');
    while (it.next()) |p| if (p.len > 0) names.append(c.arena, p) catch main_mod.oom();
    if (names.items.len == 0) return .{ .err = "LOADEDMODULES is empty" };
    for (names.items) |n| if (!text.moduleName(n)) return .{ .err = "unsafe-module-name" };
    var eessi: ?[]const u8 = null;
    var count: usize = 0;
    for (names.items) |n| if (std.mem.startsWith(u8, n, "EESSI/")) {
        eessi = n;
        count += 1;
    };
    if (count != 1 or !text.eessiModule(eessi.?)) return .{ .err = "eessi-module-name" };
    var others: std.ArrayList([]const u8) = .empty;
    for (names.items) |n| if (!std.mem.eql(u8, n, eessi.?)) others.append(c.arena, n) catch main_mod.oom();
    return .{ .eessi = eessi.?, .others = others.items };
}

fn restoreMismatch(new: Map, now: []const u8, now_accel: []const u8, compare_accel: bool, eessi: []const u8, others: []const []const u8, c: *Ctx) []const u8 {
    if (!std.mem.eql(u8, new.get("EESSI_SOFTWARE_SUBDIR") orelse empty, now)) return "reload did not select this node's CPU target";
    if (compare_accel and !std.mem.eql(u8, new.get("EESSI_ACCEL_SUBDIR") orelse empty, now_accel)) return "reload did not select this node's accelerator target";
    var loaded: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, new.get("LOADEDMODULES") orelse empty, ':');
    while (it.next()) |p| if (p.len > 0) loaded.append(c.arena, p) catch main_mod.oom();
    if (!text.inList(loaded.items, eessi)) return "reload did not load the EESSI module";
    for (others) |n| if (!text.inList(loaded.items, n)) return fmt(c, "reload did not load {s}", .{n});
    return "";
}

fn nonEmpty(env: Map, k: []const u8) bool {
    return (env.get(k) orelse empty).len > 0;
}

fn softwareRoot(c: *Ctx, env: Map) ?[]const u8 {
    const prefix = env.get("EESSI_PREFIX") orelse empty;
    const os_type = env.get("EESSI_OS_TYPE") orelse empty;
    if (!text.safeAbsolute(prefix) or !text.safeRelSubdir(os_type)) return null;
    const root = std.fs.path.join(c.arena, &.{ prefix, "software", os_type }) catch return null;
    if (!isDir(root)) return null;
    return root;
}

fn invalidGuardEnvironment(c: *Ctx, env: Map) ?[]const u8 {
    const override = env.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE") orelse empty;
    if (override.len > 0) {
        if (!std.mem.eql(u8, text.pyStrip(override), override) or std.mem.endsWith(u8, override, "/"))
            return fmt(c, "EESSI_SOFTWARE_SUBDIR_OVERRIDE is not a safe subdirectory: {s}", .{override});
        if (text.safeRelSubdir(override)) {
            if (softwareRoot(c, env)) |root| {
                const target = std.fs.path.join(c.arena, &.{ root, override, "software" }) catch return "out of memory";
                if (!isDir(target))
                    return fmt(c, "EESSI_SOFTWARE_SUBDIR_OVERRIDE is not an installed target: {s}", .{override});
            }
        }
    }
    const accel = env.get("EESSI_ACCEL_SUBDIR") orelse empty;
    if (accel.len > 0) {
        if (!std.mem.eql(u8, text.pyStrip(accel), accel) or !text.accelSubdir(accel))
            return fmt(c, "EESSI_ACCEL_SUBDIR is not a valid accelerator subdirectory: {s}", .{accel});
    }
    return null;
}

fn dropReloadDenied(arena: Allocator, changes: *Changes) void {
    var drop: std.ArrayList([]const u8) = .empty;
    var it = changes.iterator();
    while (it.next()) |kv| if (text.reloadDenied(kv.key_ptr.*)) drop.append(arena, kv.key_ptr.*) catch main_mod.oom();
    for (drop.items) |key| _ = changes.orderedRemove(key);
}

/// decide: compare the loaded targets with this node's and, when they
/// differ, reload the modules through the restore helper and return the
/// delta. `shell` selects the --shell output, whose values may span lines.
/// Returns error.Deadline or error.Terminated when the limit stops it.
pub fn decide(c: *Ctx, env: Map, shell: bool) Stop!Outcome {
    if (c.limit) |l| try l.check();
    if (std.mem.eql(u8, env.get("EESSI_ARCH_GUARD") orelse empty, "0"))
        return .{ .kind = .skip, .detail = "EESSI_ARCH_GUARD=0" };
    const was = env.get("EESSI_SOFTWARE_SUBDIR") orelse empty;
    if (was.len == 0) return .{ .kind = .skip, .detail = "EESSI is not loaded" };
    const software_override = env.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE") orelse empty;
    if (invalidGuardEnvironment(c, env)) |invalid|
        return failed(c, was, "invalid-environment", fmt(c, "eessi-arch-guard: {s}; environment left as it was", .{invalid}), null);
    if (software_override.len > 0 and text.safeRelSubdir(software_override))
        return .{ .kind = .skip, .detail = "EESSI_SOFTWARE_SUBDIR_OVERRIDE is set" };
    if (nonEmpty(env, "EESSI_ARCHDETECT_OPTIONS_OVERRIDE")) return .{ .kind = .skip, .detail = "EESSI_ARCHDETECT_OPTIONS_OVERRIDE is set" };

    const cpu = try probeCpu(c, env);
    if (cpu.status == .@"error")
        return failed(c, was, "archdetect-failed", fmt(c, "eessi-arch-guard: archdetect failed ({s}); environment left as it was", .{cpu.err}), null);
    if (cpu.status == .none) {
        if (std.mem.eql(u8, env.get("EESSI_ARCH_GUARD_MISSING") orelse empty, "ignore"))
            return .{ .kind = .skip, .detail = "no EESSI software directory (ignored)" };
        const shown = if (cpu.candidates.len > 0) std.mem.join(c.arena, " ", cpu.candidates) catch "(none)" else "(none)";
        return failed(c, was, "no-software-dir", fmt(c, "eessi-arch-guard: no EESSI software directory for this node under {s} (candidates {s}); modules were loaded for {s}; environment left as it was", .{ env.get("EESSI_PREFIX") orelse empty, shown, was }), null);
    }

    const compare_accel = !nonEmpty(env, "EESSI_ACCELERATOR_TARGET_OVERRIDE");
    const was_accel = env.get("EESSI_ACCEL_SUBDIR") orelse empty;
    var now_accel = was_accel;
    if (compare_accel) {
        const accel = try probeAccel(c, env);
        if (accel.status == .@"error")
            return failed(c, was, "archdetect-failed", fmt(c, "eessi-arch-guard: archdetect failed ({s}); environment left as it was", .{accel.err}), null);
        now_accel = accel.subdir;
    }
    const now = cpu.target;
    if (std.mem.eql(u8, now, was) and std.mem.eql(u8, now_accel, was_accel))
        return .{ .kind = .noop, .detail = "target already matches this node" };

    var was_label = was;
    var now_label = now;
    if (compare_accel and !std.mem.eql(u8, was_accel, now_accel)) {
        was_label = fmt(c, "{s} {s}", .{ was, if (was_accel.len > 0) was_accel else "no accel" });
        now_label = fmt(c, "{s} {s}", .{ now, if (now_accel.len > 0) now_accel else "no accel" });
    }

    const loaded = parseLoaded(c, env);
    if (loaded.err.len > 0) {
        const unsafe_name = std.mem.eql(u8, loaded.err, "unsafe-module-name");
        const why = if (unsafe_name) "a loaded module name is not safe to pass to Lmod" else "the loaded module list has no single EESSI/<version> entry";
        return failed(c, was_label, if (unsafe_name) "unsafe-module-name" else "restore-failed", fmt(c, "eessi-arch-guard: {s}; environment left as it was", .{why}), null);
    }
    if (!lmodInvocable(env.get("LMOD_CMD") orelse empty))
        return failed(c, was_label, "lmod-unavailable", fmt(c, "eessi-arch-guard: LMOD_CMD is missing or not executable; this node is {s}, the modules were loaded for {s}; environment left as it was", .{ now_label, was_label }), null);

    var restore_env = env;
    if (software_override.len > 0 and !text.safeRelSubdir(software_override)) {
        restore_env = envmap.clone(c.arena, env) catch main_mod.oom();
        _ = restore_env.orderedRemove("EESSI_SOFTWARE_SUBDIR_OVERRIDE");
    }
    const result = try callRestore(c, restore_env, loaded.eessi, loaded.others, cpu.override);
    if (!result.ran)
        return failed(c, was_label, "restore-failed", fmt(c, "eessi-arch-guard: restore failed ({s}); environment left as it was", .{line1(c, result.err, 200)}), null);
    if (!result.ok or result.env == null) {
        var why: []const u8 = "module load failed";
        if (result.missing.len > 0) {
            var names = std.mem.join(c.arena, " ", result.missing) catch "";
            if (result.missing.len >= diagnose_limit and loaded.others.len > result.missing.len) names = fmt(c, "{s} (stopped after {d})", .{ names, diagnose_limit });
            why = fmt(c, "not available for this target: {s}", .{names});
        }
        return failed(c, was_label, now_label, fmt(c, "eessi-arch-guard: this node is {s}, the modules were loaded for {s}; {s}; environment left as it was", .{ now_label, was_label, why }), result.err);
    }
    const mismatch = restoreMismatch(result.env.?, now, now_accel, compare_accel, loaded.eessi, loaded.others, c);
    if (mismatch.len > 0)
        return failed(c, was_label, "restore-failed", fmt(c, "eessi-arch-guard: {s}; environment left as it was", .{mismatch}), null);

    var d = (envmap.delta(c.arena, env, result.env.?, shell) catch null) orelse
        return failed(c, was_label, "unsafe-environment", "eessi-arch-guard: reload produced a value this output mode cannot carry; environment left as it was", null);
    dropReloadDenied(c.arena, &d);
    d.put(c.arena, "EESSI_ARCH_GUARD_RELOADED", fmt(c, "{s}->{s}", .{ side(was_label), side(now_label) })) catch main_mod.oom();
    if (env.get("EESSI_ARCH_GUARD_FAILED") != null and !d.contains("EESSI_ARCH_GUARD_FAILED"))
        d.put(c.arena, "EESSI_ARCH_GUARD_FAILED", null) catch main_mod.oom();
    const message = fmt(c, "eessi-arch-guard: reloaded modules for {s} (loaded for {s})", .{ now_label, was_label });
    if (!shell) {
        _ = envmap.render(c.arena, d, message, false, true) catch
            return failed(c, was_label, "unsafe-environment", "eessi-arch-guard: reload produced a prolog line past the Slurm 17.11 read; environment left as it was", null);
    }
    return .{ .changes = d, .message = message, .kind = .reloaded };
}

// ---- the cache ---------------------------------------------------------

const gpu_scope_keys = [_][]const u8{
    "CUDA_VISIBLE_DEVICES", "ROCR_VISIBLE_DEVICES", "GPU_DEVICE_ORDINAL",
    "SLURM_STEP_GPUS",      "SLURM_GPUS_ON_NODE",
};

fn taskScopeKey(arena: Allocator, env: Map) []const u8 {
    const allowed = taskCpuIds(arena, env) orelse return "";
    var any = false;
    var cpu: usize = 0;
    while (cpu < cpu_id_max) : (cpu += 1) if (allowed.has(cpu)) {
        any = true;
        break;
    };
    if (!any) return "-";
    var out: std.ArrayList(u8) = .empty;
    var first = true;
    cpu = 0;
    while (cpu < cpu_id_max) : (cpu += 1) {
        if (!allowed.has(cpu)) continue;
        if (!first) out.append(arena, ',') catch return "";
        first = false;
        out.print(arena, "{d}", .{cpu}) catch return "";
    }
    return out.toOwnedSlice(arena) catch "";
}

fn gpuScopeKey(arena: Allocator, env: Map) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var first = true;
    for (gpu_scope_keys) |k| {
        const v = env.get(k) orelse continue;
        if (!first) out.append(arena, 0) catch return "";
        first = false;
        out.appendSlice(arena, k) catch return "";
        out.append(arena, '=') catch return "";
        out.appendSlice(arena, v) catch return "";
    }
    return out.toOwnedSlice(arena) catch "";
}

pub fn cacheDigest(c: *Ctx, env: Map) []const u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    for (key_fields, 0..) |k, i| {
        if (i > 0) h.update("\x00");
        h.update(env.get(k) orelse empty);
    }
    h.update("\x00");
    h.update(taskScopeKey(c.arena, env));
    h.update("\x00");
    h.update(gpuScopeKey(c.arena, env));
    var out: [32]u8 = undefined;
    h.final(&out);
    const hex = std.fmt.bytesToHex(out, .lower);
    return c.arena.dupe(u8, hex[0..16]) catch "0000000000000000";
}

fn safeComponent(c: *Ctx, s: []const u8) []const u8 {
    if (text.safeComponent(s)) return s;
    var out: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(s, &out, .{});
    const hex = std.fmt.bytesToHex(out, .lower);
    return c.arena.dupe(u8, hex[0..16]) catch "0000000000000000";
}

/// True for an existing directory of this user's with no permission bit for
/// group or others, when the path is absolute and not a symbolic link.
fn ownedPrivateDir(path: []const u8) bool {
    if (!text.safeAbsolute(path)) return false;
    const fd = fsx.openDir(fsx.cwd, path, false) catch return false;
    defer sys.close(fd);
    const st = fsx.fstat(fd) catch return false;
    return st.uid == sys.getuid() and st.mode & 0o077 == 0;
}

/// Where the decision of a job step is kept. The guard never removes the
/// file or its lock, so a directory that goes away with the job or the
/// user's session comes first: a private TMPDIR, then a private
/// XDG_RUNTIME_DIR, then TMPDIR as it is, then /tmp. With --strict it is
/// the private restore workspace or none.
pub fn cacheDirectory(c: *Ctx, env: Map) ?[]const u8 {
    if (c.strict) {
        var why: []const u8 = "";
        return restoreWorkBase(c, env, &why) catch null;
    }
    const tmp = env.get("TMPDIR") orelse empty;
    if (ownedPrivateDir(tmp)) return tmp;
    const runtime = env.get("XDG_RUNTIME_DIR") orelse empty;
    if (ownedPrivateDir(runtime)) return runtime;
    if (stickyOrPrivateDir(tmp)) return tmp;
    if (stickyOrPrivateDir("/tmp")) return "/tmp";
    return null;
}

const CachePath = struct { dir: []const u8, name: []const u8 };

/// cache_file_path: .eessi-arch-guard.<uid>.<node>.<job>.<step>.<mode>.<digest>
fn cachePath(c: *Ctx, env: Map, shell: bool) ?CachePath {
    const job = env.get("SLURM_JOB_ID") orelse empty;
    if (job.len == 0) return null;
    const dir = cacheDirectory(c, env) orelse return null;
    const step = env.get("SLURM_STEP_ID") orelse "batch";
    var uts: linux.utsname = undefined;
    _ = linux.uname(&uts);
    const node = std.mem.sliceTo(&uts.nodename, 0);
    const name = c.arena.print(".eessi-arch-guard.{d}.{s}.{s}.{s}.{s}.{s}", .{
        sys.getuid(),
        safeComponent(c, node),
        safeComponent(c, job),
        safeComponent(c, step),
        if (shell) "shell" else "prolog",
        cacheDigest(c, env),
    }) catch return null;
    return .{ .dir = dir, .name = name };
}

fn kindName(k: Kind) []const u8 {
    return @tagName(k);
}

fn readCache(c: *Ctx, dirfd: sys.fd_t, name: []const u8, shell: bool) ?Outcome {
    const a = c.arena;
    const blob = (state.readPrivate(a, dirfd, name, cache_read_max) catch return null) orelse return null;
    if (!std.unicode.utf8ValidateSlice(blob)) return null;
    const data = json.parse(a, blob) catch return null;
    if (data != .object) return null;
    // data.get("v") != 1 in Python: 1, 1.0 and true all equal 1.
    const v = data.get("v") orelse return null;
    switch (v) {
        .number => |n| if ((std.fmt.parseFloat(f64, n) catch return null) != 1.0) return null,
        .bool => |b| if (!b) return null,
        else => return null,
    }
    var message: ?[]const u8 = null;
    if (data.get("message")) |m| switch (m) {
        .null => {},
        .string => |s| {
            const t = json.decodeCache(a, s) catch return null;
            if (std.mem.findAny(u8, t, "\n\r\x00") != null) return null;
            message = t;
        },
        else => return null,
    };
    var detail: ?[]const u8 = null;
    if (data.get("detail")) |d| switch (d) {
        .null => {},
        .string => |s| detail = json.decodeCache(a, s) catch return null,
        else => return null,
    };
    const ch = data.get("changes") orelse return null;
    if (ch != .object) return null;
    // json.loads keeps the last value of a repeated key.
    var last: std.StringArrayHashMapUnmanaged(json.Value) = .empty;
    for (ch.object) |mem| {
        const key = json.decodeCache(a, mem.key) catch return null;
        last.put(a, key, mem.value) catch return null;
    }
    var changes: Changes = .empty;
    var lit = last.iterator();
    while (lit.next()) |mem_kv| {
        const mem = .{ .key = mem_kv.key_ptr.*, .value = mem_kv.value_ptr.* };
        const key = mem.key;
        if (!text.envName(key) or text.neverCache(key)) return null;
        switch (mem.value) {
            .null => changes.put(a, key, null) catch return null,
            .string => |s| {
                const val = json.decodeCache(a, s) catch return null;
                if (!text.valueEmitOk(val, shell)) return null;
                changes.put(a, key, val) catch return null;
            },
            else => return null,
        }
    }
    const k = data.get("kind") orelse return null;
    if (k != .string) return null;
    const kind = std.meta.stringToEnum(Kind, json.decodeCache(a, k.string) catch return null) orelse return null;
    return .{ .changes = changes, .message = message, .kind = kind, .detail = detail };
}

fn writeCache(c: *Ctx, dirfd: sys.fd_t, name: []const u8, o: Outcome) void {
    const a = c.arena;
    var out: std.ArrayList(u8) = .empty;
    (struct {
        fn w(arena: Allocator, buf: *std.ArrayList(u8), oc: Outcome) Allocator.Error!void {
            try buf.appendSlice(arena, "{\"v\": 1, \"kind\": ");
            try json.writeCacheString(buf, arena, kindName(oc.kind));
            try buf.appendSlice(arena, ", \"message\": ");
            if (oc.message) |m| try json.writeCacheString(buf, arena, m) else try buf.appendSlice(arena, "null");
            try buf.appendSlice(arena, ", \"detail\": ");
            if (oc.detail) |d| try json.writeCacheString(buf, arena, d) else try buf.appendSlice(arena, "null");
            try buf.appendSlice(arena, ", \"changes\": {");
            var it = oc.changes.iterator();
            var first = true;
            while (it.next()) |kv| {
                if (text.reloadDenied(kv.key_ptr.*)) continue;
                if (!first) try buf.appendSlice(arena, ", ");
                first = false;
                try json.writeCacheString(buf, arena, kv.key_ptr.*);
                try buf.appendSlice(arena, ": ");
                if (kv.value_ptr.*) |v| try json.writeCacheString(buf, arena, v) else try buf.appendSlice(arena, "null");
            }
            try buf.appendSlice(arena, "}}\n");
        }
    }).w(a, &out, o) catch return;
    state.writePrivate(a, dirfd, name, out.items) catch {};
}

/// _lock_exclusive: wait for the cache lock. Under a deadline the wait
/// polls and only "would block" waits again, as Python retries only
/// BlockingIOError; any other flock error is an OSError (error.Os).
fn lockExclusive(c: *Ctx, fd: sys.fd_t) Stop!void {
    const l = c.limit orelse {
        state.lockExclusive(fd, null) catch |err| {
            os_failure = .{ .text = if (common.sys.asError(err)) |e| common.sys.describe(e) else @errorName(err) };
            return error.Os;
        };
        return;
    };
    while (true) {
        try l.check();
        const committing = l.committing.load(.seq_cst);
        const timeout_ms: ?u64 = if (committing) null else blk: {
            const rem = l.remainingMs();
            if (rem <= 0) return error.Deadline;
            break :blk @intCast(rem);
        };
        const cancel: ?*const std.atomic.Value(bool) = if (committing) null else &l.terminated;
        state.lockExclusiveCancel(fd, if (timeout_ms) |ms| ms else null, cancel) catch |err| switch (err) {
            error.Canceled => return error.Terminated,
            error.TimedOut => {
                try l.check();
                continue;
            },
            else => {
                const e = common.sys.last_errno;
                os_failure = .{ .class = osErrorClass(e), .text = common.sys.describeErrno(e) };
                return error.Os;
            },
        };
        return;
    }
}

var lock_test_usr1_hits: std.atomic.Value(usize) = .init(0);

fn onLockTestUsr1(_: linux.SIG) callconv(.c) void {
    _ = lock_test_usr1_hits.fetchAdd(1, .seq_cst);
}

test "a flock error other than would-block is an OSError, not a wait" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var limit: Limit = .{ .deadline_ms = nowMs() + 60_000 };
    var c: Ctx = .{ .arena = arena_state.allocator(), .env = .empty, .strict = false, .self_exe = "" };
    c.limit = &limit;
    // flock refuses a descriptor opened O_PATH with EBADF.
    const fd = try sys.openat(fsx.cwd, "/", .{ .PATH = true }, 0);
    defer sys.close(fd);
    const start = nowMs();
    try std.testing.expectError(error.Os, lockExclusive(&c, fd));
    try std.testing.expect(nowMs() - start < 1000);
    try std.testing.expectEqualStrings("OSError", os_failure.class);
    try std.testing.expectEqualStrings("[Errno 9] Bad file descriptor", os_failure.text);
}

test "lockExclusive honors deadline, cancel, EINTR and committing" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const gpa = std.testing.allocator;
    const base = try @import("scratch_test.zig").alloc(gpa, "eag-lock-test");
    defer gpa.free(base);
    makeDirs(base);
    defer fsx.deleteTree(gpa, fsx.cwd, base) catch {};

    const dir = try fsx.openDir(fsx.cwd, base, false);
    defer sys.close(dir);
    const held = try sys.openat(dir, "L", .{ .ACCMODE = .RDWR, .CREAT = true }, 0o600);
    defer sys.close(held);
    const waiter = try sys.openat(dir, "L", .{ .ACCMODE = .RDWR }, 0);
    defer sys.close(waiter);

    var c: Ctx = .{ .arena = arena_state.allocator(), .env = .empty, .strict = false, .self_exe = "" };

    // An already-expired deadline or pre-set termination stops before taking an unlocked lock.
    var expired: Limit = .{ .deadline_ms = nowMs() - 1 };
    c.limit = &expired;
    try std.testing.expectError(error.Deadline, lockExclusive(&c, waiter));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.flock(held, std.posix.LOCK.EX | std.posix.LOCK.NB)));
    _ = linux.flock(held, std.posix.LOCK.UN);

    var pre_term: Limit = .{ .deadline_ms = nowMs() + 60_000, .terminated = .init(true) };
    c.limit = &pre_term;
    try std.testing.expectError(error.Terminated, lockExclusive(&c, waiter));
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.flock(held, std.posix.LOCK.EX | std.posix.LOCK.NB)));

    // SIGUSR1 while the deadline is still long must not finish the wait.
    // The waiter publishes its tid. After one delivered signal the result
    // pipe is still empty. `terminated` then ends that same wait.
    lock_test_usr1_hits.store(0, .seq_cst);
    const handler: linux.Sigaction = .{ .handler = .{ .handler = &onLockTestUsr1 }, .mask = linux.sigemptyset(), .flags = 0 };
    var prev: linux.Sigaction = undefined;
    _ = linux.sigaction(.USR1, &handler, &prev);
    defer _ = linux.sigaction(.USR1, &prev, null);

    var ready_pipe: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&ready_pipe, .{ .CLOEXEC = true })));
    var done_pipe: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&done_pipe, .{ .CLOEXEC = true, .NONBLOCK = true })));

    const Wait = struct {
        ok: bool = false,
        tid: i32 = 0,
        err: ?anyerror = null,

        fn go(self: *@This(), ctx: *Ctx, fd: sys.fd_t, ready_w: linux.fd_t, done_w: linux.fd_t) void {
            self.tid = linux.gettid();
            var one = [_]u8{1};
            _ = linux.write(ready_w, &one, 1);
            _ = linux.close(ready_w);
            if (lockExclusive(ctx, fd)) |_| {
                self.ok = true;
            } else |err| {
                self.err = err;
            }
            _ = linux.write(done_w, &one, 1);
            _ = linux.close(done_w);
        }
    };

    var job: Wait = .{};
    var eintr_lim: Limit = .{ .deadline_ms = nowMs() + 60_000 };
    c.limit = &eintr_lim;
    const wait_thread = try std.Thread.spawn(.{}, Wait.go, .{ &job, &c, waiter, ready_pipe[1], done_pipe[1] });
    var got: [1]u8 = undefined;
    _ = linux.read(ready_pipe[0], &got, 1);
    const pid = linux.getpid();
    var spins: u32 = 0;
    var signaled = false;
    while (lock_test_usr1_hits.load(.seq_cst) < 1) {
        if (spins == 1_000_000) break;
        _ = linux.tgkill(pid, job.tid, .USR1);
        spins += 1;
    } else signaled = true;
    const early = linux.read(done_pipe[0], &got, 1);
    const still_waiting = linux.errno(early) == .AGAIN;
    eintr_lim.terminated.store(true, .seq_cst);
    _ = linux.tgkill(pid, job.tid, .USR1);
    wait_thread.join();
    _ = linux.close(ready_pipe[0]);
    _ = linux.close(done_pipe[0]);
    try std.testing.expect(signaled);
    try std.testing.expect(still_waiting);
    try std.testing.expect(!job.ok);
    try std.testing.expect(job.err.? == error.Terminated);
    try std.testing.expect(lock_test_usr1_hits.load(.seq_cst) >= 1);

    // Committing ignores an expired deadline and a set `terminated` flag.
    // The unlocker blocks until this test closes the release pipe.
    var release_pipe: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&release_pipe, .{ .CLOEXEC = true })));
    const Unlocker = struct {
        fn run(h: sys.fd_t, read_fd: linux.fd_t) void {
            var buf: [1]u8 = undefined;
            _ = linux.read(read_fd, &buf, 1);
            _ = linux.close(read_fd);
            _ = linux.flock(h, std.posix.LOCK.UN);
        }
    };
    const unlock_thread = try std.Thread.spawn(.{}, Unlocker.run, .{ held, release_pipe[0] });
    var commit_ready: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&commit_ready, .{ .CLOEXEC = true })));
    var commit_done: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&commit_done, .{ .CLOEXEC = true })));
    var commit_lim: Limit = .{
        .deadline_ms = nowMs() - 1,
        .terminated = .init(true),
        .committing = .init(true),
    };
    c.limit = &commit_lim;
    var commit_job: Wait = .{};
    const commit_thread = try std.Thread.spawn(.{}, Wait.go, .{
        &commit_job, &c, waiter, commit_ready[1], commit_done[1],
    });
    _ = linux.read(commit_ready[0], &got, 1);
    _ = linux.close(release_pipe[1]);
    commit_thread.join();
    unlock_thread.join();
    _ = linux.close(commit_ready[0]);
    _ = linux.close(commit_done[0]);
    try std.testing.expect(commit_job.ok);
    _ = linux.flock(waiter, std.posix.LOCK.UN);
}

/// _read_cache's open of the cache directory, which no handler around it
/// catches: an OSError goes up to main, as error.Os.
fn openCacheDir(c: *Ctx, dir: []const u8) error{Os}!sys.fd_t {
    return fsx.openDir(fsx.cwd, dir, true) catch |err| {
        // sys.z refuses a path too long for the kernel before any call.
        const e: linux.E = if (err == error.NameTooLong) .NAMETOOLONG else common.sys.last_errno;
        os_failure = .{
            .class = osErrorClass(e),
            .text = common.pytext.osErrorErrno(c.arena, e, dir) catch main_mod.oom(),
        };
        return error.Os;
    };
}

test "an unopenable cache directory is the OSError Python raises" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var c: Ctx = .{ .arena = arena_state.allocator(), .env = .empty, .strict = false, .self_exe = "" };
    try std.testing.expectError(error.Os, openCacheDir(&c, "/nonexistent/it's"));
    try std.testing.expectEqualStrings("FileNotFoundError", os_failure.class);
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory: \"/nonexistent/it's\"", os_failure.text);
    try std.testing.expectError(error.Os, openCacheDir(&c, "/proc/self/exe/x"));
    try std.testing.expectEqualStrings("NotADirectoryError", os_failure.class);
    try std.testing.expectEqualStrings("[Errno 20] Not a directory: '/proc/self/exe/x'", os_failure.text);
    try std.testing.expectError(error.Os, openCacheDir(&c, "/nonexistent/a'b\"c"));
    try std.testing.expectEqualStrings("FileNotFoundError", os_failure.class);
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory: '/nonexistent/a\\'b\"c'", os_failure.text);
    try std.testing.expectError(error.Os, openCacheDir(&c, "/nonexistent/a\\b\n\xff"));
    try std.testing.expectEqualStrings("FileNotFoundError", os_failure.class);
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory: '/nonexistent/a\\\\b\\n\\udcff'", os_failure.text);
    var long: [sys.path_max + 8]u8 = @splat('a');
    long[0] = '/';
    try std.testing.expectError(error.Os, openCacheDir(&c, &long));
    try std.testing.expectEqualStrings("OSError", os_failure.class);
    try std.testing.expect(std.mem.startsWith(u8, os_failure.text, "[Errno 36] File name too long: '/aaaa"));
}

/// cached_decide: `decide`, once per job step, node, user, output mode and
/// cache key. The first task takes the lock and writes its outcome; the
/// others wait for the lock and read it. Without SLURM_JOB_ID, or without a
/// usable cache directory or lock file, every task decides on its own.
pub fn cachedDecide(c: *Ctx, env: Map, shell: bool) Stop!Outcome {
    last_cached = false;
    const p = cachePath(c, env, shell) orelse return decide(c, env, shell);
    const dirfd = fsx.openDir(fsx.cwd, p.dir, true) catch return decide(c, env, shell);
    defer sys.close(dirfd);
    const lock_name = c.arena.print("{s}.lock", .{p.name}) catch return decide(c, env, shell);
    // A lock file someone else made is neither locked on nor changed:
    // decide without the cache.
    const lockfd = (state.openPrivate(dirfd, lock_name, true) catch return decide(c, env, shell)) orelse return decide(c, env, shell);
    return releaseCacheLock(lockfd, lockedDecide(c, env, shell, dirfd, p.name, lockfd));
}

/// cachedDecide under the cache lock on `lockfd`: the outcome in the cache,
/// or a new decision, written there.
fn lockedDecide(c: *Ctx, env: Map, shell: bool, dirfd: sys.fd_t, name: []const u8, lockfd: sys.fd_t) Stop!Outcome {
    try lockExclusive(c, lockfd);
    if (readCache(c, dirfd, name, shell)) |o| {
        last_cached = true;
        return o;
    }
    if (c.limit) |l| try l.check();
    const outcome = try decide(c, env, shell);
    if (c.limit) |l| l.committing.store(true, .seq_cst);
    defer if (c.limit) |l| l.committing.store(false, .seq_cst);
    writeCache(c, dirfd, name, outcome);
    return outcome;
}

/// Close the cache lock once `outcome` is known. After an outcome, a failed
/// close is the OSError that Python's `finally: os.close(lockfd)` lets out,
/// which main reports as a skip. After a timeout, SIGTERM or another
/// OSError the failed close is dropped, so that the first stop is the one
/// reported. An interrupted close fails too: os.close does not retry it,
/// as PEP 475 exempts close, and raises InterruptedError.
fn releaseCacheLock(lockfd: sys.fd_t, outcome: Stop!Outcome) Stop!Outcome {
    const o = outcome catch |err| {
        _ = closeFd(lockfd);
        return err;
    };
    if (closeFd(lockfd)) |e| {
        os_failure = .{ .class = osErrorClass(e), .text = sys.describeErrno(e) };
        return error.Os;
    }
    return o;
}

/// Read-only decision summary produced by `--dry-run`.
pub const DryRunDecision = struct {
    /// What the guard would decide: `skip`, `noop`, `reloaded`, or `failed`.
    kind: Kind,
    /// CPU target recorded in `EESSI_SOFTWARE_SUBDIR`.
    was_cpu: []const u8 = "",
    /// CPU target selected for this node.
    now_cpu: []const u8 = "",
    /// Accelerator target recorded in `EESSI_ACCEL_SUBDIR`.
    was_accel: []const u8 = "",
    /// Accelerator target selected for this node.
    now_accel: []const u8 = "",
    /// Whether the accelerator target was compared.
    compare_accel: bool = true,
    /// Fallback CPU pin passed to the restore helper when waitpkg dropped the first choice.
    pin: []const u8 = "",
    /// Loaded `EESSI/<version>` module name when checked.
    eessi: []const u8 = "",
    /// Other loaded modules in order when checked.
    modules: []const []const u8 = &.{},
    /// Marker token `was->now` for reload or failure outcomes.
    marker: []const u8 = "",
    /// Short reason text for `skip` and `noop` outcomes.
    detail: ?[]const u8 = null,
    /// Diagnostic or failure message for `reloaded` and `failed` outcomes.
    message: ?[]const u8 = null,
};

/// Result of inspecting the cache file without creating a lock or writing.
pub const CacheProbe = struct {
    /// Cache file path that would be used, or null when no cache applies.
    path: ?[]const u8 = null,
    /// Whether a valid cache entry already exists at `path`.
    hit: bool = false,
    /// Outcome kind stored in that cache entry when `hit` is true.
    cached_kind: ?Kind = null,
};

/// Inspect the cache entry for `env` without creating a lock file or writing.
pub fn probeCacheReadonly(c: *Ctx, env: Map, shell: bool) CacheProbe {
    const p = cachePath(c, env, shell) orelse return .{};
    const full = std.fs.path.join(c.arena, &.{ p.dir, p.name }) catch return .{};
    const dirfd = fsx.openDir(fsx.cwd, p.dir, true) catch return .{ .path = full };
    defer sys.close(dirfd);
    if (readCache(c, dirfd, p.name, shell)) |o| {
        return .{ .path = full, .hit = true, .cached_kind = o.kind };
    }
    return .{ .path = full };
}

fn dryRunFailed(c: *Ctx, was_cpu: []const u8, now_cpu: []const u8, was_accel: []const u8, now_accel: []const u8, compare_accel: bool, pin: []const u8, eessi: []const u8, modules: []const []const u8, was_side: []const u8, tok_side: []const u8, message: []const u8) DryRunDecision {
    return .{
        .kind = .failed,
        .was_cpu = was_cpu,
        .now_cpu = now_cpu,
        .was_accel = was_accel,
        .now_accel = now_accel,
        .compare_accel = compare_accel,
        .pin = pin,
        .eessi = eessi,
        .modules = modules,
        .marker = fmt(c, "{s}->{s}", .{ side(was_side), side(tok_side) }),
        .message = line1(c, message, 500),
    };
}

/// Evaluate the guard decision without running restore or writing any state.
pub fn dryRunDecide(c: *Ctx, env: Map) Stop!DryRunDecision {
    if (c.limit) |l| try l.check();
    if (std.mem.eql(u8, env.get("EESSI_ARCH_GUARD") orelse empty, "0"))
        return .{ .kind = .skip, .detail = "EESSI_ARCH_GUARD=0" };
    const was = env.get("EESSI_SOFTWARE_SUBDIR") orelse empty;
    if (was.len == 0) return .{ .kind = .skip, .detail = "EESSI is not loaded" };
    const software_override = env.get("EESSI_SOFTWARE_SUBDIR_OVERRIDE") orelse empty;
    if (invalidGuardEnvironment(c, env)) |invalid|
        return dryRunFailed(c, was, "", "", "", true, "", "", &.{}, was, "invalid-environment", fmt(c, "eessi-arch-guard: {s}; environment left as it was", .{invalid}));
    if (software_override.len > 0 and text.safeRelSubdir(software_override))
        return .{ .kind = .skip, .was_cpu = was, .detail = "EESSI_SOFTWARE_SUBDIR_OVERRIDE is set" };
    if (nonEmpty(env, "EESSI_ARCHDETECT_OPTIONS_OVERRIDE"))
        return .{ .kind = .skip, .was_cpu = was, .detail = "EESSI_ARCHDETECT_OPTIONS_OVERRIDE is set" };

    const cpu = try probeCpu(c, env);
    if (cpu.status == .@"error")
        return dryRunFailed(c, was, "", "", "", true, "", "", &.{}, was, "archdetect-failed", fmt(c, "eessi-arch-guard: archdetect failed ({s}); environment left as it was", .{cpu.err}));
    if (cpu.status == .none) {
        if (std.mem.eql(u8, env.get("EESSI_ARCH_GUARD_MISSING") orelse empty, "ignore"))
            return .{ .kind = .skip, .was_cpu = was, .detail = "no EESSI software directory (ignored)" };
        const shown = if (cpu.candidates.len > 0) std.mem.join(c.arena, " ", cpu.candidates) catch "(none)" else "(none)";
        return dryRunFailed(c, was, "", "", "", true, "", "", &.{}, was, "no-software-dir", fmt(c, "eessi-arch-guard: no EESSI software directory for this node under {s} (candidates {s}); modules were loaded for {s}; environment left as it was", .{ env.get("EESSI_PREFIX") orelse empty, shown, was }));
    }

    const compare_accel = !nonEmpty(env, "EESSI_ACCELERATOR_TARGET_OVERRIDE");
    const was_accel = env.get("EESSI_ACCEL_SUBDIR") orelse empty;
    var now_accel = was_accel;
    if (compare_accel) {
        const accel = try probeAccel(c, env);
        if (accel.status == .@"error")
            return dryRunFailed(c, was, cpu.target, was_accel, "", compare_accel, cpu.override, "", &.{}, was, "archdetect-failed", fmt(c, "eessi-arch-guard: archdetect failed ({s}); environment left as it was", .{accel.err}));
        now_accel = accel.subdir;
    }
    const now = cpu.target;
    if (std.mem.eql(u8, now, was) and std.mem.eql(u8, now_accel, was_accel)) {
        return .{
            .kind = .noop,
            .was_cpu = was,
            .now_cpu = now,
            .was_accel = was_accel,
            .now_accel = now_accel,
            .compare_accel = compare_accel,
            .pin = cpu.override,
            .detail = "target already matches this node",
        };
    }

    var was_label = was;
    var now_label = now;
    if (compare_accel and !std.mem.eql(u8, was_accel, now_accel)) {
        was_label = fmt(c, "{s} {s}", .{ was, if (was_accel.len > 0) was_accel else "no accel" });
        now_label = fmt(c, "{s} {s}", .{ now, if (now_accel.len > 0) now_accel else "no accel" });
    }

    const loaded = parseLoaded(c, env);
    if (loaded.err.len > 0) {
        const unsafe_name = std.mem.eql(u8, loaded.err, "unsafe-module-name");
        const why = if (unsafe_name) "a loaded module name is not safe to pass to Lmod" else "the loaded module list has no single EESSI/<version> entry";
        return dryRunFailed(c, was, now, was_accel, now_accel, compare_accel, cpu.override, "", &.{}, was_label, if (unsafe_name) "unsafe-module-name" else "restore-failed", fmt(c, "eessi-arch-guard: {s}; environment left as it was", .{why}));
    }
    if (!lmodInvocable(env.get("LMOD_CMD") orelse empty))
        return dryRunFailed(c, was, now, was_accel, now_accel, compare_accel, cpu.override, loaded.eessi, loaded.others, was_label, "lmod-unavailable", fmt(c, "eessi-arch-guard: LMOD_CMD is missing or not executable; this node is {s}, the modules were loaded for {s}; environment left as it was", .{ now_label, was_label }));

    var work_why: []const u8 = "";
    _ = restoreWorkBase(c, env, &work_why) catch
        return dryRunFailed(c, was, now, was_accel, now_accel, compare_accel, cpu.override, loaded.eessi, loaded.others, was_label, "restore-failed", fmt(c, "eessi-arch-guard: restore failed (restore workspace unavailable: {s}); environment left as it was", .{work_why}));

    return .{
        .kind = .reloaded,
        .was_cpu = was,
        .now_cpu = now,
        .was_accel = was_accel,
        .now_accel = now_accel,
        .compare_accel = compare_accel,
        .pin = cpu.override,
        .eessi = loaded.eessi,
        .modules = loaded.others,
        .marker = fmt(c, "{s}->{s}", .{ side(was_label), side(now_label) }),
        .message = line1(c, fmt(c, "eessi-arch-guard: would reload modules for {s} (loaded for {s})", .{ now_label, was_label }), 500),
    };
}

/// The `nowMs` reading `timeout_s` seconds after `start_ms`: the deadline of
/// a run that started at `start_ms`.
pub fn deadlineAfter(start_ms: i64, timeout_s: f64) i64 {
    return start_ms +| @as(i64, @intFromFloat(@min(timeout_s * 1000.0, 9.2e15)));
}

/// Evaluate a dry-run decision under the deadline `deadline_ms`, a `nowMs`
/// reading, without touching the cache.
pub fn limitedDryRun(c: *Ctx, env: Map, deadline_ms: i64) error{Os}!DryRunDecision {
    var limit: Limit = .{ .deadline_ms = deadline_ms };
    c.limit = &limit;
    installLimit(&limit);
    defer {
        removeLimit(&limit);
        c.limit = null;
    }
    const was = env.get("EESSI_SOFTWARE_SUBDIR") orelse empty;
    return dryRunDecide(c, env) catch |err| switch (err) {
        error.Deadline => dryRunFailed(c, was, "", "", "", true, "", "", &.{}, was, "timeout", "eessi-arch-guard: decision exceeded the time limit; environment left as it was"),
        error.Terminated => dryRunFailed(c, was, "", "", "", true, "", "", &.{}, was, "terminated", "eessi-arch-guard: decision was terminated; environment left as it was"),
        error.Os => return error.Os,
    };
}

/// The decision under the deadline `deadline_ms`, a `nowMs` reading. A
/// timeout or SIGTERM is not cached.
pub fn limitedDecide(c: *Ctx, env: Map, shell: bool, deadline_ms: i64) error{Os}!Outcome {
    last_cached = false;
    var limit: Limit = .{ .deadline_ms = deadline_ms };
    c.limit = &limit;
    installLimit(&limit);
    defer {
        removeLimit(&limit);
        c.limit = null;
    }
    const was = env.get("EESSI_SOFTWARE_SUBDIR") orelse empty;
    return cachedDecide(c, env, shell) catch |err| switch (err) {
        error.Deadline => {
            if (cachePath(c, env, shell)) |p| {
                const dirfd = try openCacheDir(c, p.dir);
                defer sys.close(dirfd);
                const lock_name = c.arena.print("{s}.lock", .{p.name}) catch
                    return failed(c, was, "timeout", "eessi-arch-guard: decision exceeded the time limit; environment left as it was", null);
                if (state.openPrivate(dirfd, lock_name, false) catch null) |lockfd| {
                    defer sys.close(lockfd);
                    if (linux.errno(linux.flock(lockfd, std.posix.LOCK.EX | std.posix.LOCK.NB)) == .SUCCESS) {
                        if (readCache(c, dirfd, p.name, shell)) |o| {
                            last_cached = true;
                            return o;
                        }
                    }
                }
            }
            return failed(c, was, "timeout", "eessi-arch-guard: decision exceeded the time limit; environment left as it was", null);
        },
        error.Terminated => return failed(c, was, "terminated", "eessi-arch-guard: decision was terminated; environment left as it was", null),
        error.Os => return error.Os,
    };
}

test "dryRunDecide handles skip and missing EESSI without writing" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var env: Map = .empty;
    var c: Ctx = .{ .arena = a, .env = env, .strict = false, .self_exe = "" };
    const d1 = try dryRunDecide(&c, env);
    try std.testing.expectEqual(Kind.skip, d1.kind);
    try std.testing.expectEqualStrings("EESSI is not loaded", d1.detail.?);
    try env.put(a, "EESSI_ARCH_GUARD", "0");
    try env.put(a, "EESSI_SOFTWARE_SUBDIR", "x86_64/amd/zen4");
    const d2 = try dryRunDecide(&c, env);
    try std.testing.expectEqual(Kind.skip, d2.kind);
    try std.testing.expectEqualStrings("EESSI_ARCH_GUARD=0", d2.detail.?);
}

test "mkdtemp delegates to fsx.mkdtempReport with the guard prefix" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-mkdtemp");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};

    var c: Ctx = .{ .arena = a, .env = .empty, .strict = false, .self_exe = "" };
    var why: []const u8 = "";
    const created = mkdtemp(&c, base, &why).?;
    const expected_prefix = try std.fmt.allocPrint(a, "{s}/eessi-arch-guard-", .{base});
    try std.testing.expect(std.mem.startsWith(u8, created, expected_prefix));
    try std.testing.expectEqual(expected_prefix.len + 8, created.len);
    const st = try fsx.statAt(fsx.cwd, created, false);
    try std.testing.expect(st.isDir());
    try std.testing.expectEqual(@as(u32, 0), st.perm() & 0o077);

    const missing = try std.fmt.allocPrint(a, "{s}/missing", .{base});
    try std.testing.expect(mkdtemp(&c, missing, &why) == null);
    const prefix = try std.fmt.allocPrint(a, "[Errno 2] No such file or directory: '{s}/eessi-arch-guard-", .{missing});
    try std.testing.expect(std.mem.startsWith(u8, why, prefix));
    try std.testing.expectEqual(prefix.len + 9, why.len);
    try std.testing.expect(why[why.len - 1] == '\'');
}

test "privateFailure names the file for an open and not for a write" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Ctx = .{ .arena = a, .env = .empty, .strict = false, .self_exe = "" };
    var step: PrivateStep = .open;
    const missing = "/nonexistent-eessi-arch-guard-dir/it's";
    const open_err = if (writePrivate(missing, "x", 0o600, &step)) |_| return error.TestUnexpectedResult else |e| e;
    try std.testing.expectEqual(PrivateStep.open, step);
    try std.testing.expectEqualStrings(
        "[Errno 2] No such file or directory: \"" ++ missing ++ "\"",
        privateFailure(&c, open_err, missing, step),
    );
    const exists_err = if (writePrivate("/dev/null", "x", 0o600, &step)) |_| return error.TestUnexpectedResult else |e| e;
    try std.testing.expectEqualStrings("[Errno 17] File exists: '/dev/null'", privateFailure(&c, exists_err, "/dev/null", step));
    sys.last_errno = .INTR;
    try std.testing.expectEqualStrings("[Errno 4] Interrupted system call", privateFailure(&c, error.Unexpected, "/dev/null", .close));
    try std.testing.expectEqualStrings("InterruptedError", osErrorClass(.INTR));
}

test "runCaptured reports a relative program as not found when the working directory is removed" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Ctx = .{ .arena = a, .env = .empty, .strict = false, .self_exe = "" };
    var gone = try main_mod.RemovedCwd.enter();
    defer gone.restore();
    var why: []const u8 = "";
    try std.testing.expectError(error.CannotRun, runCaptured(&c, &.{"./tools/archdetect"}, .empty, null, false, &why));
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory: './tools/archdetect'", why);
}

test "cpuinfo lines are read as Python strips, splits and counts digits" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    try std.testing.expectEqual(@as(?usize, 1), processorId("\u{a0}processor\t: 1\u{3000}").?.id);
    try std.testing.expectEqual(@as(?usize, 1), processorId("processor : \u{661}").?.id);
    try std.testing.expectEqual(@as(?usize, 12), processorId("PROCESSOR: \u{ff11}\u{ff12}").?.id);
    try std.testing.expectEqual(@as(?usize, 7), processorId("processor : 0007\x1f").?.id);
    try std.testing.expectEqual(@as(?usize, null), processorId("processor : 99999999999999999999999").?.id);
    try std.testing.expect(processorId("processor :") == null);
    try std.testing.expect(processorId("processor : 1x") == null);
    try std.testing.expect(processorId("processor\u{a0}: 1") == null);
    try std.testing.expect(processorId("processor : \u{a0}1") == null);

    const field = cpuField(a, "\u{2003}model\u{a0}name\u{205f}:\u{1680}Xeon\u{202f}").?;
    try std.testing.expectEqualStrings("model_name", field.norm);
    try std.testing.expectEqualStrings("model\u{a0}name", field.raw);
    try std.testing.expectEqualStrings("Xeon", field.value);
    try std.testing.expectEqualStrings("cache_size", normKey(a, "Cache\u{3000}\u{a0}Size"));

    const flags = cpuField(a, "flags\u{a0}: fpu\u{a0}avx2\u{3000}fma").?;
    try std.testing.expectEqualStrings("flags", flags.norm);
    var tokens = tokenSet(a, flags.value);
    try std.testing.expect(tokens.contains("avx2"));
    try std.testing.expect(tokens.contains("fma"));
    try std.testing.expect(!tokens.contains("fpu\u{a0}avx2"));

    var both: CpuSet = .{};
    both.add(0);
    both.add(1);
    const shared = scopeCpuinfo(a, "processor : 0\nflags : avx2\u{a0}fma\n\nprocessor : \u{661}\nflags\u{a0}: avx2 fma waitpkg\n", both).?;
    try std.testing.expectEqualStrings("processor : 0\nflags : avx2 fma\n", shared);
}

test "readCpuFlags rejects a FIFO with buffered cpuinfo" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-flags-fifo");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/cpuinfo.fifo", .{base});
    try std.testing.expectEqual(
        linux.E.SUCCESS,
        linux.errno(
            linux.mknodat(
                fsx.cwd,
                (try sys.z(&zb, path)).ptr,
                0o010000 | 0o600,
                0,
            ),
        ),
    );
    const keeper = try sys.openat(fsx.cwd, path, .{ .NONBLOCK = true }, 0);
    defer sys.close(keeper);
    const writer = try sys.openat(
        fsx.cwd,
        path,
        .{ .ACCMODE = .WRONLY, .NONBLOCK = true },
        0,
    );
    try sys.writeAll(writer, "flags : avx2 waitpkg\n");
    sys.close(writer);
    try std.testing.expectEqual(@as(usize, 0), readCpuFlags(a, path).len);
}

fn writeReg(path: []const u8, data: []const u8) !void {
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
    defer sys.close(fd);
    try sys.writeAll(fd, data);
}

test "a capped cpuinfo read drops a cut tail and keeps a whole line" {
    try std.testing.expectEqualStrings("flags : avx2\n", completeCpuinfo("flags : avx2\nflags : wai", true));
    try std.testing.expectEqualStrings("flags : avx2", completeCpuinfo("flags : avx2", false));
    try std.testing.expectEqualStrings("flags : avx2\n", completeCpuinfo("flags : avx2\n", true));
    try std.testing.expectEqualStrings("", completeCpuinfo("flags : wai", true));
    try std.testing.expectEqualStrings("", completeCpuinfo("", true));
}

test "readCpuFlags drops a flags line the 16 MiB cap cuts and keeps a whole line" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-flags-cap");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};

    const whole = try std.fmt.allocPrint(a, "{s}/whole", .{base});
    try writeReg(whole, "flags : avx2 waitpkg\nflags : avx2");
    const whole_flags = readCpuFlags(a, whole);
    try std.testing.expect(text.inList(whole_flags, "avx2"));
    try std.testing.expect(!text.inList(whole_flags, "waitpkg"));

    const exact_path = try std.fmt.allocPrint(a, "{s}/exact", .{base});
    const exact = try std.testing.allocator.alloc(u8, cpuinfo_read_max);
    defer std.testing.allocator.free(exact);
    @memset(exact, ' ');
    const exact_line = "flags : waitpkg";
    @memcpy(exact[0..exact_line.len], exact_line);
    try writeReg(exact_path, exact);
    try std.testing.expect(text.inList(readCpuFlags(a, exact_path), "waitpkg"));

    const edge_extra = "flags : waitpkg\n";
    const edge_path = try std.fmt.allocPrint(a, "{s}/edge", .{base});
    const edge = try std.testing.allocator.alloc(u8, cpuinfo_read_max + edge_extra.len);
    defer std.testing.allocator.free(edge);
    @memset(edge, 'b');
    const kept = "\nflags : avx2 fma\n";
    @memcpy(edge[cpuinfo_read_max - kept.len .. cpuinfo_read_max], kept);
    @memcpy(edge[cpuinfo_read_max..], edge_extra);
    try writeReg(edge_path, edge);
    const edge_flags = readCpuFlags(a, edge_path);
    try std.testing.expect(text.inList(edge_flags, "avx2"));
    try std.testing.expect(text.inList(edge_flags, "fma"));
    try std.testing.expect(!text.inList(edge_flags, "waitpkg"));

    const cut_path = try std.fmt.allocPrint(a, "{s}/cut", .{base});
    const cut = try std.testing.allocator.alloc(u8, cpuinfo_read_max + 6);
    defer std.testing.allocator.free(cut);
    @memset(cut, 'a');
    const first = "flags : avx2 fma\n";
    const second = "flags : waitpkg ";
    @memcpy(cut[0..first.len], first);
    @memcpy(cut[first.len..][0..second.len], second);
    @memcpy(cut[cpuinfo_read_max..], "\nzzzz\n");
    try writeReg(cut_path, cut);
    const cut_flags = readCpuFlags(a, cut_path);
    try std.testing.expect(text.inList(cut_flags, "avx2"));
    try std.testing.expect(text.inList(cut_flags, "fma"));
    try std.testing.expect(!text.inList(cut_flags, "waitpkg"));

    const only_path = try std.fmt.allocPrint(a, "{s}/only", .{base});
    const only = try std.testing.allocator.alloc(u8, cpuinfo_read_max + 4);
    defer std.testing.allocator.free(only);
    @memset(only, 'a');
    const head = "flags : waitpkg ";
    @memcpy(only[0..head.len], head);
    @memcpy(only[cpuinfo_read_max..], "zz\n\n");
    try writeReg(only_path, only);
    try std.testing.expectEqual(@as(usize, 0), readCpuFlags(a, only_path).len);
}

test "cpuinfo words fold the long s to an s as a Python regular expression does" {
    try std.testing.expectEqual(@as(?usize, 11), foldedWord("proce\u{17f}\u{17f}or: 1", "processor"));
    try std.testing.expectEqual(@as(?usize, 9), foldedWord("PROCESSOR: 1", "processor"));
    try std.testing.expectEqual(@as(?usize, null), foldedWord("proces", "processor"));
    try std.testing.expectEqual(@as(?usize, null), foldedWord("proce\xc5ssor", "processor"));
    try std.testing.expectEqual(@as(?usize, 6), foldedWord("flag\u{17f}: x", "flags"));
    try std.testing.expectEqual(@as(?usize, 1), processorId("proce\u{17f}\u{17f}or\t: 1").?.id);
    try std.testing.expectEqual(@as(?usize, 3), processorId("PROCE\u{17f}sor: 3").?.id);
}

test "prepareCpuinfo writes scoped cpuinfo under TMPDIR" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-cpuinfo");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};

    const tmp_dir = try std.fmt.allocPrint(a, "{s}/tmp", .{base});
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, tmp_dir)).ptr, 0o700);
    const cpuinfo_path = try std.fmt.allocPrint(a, "{s}/cpuinfo", .{base});
    const cpuinfo =
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\flags : avx2
        \\
        \\processor : 1
        \\vendor_id : GenuineIntel
        \\flags : avx2 waitpkg
        \\
    ;
    try std.testing.expect(writePrivateNew(cpuinfo_path, cpuinfo, 0o600));

    var env: Map = .empty;
    try env.put(a, "TMPDIR", tmp_dir);
    try env.put(a, "EESSI_PROC_CPUINFO", cpuinfo_path);
    try env.put(a, "SLURM_CPU_BIND_LIST", "1");

    var c: Ctx = .{ .arena = a, .env = env, .strict = false, .self_exe = "" };
    var failure: TempFailure = .{};
    const prepared = try prepareCpuinfo(&c, env, &failure);
    defer if (prepared.cleanup) |p| unlinkPath(p);
    const expected_prefix = try std.fmt.allocPrint(a, "{s}/eessi-arch-guard-cpu-", .{tmp_dir});
    try std.testing.expect(std.mem.startsWith(u8, prepared.path, expected_prefix));
}

test "tempCpuFile names the refused path as Python's mkstemp error does" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var c: Ctx = .{ .arena = a, .env = .empty, .strict = false, .self_exe = "" };
    c.temp_dir = .{ .path = "/nonexistent-eag-dir" };
    var failure: TempFailure = .{};
    try std.testing.expectError(error.TempFile, tempCpuFile(&c, .empty, "x", &failure));
    try std.testing.expectEqualStrings("FileNotFoundError", failure.class);
    const prefix = "[Errno 2] No such file or directory: '/nonexistent-eag-dir/eessi-arch-guard-cpu-";
    try std.testing.expect(std.mem.startsWith(u8, failure.text, prefix));
    try std.testing.expectEqual(prefix.len + 8 + 1, failure.text.len);
    try std.testing.expect(std.mem.endsWith(u8, failure.text, "'"));
}

test "tempCpuFile writes a private file once and a short write is not an error" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-tempcpu");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    var c: Ctx = .{ .arena = a, .env = .empty, .strict = false, .self_exe = "" };
    c.temp_dir = .{ .path = base };
    var failure: TempFailure = .{};
    const path = try tempCpuFile(&c, .empty, "processor : 0\n", &failure);
    defer unlinkPath(path);
    const back = readFile(a, path, 100) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqualStrings("processor : 0\n", back);
}

test "closeFd reports the errno of a failed close as os.close raises it" {
    const fd = try sys.openat(fsx.cwd, "/dev/null", .{}, 0);
    try std.testing.expectEqual(@as(?linux.E, null), closeFd(fd));
    try std.testing.expectEqual(@as(?linux.E, .BADF), closeFd(fd));
    try std.testing.expectEqualStrings("OSError", osErrorClass(.BADF));
    try std.testing.expectEqualStrings("[Errno 9] Bad file descriptor", sys.describeErrno(.BADF));
}

test "scopeCpuinfoWithBase maps LXCFS renumbered blocks and keeps gapped logical IDs" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const lxcfs_cpuinfo =
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\core id : 1
        \\flags : avx2 fma
        \\
        \\processor : 1
        \\vendor_id : GenuineIntel
        \\core id : 3
        \\flags : avx2 fma avx512f waitpkg
        \\
    ;
    var base_1_3: CpuSet = .{};
    base_1_3.add(1);
    base_1_3.add(3);
    const both = scopeCpuinfoWithBase(a, lxcfs_cpuinfo, base_1_3, base_1_3).?;
    try std.testing.expect(std.mem.find(u8, both, "waitpkg") == null);
    try std.testing.expect(std.mem.find(u8, both, "avx2") != null);

    var only_3: CpuSet = .{};
    only_3.add(3);
    const three = scopeCpuinfoWithBase(a, lxcfs_cpuinfo, only_3, base_1_3).?;
    try std.testing.expect(std.mem.find(u8, three, "waitpkg") != null);

    const gapped_cpuinfo =
        \\processor : 0
        \\flags : avx2
        \\
        \\processor : 2
        \\flags : avx2 avx512f
        \\
        \\processor : 4
        \\flags : avx2 avx512f waitpkg
        \\
        \\processor : 6
        \\flags : sse2
        \\
    ;
    var allow_2_4: CpuSet = .{};
    allow_2_4.add(2);
    allow_2_4.add(4);
    const gapped = scopeCpuinfoWithBase(a, gapped_cpuinfo, allow_2_4, allow_2_4).?;
    try std.testing.expect(std.mem.find(u8, gapped, "processor : 2\n") != null);
    try std.testing.expect(std.mem.find(u8, gapped, "avx512f") != null);
    try std.testing.expect(std.mem.find(u8, gapped, "waitpkg") == null);
}

test "a field name is lower-cased as Python lower-cases it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("key", normKey(a, "\u{212A}ey"));
    try std.testing.expectEqualStrings("i\u{307}sa", normKey(a, "\u{130}SA"));
    try std.testing.expectEqualStrings("\u{17f}ize", normKey(a, "\u{17f}IZE"));
    try std.testing.expectEqualStrings("\u{3b1}\u{3c2}_\u{3c3}", normKey(a, "\u{391}\u{3a3}\u{2003}\u{3a3}"));
    const first = cpuField(a, "\u{212A}ey : v").?;
    const second = cpuField(a, "Key : v").?;
    try std.testing.expectEqualStrings(first.norm, second.norm);
    try std.testing.expectEqualStrings("\u{212A}ey", first.raw);
}

test "scopeCpuinfoWithBase intersects repeated flags lines on a kept processor" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cpuinfo =
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma avx512f waitpkg
        \\flags : avx2 fma
        \\features : sve sve2
        \\features : sve
        \\
        \\processor : 1
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma avx512f waitpkg
        \\features : sve sve2
        \\
    ;
    var only_0: CpuSet = .{};
    only_0.add(0);
    const scoped = scopeCpuinfoWithBase(a, cpuinfo, only_0, null).?;
    try std.testing.expect(std.mem.indexOf(u8, scoped, "processor : 0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, scoped, "processor : 1\n") == null);
    try std.testing.expect(std.mem.indexOf(u8, scoped, "flags : avx2 fma\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, scoped, "features : sve\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, scoped, "waitpkg") == null);
    try std.testing.expect(std.mem.indexOf(u8, scoped, "avx512f") == null);
    try std.testing.expect(std.mem.indexOf(u8, scoped, "sve2") == null);
}

test "scopeCpuinfoWithBase reads a header with a long s as a field, as Python does" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var both: CpuSet = .{};
    both.add(0);
    both.add(1);
    const plain =
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma
        \\
        \\processor : 1
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma
        \\
    ;
    try std.testing.expectEqual(@as(?[]const u8, null), scopeCpuinfoWithBase(a, plain, both, null));
    const long_s =
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma
        \\
        \\proceſſor : 1
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma
        \\
    ;
    const scoped = scopeCpuinfoWithBase(a, long_s, both, null).?;
    try std.testing.expectEqualStrings("processor : 0\nvendor_id : GenuineIntel\nflags : avx2 fma\n", scoped);
}

test "cgroupCpusFrom narrows wider sched affinity on cgroup v2 layouts" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const base = try @import("scratch_test.zig").alloc(a, "eag-cgroupv2");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};

    const cg_root = try std.fmt.allocPrint(a, "{s}/cgroup", .{base});
    const slice_dir = try std.fmt.allocPrint(a, "{s}/system.slice", .{cg_root});
    const slurm_dir = try std.fmt.allocPrint(a, "{s}/slurmstepd.scope", .{slice_dir});
    const job_dir = try std.fmt.allocPrint(a, "{s}/job_42", .{slurm_dir});
    const step_dir = try std.fmt.allocPrint(a, "{s}/step_0", .{job_dir});
    const task_dir = try std.fmt.allocPrint(a, "{s}/task_0", .{step_dir});
    for ([_][]const u8{ cg_root, slice_dir, slurm_dir, job_dir, step_dir, task_dir }) |dir| {
        _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, dir)).ptr, 0o700);
    }

    const step_eff = try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{step_dir});
    const task_eff = try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{task_dir});
    const proc_cg = try std.fmt.allocPrint(a, "{s}/proc_cgroup", .{base});
    try std.testing.expect(writePrivateNew(step_eff, "2-3\n", 0o600));
    try std.testing.expect(writePrivateNew(task_eff, "\n", 0o600));
    try std.testing.expect(writePrivateNew(proc_cg, "0::/system.slice/slurmstepd.scope/job_42/step_0/task_0\n", 0o600));

    const cg = cgroupCpusFrom(a, proc_cg, cg_root).?;
    try std.testing.expectEqual(@as(usize, 2), cg.count());
    try std.testing.expect(cg.has(2) and cg.has(3));

    const ns_root = try std.fmt.allocPrint(a, "{s}/nscg", .{base});
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, ns_root)).ptr, 0o700);
    const ns_eff = try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{ns_root});
    const ns_proc = try std.fmt.allocPrint(a, "{s}/ns_proc", .{base});
    try std.testing.expect(writePrivateNew(ns_eff, "4,6\n", 0o600));
    try std.testing.expect(writePrivateNew(ns_proc, "0::/\n", 0o600));
    const ns_cg = cgroupCpusFrom(a, ns_proc, ns_root).?;
    try std.testing.expectEqual(@as(usize, 2), ns_cg.count());
    try std.testing.expect(ns_cg.has(4) and ns_cg.has(6));

    var wide_sched: CpuSet = .{};
    for (0..8) |cpu| wide_sched.add(cpu);
    const bounds = taskCpuBounds(.empty, wide_sched, cg);
    try std.testing.expect(bounds.allowed.?.eql(cg));
    try std.testing.expect(bounds.base_cpus.?.eql(cg));

    var narrow_sched: CpuSet = .{};
    narrow_sched.add(2);
    const narrow = taskCpuBounds(.empty, narrow_sched, cg);
    try std.testing.expect(narrow.base_cpus.?.eql(cg));
    try std.testing.expect(narrow.allowed.?.eql(narrow_sched));

    const lxcfs_narrow =
        \\processor : 0
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma
        \\
        \\processor : 1
        \\vendor_id : GenuineIntel
        \\flags : avx2 fma avx512f waitpkg
        \\
    ;
    var cgroup_4_5: CpuSet = .{};
    cgroup_4_5.add(4);
    cgroup_4_5.add(5);
    var affinity_4: CpuSet = .{};
    affinity_4.add(4);
    const remap_bounds = taskCpuBounds(.empty, affinity_4, cgroup_4_5);
    const scoped = scopeCpuinfoWithBase(a, lxcfs_narrow, remap_bounds.allowed.?, remap_bounds.base_cpus).?;
    try std.testing.expect(std.mem.find(u8, scoped, "flags : avx2 fma\n") != null);
    try std.testing.expect(std.mem.find(u8, scoped, "waitpkg") == null);
    try std.testing.expect(std.mem.find(u8, scoped, "processor : 0\nflags :\n") == null);
}

fn makeDirs(path: []const u8) void {
    var buf: [sys.path_max:0]u8 = undefined;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i != path.len and path[i] != '/') continue;
        const z = sys.z(&buf, path[0..i]) catch return;
        _ = linux.mkdirat(fsx.cwd, z.ptr, 0o755);
    }
}

fn writeUnder(arena: Allocator, path: []const u8, data: []const u8) !void {
    _ = arena;
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return error.TestUnexpectedResult;
    makeDirs(path[0..slash]);
    try std.testing.expect(writePrivateNew(path, data, 0o644));
}

fn expectCpus(set: ?CpuSet, ids: []const usize) !void {
    const found = set orelse return error.TestExpectedEqual;
    var cpu: usize = 0;
    while (cpu < cpu_id_max) : (cpu += 1) {
        var want = false;
        for (ids) |id| {
            if (id == cpu) want = true;
        }
        try std.testing.expectEqual(want, found.has(cpu));
    }
}

fn cgroupFixture(arena: Allocator, name: []const u8) ![]const u8 {
    const tag = try std.fmt.allocPrint(arena, "eag-cgv1-{s}", .{name});
    defer arena.free(tag);
    const base = try @import("scratch_test.zig").alloc(arena, tag);
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    return base;
}

test "mountinfo unescape keeps invalid octal literal" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const unescaped = unescapeMountinfo(
        arena_state.allocator(),
        "/bad\\089/high\\777/good\\040path",
    ).?;
    try std.testing.expectEqualStrings(
        "/bad\\089/high\\777/good path",
        unescaped,
    );
}

test "root cpuset walk does not read relative to cwd" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const relative = "cpuset.cpus.effective";
    try std.testing.expect(writePrivateNew(relative, "7\n", 0o600));
    defer unlinkPath(relative);
    try std.testing.expect(walkCpuset(arena_state.allocator(), "/", "/") == null);
    // dirname("//job") is "/", so this walk must not open the relative file either.
    try std.testing.expect(walkCpuset(arena_state.allocator(), "//job", "/") == null);
}

test "cpuset file is read as Python strips and parses it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "pad");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const inner = try std.fmt.allocPrint(a, "{s}/job", .{base});
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{base}), "6\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{inner}), "\u{a0}1\u{2003}\n\u{3000}");
    try expectCpus(walkCpuset(a, inner, base), &.{1});
    const blank = try std.fmt.allocPrint(a, "{s}/blank", .{base});
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{blank}), "\u{a0}\n\u{3000}");
    try expectCpus(walkCpuset(a, blank, base), &.{6});
}

test "cgroup v1 cpuset mounted off the default path" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "off");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const proc_dir = try std.fmt.allocPrint(a, "{s}/proc/self", .{base});
    const cg = try std.fmt.allocPrint(a, "{s}/sys/fs/cgroup", .{base});
    const point = try std.fmt.allocPrint(a, "{s}/cgroup/cpuset", .{base});
    const other = try std.fmt.allocPrint(a, "{s}/cgroup/notcpuset", .{base});
    const proc_file = try std.fmt.allocPrint(a, "{s}/cgroup", .{proc_dir});
    const mountinfo = try std.fmt.allocPrint(a, "{s}/mountinfo", .{proc_dir});
    try writeUnder(a, proc_file, "2:cpuset:/job:42\n");
    const mi = try std.fmt.allocPrint(a, "21 20 0:21 / {s} rw - cgroup cgroup rw,cpusetfoo\n22 20 0:22 / {s} rw - cgroup cgroup rw,cpuset\n", .{ other, point });
    try writeUnder(a, mountinfo, mi);
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job:42/cpuset.cpus.effective", .{other}), "0-3\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job:42/cpuset.cpus.effective", .{point}), "4-5\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset/job:42/cpuset.cpus.effective", .{cg}), "0\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job:42/cpuset.cpus.effective", .{cg}), "1\n");
    try expectCpus(cgroupCpusFrom(a, proc_file, cg), &.{ 4, 5 });
}

test "controllers are split as Python splits them" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "ctl");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const joined = try std.fmt.allocPrint(a, "{s}/joined", .{base});
    const padded = try std.fmt.allocPrint(a, "{s}/padded", .{base});
    const glued = try std.fmt.allocPrint(a, "{s}/glued", .{base});
    const bad = try std.fmt.allocPrint(a, "{s}/bad", .{base});
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cgroup.controllers", .{joined}), "cpu\u{a0}cpuset\u{2003}memory\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cgroup.controllers", .{padded}), "\u{3000}cpuset\u{1680}\x1f\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cgroup.controllers", .{glued}), "cpuset\u{200b}memory cpu\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cgroup.controllers", .{bad}), "cpu cpuset\xff memory\n");
    try std.testing.expect(controllersAllow(a, joined));
    try std.testing.expect(controllersAllow(a, padded));
    try std.testing.expect(!controllersAllow(a, glued));
    try std.testing.expect(!controllersAllow(a, bad));
    try std.testing.expect(controllersAllow(a, try std.fmt.allocPrint(a, "{s}/missing", .{base})));
}

test "nested cgroup stops at the cpuset mount" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "nest");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const proc_dir = try std.fmt.allocPrint(a, "{s}/proc/self", .{base});
    const cg = try std.fmt.allocPrint(a, "{s}/sys/fs/cgroup", .{base});
    const point = try std.fmt.allocPrint(a, "{s}/cgroup/cpuset", .{base});
    const proc_file = try std.fmt.allocPrint(a, "{s}/cgroup", .{proc_dir});
    try writeUnder(a, proc_file, "2:cpuset:/a/b/c\n");
    const mi = try std.fmt.allocPrint(a, "22 20 0:22 / {s} rw - cgroup cgroup rw,cpuset\n", .{point});
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/mountinfo", .{proc_dir}), mi);
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/a/cpuset.cpus.effective", .{point}), "6,7\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cgroup/cpuset.cpus.effective", .{base}), "9\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset/a/cpuset.cpus.effective", .{cg}), "1\n");
    try expectCpus(cgroupCpusFrom(a, proc_file, cg), &.{ 6, 7 });
}

test "missing cpuset controller is not a cpuset" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "miss");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const proc_dir = try std.fmt.allocPrint(a, "{s}/proc/self", .{base});
    const cg = try std.fmt.allocPrint(a, "{s}/sys/fs/cgroup", .{base});
    const cpu = try std.fmt.allocPrint(a, "{s}/cpu,cpuacct", .{cg});
    const proc_file = try std.fmt.allocPrint(a, "{s}/cgroup", .{proc_dir});
    try writeUnder(a, proc_file, "2:cpu,cpuacct:/job\n0::/job\n");
    const mi = try std.fmt.allocPrint(a, "30 20 0:30 / {s} rw - cgroup cgroup rw,cpu,cpuacct\n31 20 0:31 / {s} rw - cgroup2 cgroup2 rw\n", .{ cpu, cg });
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/mountinfo", .{proc_dir}), mi);
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job/cgroup.controllers", .{cpu}), "cpu mycpuset memory\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job/cpuset.cpus.effective", .{cpu}), "8\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job/cgroup.controllers", .{cg}), "cpu mycpuset memory\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job/cpuset.cpus.effective", .{cg}), "8\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cgroup.controllers", .{cg}), "cpu mycpuset memory\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{cg}), "9\n");
    try std.testing.expect(cgroupCpusFrom(a, proc_file, cg) == null);
}

fn rewriteUnder(arena: Allocator, path: []const u8, data: []const u8) !void {
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.unlinkat(fsx.cwd, (try sys.z(&zb, path)).ptr, 0);
    try writeUnder(arena, path, data);
}

test "cgroupCpusFrom refuses a cgroup path that climbs out of its root" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "climb");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const proc_dir = try std.fmt.allocPrint(a, "{s}/proc/self", .{base});
    const cg = try std.fmt.allocPrint(a, "{s}/sys/fs/cgroup", .{base});
    const outside = try std.fmt.allocPrint(a, "{s}/sys/fs/outside", .{base});
    const proc_file = try std.fmt.allocPrint(a, "{s}/cgroup", .{proc_dir});
    const mount_file = try std.fmt.allocPrint(a, "{s}/mountinfo", .{proc_dir});
    try writeUnder(a, proc_file, "0::/../outside\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{outside}), "9\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{cg}), "0-3\n");
    try std.testing.expect(cgroupCpusFrom(a, proc_file, cg) == null);
    const mi = try std.fmt.allocPrint(a, "40 20 0:40 / {s} rw - cgroup2 cgroup2 rw\n", .{cg});
    try writeUnder(a, mount_file, mi);
    try std.testing.expect(cgroupCpusFrom(a, proc_file, cg) == null);
    try rewriteUnder(a, proc_file, "0::/job/../task\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/task/cpuset.cpus.effective", .{cg}), "5\n");
    try expectCpus(cgroupCpusFrom(a, proc_file, cg), &.{5});
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/task", .{cg}), confinedDir(a, cg, "/job/./../task").?);
    try std.testing.expect(confinedDir(a, cg, "/job/../../outside") == null);
    try std.testing.expect(confinedDir(a, cg, "/job\x00") == null);
    try std.testing.expect(walkCpuset(a, try std.fmt.allocPrint(a, "{s}/../outside", .{cg}), cg) == null);
}

test "dotdot mount root keeps the cgroup root" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try cgroupFixture(a, "dot");
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const proc_dir = try std.fmt.allocPrint(a, "{s}/proc/self", .{base});
    const cg = try std.fmt.allocPrint(a, "{s}/sys/fs/cgroup", .{base});
    const outside = try std.fmt.allocPrint(a, "{s}/outside", .{base});
    const proc_file = try std.fmt.allocPrint(a, "{s}/cgroup", .{proc_dir});
    try writeUnder(a, proc_file, "0::/../job\n");
    const mi = try std.fmt.allocPrint(a, "40 20 0:40 /.. {s} rw - cgroup2 cgroup2 rw\n", .{outside});
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/mountinfo", .{proc_dir}), mi);
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/job/cpuset.cpus.effective", .{outside}), "9\n");
    try writeUnder(a, try std.fmt.allocPrint(a, "{s}/cpuset.cpus.effective", .{cg}), "0-3\n");
    try std.testing.expect(cgroupCpusFrom(a, proc_file, cg) == null);
    try rewriteUnder(a, proc_file, "0::/job/..\n");
    const inside = try std.fmt.allocPrint(a, "40 20 0:40 /job/.. {s} rw - cgroup2 cgroup2 rw\n", .{outside});
    try rewriteUnder(a, try std.fmt.allocPrint(a, "{s}/mountinfo", .{proc_dir}), inside);
    try expectCpus(cgroupCpusFrom(a, proc_file, cg), &.{ 0, 1, 2, 3 });
}

test "parseCpuSpec rejects trailing commas" {
    try std.testing.expect(parseCpuSpec("0,") == null);
    try std.testing.expect(parseCpuSpec("0-1,") == null);
    try std.testing.expect(parseCpuSpec("0, ") == null);
    try std.testing.expect(parseCpuSpec("cpu[0,]") == null);
    try std.testing.expect(parseCpuSpec("0 1") == null);
    try std.testing.expect(parseCpuSpec("0 - 1") == null);
    try std.testing.expect(parseCpuSpec("0,1") != null);
    try std.testing.expect(parseCpuSpec("cpu[0, 1]") != null);
}

test "parseCpuSpec unions a mask_cpu list" {
    try expectCpus(parseCpuSpec("0x2"), &.{1});
    try expectCpus(parseCpuSpec("0x2,0x4"), &.{ 1, 2 });
    try expectCpus(parseCpuSpec("0x2,0x2"), &.{1});
    try expectCpus(parseCpuSpec("0X2, 0x4"), &.{ 1, 2 });
    try expectCpus(parseCpuSpec("0x0,0x2"), &.{1});
    try std.testing.expect(parseCpuSpec("0x1,") == null);
    try std.testing.expect(parseCpuSpec("0x1,0x") == null);
    try std.testing.expect(parseCpuSpec("0x1,2") == null);
    var high: [2 + 1 + 1024]u8 = undefined;
    high[0] = '0';
    high[1] = 'x';
    high[2] = '1';
    @memset(high[3..], '0');
    try std.testing.expect(parseCpuSpec(&high) == null);
    var listed: [4 + high.len]u8 = undefined;
    @memcpy(listed[0..4], "0x2,");
    @memcpy(listed[4..], &high);
    try std.testing.expect(parseCpuSpec(&listed) == null);
}

test "parseCpuSpec reads a mask and its padding as Python's int and strip do" {
    try expectCpus(parseCpuSpec("0x_2"), &.{1});
    try expectCpus(parseCpuSpec("0x0_2"), &.{1});
    try expectCpus(parseCpuSpec("0x\u{662}"), &.{1});
    try expectCpus(parseCpuSpec("0x\u{ff12}"), &.{1});
    try expectCpus(parseCpuSpec("0x\u{1d7d0}"), &.{1});
    try expectCpus(parseCpuSpec("\u{a0}0x2\u{3000}"), &.{1});
    try expectCpus(parseCpuSpec("0x2\u{a0},0x4"), &.{ 1, 2 });
    try expectCpus(parseCpuSpec("0x2\x0b,0x4"), &.{ 1, 2 });
    try expectCpus(parseCpuSpec("0x2 \t,0x4"), &.{ 1, 2 });
    try expectCpus(parseCpuSpec("0x2\u{85},0x4"), &.{ 1, 2 });
    try std.testing.expect(parseCpuSpec("0x\u{662}\x1f,0x4") == null);
    try std.testing.expect(parseCpuSpec("0x2\x1f,0x4") == null);
    try std.testing.expect(parseCpuSpec("0x2_") == null);
    try std.testing.expect(parseCpuSpec("0x__2") == null);
    try std.testing.expect(parseCpuSpec("0x_") == null);
    try std.testing.expect(parseCpuSpec("0x2__0") == null);
    try std.testing.expect(parseCpuSpec("0x 2") == null);
    try std.testing.expect(parseCpuSpec("0x\xff2") == null);
    try std.testing.expect(parseCpuSpec("0x\u{a0}2") == null);
}

test "resolvePath searches default_path and empty colon entries" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const empty_env: Map = .empty;
    try std.testing.expect(resolvePath(a, "sh", empty_env) != null);

    var colon_env: Map = .empty;
    try colon_env.put(a, "PATH", ":/bin");
    try std.testing.expect(resolvePath(a, "sh", colon_env) != null);
}
