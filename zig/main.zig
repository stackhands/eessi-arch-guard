//! eessi-arch-guard: a Slurm TaskProlog that reloads the EESSI module
//! environment when the loaded CPU or accelerator target is not this
//! node's. It exits 0 on every path a prolog can take, unless --strict asks
//! for 78 on a failed decision or a chained prolog gives its own status: a
//! panic, a crash signal, a failed write or a call that does not return by
//! the time limit prints one skip line instead of killing or holding the
//! task.
const std = @import("std");
const linux = std.os.linux;
const build_options = @import("build_options");
const common = @import("zig_common");
const text = @import("text.zig");
const pytext = common.pytext;
const envmap = @import("envmap.zig");
const guard = @import("guard.zig");
const jsonout = @import("jsonout.zig");
const jsonline = @import("jsonline.zig");
const syslog = @import("syslog.zig");
const sitetools = @import("sitetools.zig");
const explain = @import("explain.zig");
const compare = @import("compare.zig");
const checkconfig = @import("checkconfig.zig");

const sys = common.sys;
const fsx = common.fsx;
const proc = common.proc;
const cli = common.cli;
const argparse = common.argparse;
const json = common.json;
const Allocator = std.mem.Allocator;
const Py = json.Py;
const empty: []const u8 = "";

/// The version `--version` prints first, `.version` of build.zig.zon.
pub const version = build_options.version;
const tool = "eessi-arch-guard";
/// The bare version, then this build.
const version_text = cli.versionLine(tool, version, build_options.commit)[tool.len + 1 ..];
const strict_failure_exit = explain.strict_failure_exit;
/// The default time limit in seconds: the Python guard's 60 when neither `--timeout` nor the configuration file sets one.
pub const default_timeout: f64 = 60.0;
/// TIMEOUT_MAX, as Python prints it: the Python guard's subprocess waits
/// with poll(), whose timeout is a C int of milliseconds.
pub const timeout_max: f64 = 2147483.647;
/// `timeout_max` as the Python guard prints it.
pub const timeout_max_text = "2147483.647";

const help_text =
    \\usage: eessi-arch-guard [--shell] [--strict] [--dry-run] [--explain] [--json]
    \\                        [--chain PATH] [--timeout SEC] [--syslog TARGET]
    \\                        [--restore] [-h|--help] [--version]
    \\       eessi-arch-guard --check-submit --partition NAME [--constraint NAME]
    \\                        [--eb-stack PATH] [--json]
    \\       eessi-arch-guard --check-submit --target TARGET [--eb-stack PATH] [--json]
    \\       eessi-arch-guard --check-mount [--repo PATH] [--site PATH] [--eessi PATH]
    \\                        [--modulepath PATH] [--mountinfo FILE] [--require-input]
    \\                        [--json]
    \\       eessi-arch-guard --check-revision --stat FILE [--min N] [--json]
    \\       eessi-arch-guard --compare-config FILE [--json]
    \\       eessi-arch-guard --check-config [FILE] [--json]
    \\
    \\Slurm TaskProlog: when the loaded EESSI CPU or accelerator target is not this
    \\node's, print export/unset lines for the reloaded module environment.
    \\--check-submit checks LOADEDMODULES against a mapped target without changing it.
    \\--partition NAME selects submit_target.partition.NAME from the site config.
    \\--constraint NAME also requires submit_target.constraint.NAME to select that target.
    \\--target TARGET checks against that EESSI CPU target, such as x86_64/amd/zen4,
    \\with no site config.
    \\--eb-stack PATH selects the eb-stack executable used for the read-only check.
    \\--shell prints bash for: eval "$(eessi-arch-guard --shell)"
    \\--strict returns 78 on a failed decision or an unexpected exception.
    \\--dry-run evaluates config, chain, probes, and decision without writing state.
    \\--explain prints the recorded EESSI target, the target detected on this node,
    \\and whether the guard reloads the module stack or keeps it, and writes no
    \\cache and no state.
    \\--json prints one line of JSON with schema_version 1. On a decision run it
    \\replaces prolog or shell lines; with --dry-run it also carries the diagnostic
    \\keys; with --explain it prints the explanation; with --check-submit it
    \\replaces the text summary; with --check-mount and --check-revision it
    \\replaces the text report; with --compare-config it
    \\replaces the difference list; with --check-config it replaces the findings.
    \\--chain PATH runs an existing task prolog first. Slurm does not pass arguments,
    \\so a site sets this in a wrapper or in a root-owned eessi-arch-guard.conf.
    \\--timeout SEC bounds the decision. The default is 60 seconds.
    \\--syslog TARGET sends structured RFC 5424 or journald decision events.
    \\--check-mount says whether the EESSI repository is on a cvmfs mount and the site
    \\module directory precedes the EESSI one on MODULEPATH; exit 0 when both hold.
    \\--check-revision reads `cvmfs_config stat` output from --stat FILE, prints the
    \\client revision, and exits 1 when it is older than --min N.
    \\--compare-config FILE evaluates the decision under the configuration in use
    \\and under FILE, and prints each decision field whose value differs.
    \\The comparison writes no cache and no state.
    \\Exit 0 when the decisions agree, 1 when a field differs, and 2 on a usage
    \\or read error.
    \\--check-config [FILE] reports each line of FILE that the guard or the site
    \\package ignores or refuses, with its line number and reason.
    \\Without FILE it reads the configuration file the guard would look for.
    \\The check runs no chain, writes no cache and sends no syslog event.
    \\Exit 0 when no line is reported, 1 when one is, and 2 on a read error.
    \\--restore reads a JSON restore request on stdin and writes the JSON result.
    \\-h, --help print this text. --version prints the version.
    \\
;

// ---- the exit-0 guarantee ------------------------------------------------

/// Set before anything can fail: where the skip line goes, whether this
/// task prints it, and what to exit.
var emergency_shell = false;
var emergency_announce = true;
var emergency_strict = false;
var emergency_json = false;
var emergency_json_shell = false;
var emergency_was: []const u8 = "unrecognized";

fn formatEmergencyLine(out: []u8, kind: []const u8, detail: []const u8) []const u8 {
    return text.formatBoundedParts(
        out,
        &.{ "eessi-arch-guard: skipped, ", kind, ": ", detail },
        500,
        true,
        text.prolog_line_max - "print ".len - 1,
    );
}

fn emergencyWrite(kind: []const u8, detail: []const u8) void {
    // No allocation here: a crash may have come from the allocator.
    var buf: [2048]u8 = undefined;
    const line = formatEmergencyLine(&buf, kind, detail);
    if (emergency_shell) {
        cli.put(2, line);
        cli.put(2, "\n");
    } else if (emergency_announce) {
        cli.put(1, "print ");
        cli.put(1, line);
        cli.put(1, "\n");
    }
}

fn appendJsonBytes(buf: []u8, pos: *usize, s: []const u8) bool {
    for (s) |c| {
        if (c == '"' or c == '\\') {
            if (pos.* + 2 > buf.len) return false;
            buf[pos.*] = '\\';
            buf[pos.* + 1] = c;
            pos.* += 2;
        } else if (c < 0x20 or c >= 0x7f) {
            if (pos.* + 6 > buf.len) return false;
            const hex = "0123456789abcdef";
            buf[pos.*] = '\\';
            buf[pos.* + 1] = 'u';
            buf[pos.* + 2] = '0';
            buf[pos.* + 3] = '0';
            buf[pos.* + 4] = hex[c >> 4];
            buf[pos.* + 5] = hex[c & 15];
            pos.* += 6;
        } else {
            if (pos.* + 1 > buf.len) return false;
            buf[pos.*] = c;
            pos.* += 1;
        }
    }
    return true;
}

fn emergencyWriteJson(kind: []const u8) void {
    var buf: [8192]u8 = undefined;
    var pos: usize = 0;
    const code: u8 = if (emergency_strict) strict_failure_exit else 0;
    const semantic: []const u8 = if (emergency_strict) "strict-failure" else "ok";
    const shell_s: []const u8 = if (emergency_json_shell) "true" else "false";
    const strict_s: []const u8 = if (emergency_strict) "true" else "false";
    const p1 = std.mem.print(buf[pos..], "{{\"cached\": false, \"cause\": \"", .{}) catch return;
    pos += p1.len;
    if (!appendJsonBytes(&buf, &pos, kind)) return;
    const p2 = std.mem.print(
        buf[pos..],
        "\", \"decision\": \"failed\", \"detail\": null, \"exit\": {d}, \"exit_semantic\": \"{s}\", \"kind\": \"decision\", \"message\": \"\", \"now\": null, \"reload_needed\": true, \"schema_version\": 1, \"shell\": {s}, \"strict\": {s}, \"was\": \"",
        .{ code, semantic, shell_s, strict_s },
    ) catch return;
    pos += p2.len;
    if (!appendJsonBytes(&buf, &pos, emergency_was)) return;
    const p3 = std.mem.print(buf[pos..], "\"}}\n", .{}) catch return;
    pos += p3.len;
    writeOnce(1, buf[0..pos]);
}

fn rawEnvWas(envp: proc.Envp) []const u8 {
    const prefix = "EESSI_SOFTWARE_SUBDIR=";
    var i: usize = 0;
    while (envp[i]) |p| : (i += 1) {
        const entry = std.mem.span(p);
        if (std.mem.startsWith(u8, entry, prefix)) {
            const v = entry[prefix.len..];
            if (v.len == 0 or v.len > 512 or text.hasLineBreakOrNul(v)) return "unrecognized";
            return v;
        }
    }
    return "unrecognized";
}

/// _announce for a prolog: SLURM_LOCALID unset or exactly "0". Read from the
/// raw block, without allocating; the first entry of a name wins, as in
/// envmap.fromEnvp.
fn localTaskZero(envp: proc.Envp) bool {
    const prefix = "SLURM_LOCALID=";
    var i: usize = 0;
    while (envp[i]) |p| : (i += 1) {
        const entry = std.mem.span(p);
        if (std.mem.startsWith(u8, entry, prefix)) return std.mem.eql(u8, entry[prefix.len..], "0");
    }
    return true;
}

/// Output a chained prolog gave and that is not yet written: Python's main
/// writes it before the skip line, so an emergency does too.
var emergency_chain: []const u8 = "";
/// Set once `emergency_chain` holds the chained output, so the watchdog
/// thread reads the slice only after the main thread has finished writing
/// it.
var emergency_chain_ready: std.atomic.Value(bool) = .init(false);
/// check-revision and check-mount exit 1 on a crash. check-submit,
/// restore, --compare-config and --check-config exit 2 when that mode
/// runs. None of them is a prolog skip.
var emergency_gate: bool = false;
var emergency_gate_status: u8 = 1;

// ---- the watchdog --------------------------------------------------------
//
// The deadline of `guard.Limit` is checked between the steps of a decision
// and in the waits for a command and for the cache lock. A system call of
// this program's own that does not return, such as a stat on a stalled
// network or CernVM-FS mount, is past all of those checks, and a signal
// handler does not help: the kernel runs a handler only when the call
// returns, and such a wait ends for a fatal signal alone. So a second
// thread keeps the time. It shares no lock and no allocator with the main
// thread, and at the deadline it makes only kill, write and exit_group
// calls on values that were complete before it could read them; exit_group
// ends the main thread wherever it is blocked.

/// How long after the deadline the watchdog ends the run. Until then the
/// decision's own timeout path has the time to kill its command, read the
/// cache and print a failed decision that names the cause.
pub const watchdog_grace_ms: i64 = 5_000;
/// The longest single sleep of the watchdog thread, so that it sees a
/// deadline moved by the configuration file within this time.
const watchdog_slice_ms: i64 = 100;
const watchdog_class = "TimeoutError";
const watchdog_text = "the time limit passed in a call that did not return";

const owner_none: u8 = 0;
const owner_main: u8 = 1;
const owner_watchdog: u8 = 2;

/// The `guard.nowMs` reading at which the watchdog ends the run.
var watchdog_deadline_ms: std.atomic.Value(i64) = .init(std.math.maxInt(i64));
/// Which thread writes the result of the run: the first to take it. It
/// keeps a skip line of the watchdog from following or cutting a result.
var output_owner: std.atomic.Value(u8) = .init(owner_none);
/// The thread id of the watchdog, 0 before it runs.
var watchdog_tid: std.atomic.Value(i32) = .init(0);
threadlocal var compare_read_deadline_ms: i64 = std.math.maxInt(i64);

/// True when `who` is the first to take the result, or has it already.
fn takeOutput(who: u8) bool {
    const was = output_owner.cmpxchgStrong(owner_none, who, .seq_cst, .seq_cst) orelse return true;
    return was == who;
}

/// Take the result for the calling thread before it writes it: from here
/// the watchdog no longer ends the run. When the watchdog has taken it, the
/// run is ending with the skip line, and the main thread waits here for
/// that exit; the watchdog thread itself, in a panic of its own, goes on.
fn ownOutput() void {
    if (takeOutput(owner_main)) return;
    if (linux.gettid() == watchdog_tid.load(.seq_cst)) return;
    while (true) {
        const ts: linux.timespec = .{ .sec = 3600, .nsec = 0 };
        _ = linux.nanosleep(&ts, null);
    }
}

/// Sleep until the `guard.nowMs` reading in `deadline` has passed, reading
/// it again after each sleep of at most `watchdog_slice_ms`.
fn sleepUntil(deadline: *const std.atomic.Value(i64)) void {
    while (true) {
        const left = deadline.load(.seq_cst) -| guard.nowMs();
        if (left <= 0) return;
        const ts: linux.timespec = .{ .sec = 0, .nsec = @intCast(@min(left, watchdog_slice_ms) * std.time.ns_per_ms) };
        _ = linux.nanosleep(&ts, null);
    }
}

/// The watchdog thread: at its deadline, unless the main thread is already
/// writing the result, kill the command the decision runs, write the
/// chained output and the skip line, and exit 0, or 78 with --strict, as
/// `emergencyExit` does. When `emergency_gate` is set it exits with
/// `emergency_gate_status` and writes nothing, as `emergencyExit` does.
/// Nothing here allocates or takes a lock.
fn watchdogMain() void {
    watchdog_tid.store(linux.gettid(), .seq_cst);
    sleepUntil(&watchdog_deadline_ms);
    guard.killChild();
    if (emergency_gate) linux.exit_group(emergency_gate_status);
    // A stuck write on the main thread must not outlive the deadline, even
    // after that thread has taken the output. The skip line is one
    // non-blocking write: a pipe with a single free byte must not stall
    // exit_group.
    if (takeOutput(owner_watchdog)) {
        const line_fd: sys.fd_t = if (emergency_shell and !emergency_json) 2 else 1;
        if (writableNow(line_fd)) {
            if (emergency_json) {
                emergencyWriteJson(watchdog_class);
            } else {
                if (!emergency_shell and emergency_chain_ready.load(.seq_cst)) {
                    const chained = emergency_chain;
                    if (chained.len > 0) {
                        writeOnce(1, chained);
                        if (chained[chained.len - 1] != '\n') writeOnce(1, "\n");
                    }
                }
                writeWatchdogLine(line_fd);
            }
        }
    }
    linux.exit_group(if (emergency_strict) strict_failure_exit else 0);
}

/// One `write(2)` with `O_NONBLOCK` set for the call and restored after it.
/// `EAGAIN` drops the bytes. The flags live on the open file description, so
/// the window is only this write; the process then calls `exit_group`.
fn writeOnce(fd: sys.fd_t, bytes: []const u8) void {
    if (bytes.len == 0) return;
    const got = linux.fcntl(fd, linux.F.GETFL, 0);
    if (linux.errno(got) != .SUCCESS) return;
    const old: u32 = @truncate(got);
    const nonblock: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    if (linux.errno(linux.fcntl(fd, linux.F.SETFL, @as(usize, old | nonblock))) != .SUCCESS) return;
    _ = linux.write(fd, bytes.ptr, bytes.len);
    _ = linux.fcntl(fd, linux.F.SETFL, @as(usize, old));
}

fn writeWatchdogLine(fd: sys.fd_t) void {
    var buf: [2048]u8 = undefined;
    const line = formatEmergencyLine(&buf, watchdog_class, watchdog_text);
    if (emergency_shell) {
        writeOnce(fd, line);
        writeOnce(fd, "\n");
    } else if (emergency_announce) {
        writeOnce(fd, "print ");
        writeOnce(fd, line);
        writeOnce(fd, "\n");
    }
}

/// Whether `poll` reports `POLLOUT`. An error or a short readiness is not
/// readiness: the watchdog must not start a write that can block.
fn writableNow(fd: sys.fd_t) bool {
    var fds = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.OUT, .revents = 0 }};
    const rc = linux.poll(&fds, 1, 0);
    if (linux.errno(rc) != .SUCCESS or rc == 0) return false;
    return (fds[0].revents & @as(i16, linux.POLL.OUT)) != 0;
}

/// Start the watchdog thread, to end the run `watchdog_grace_ms` after
/// `deadline_ms`. A thread starts with the signal mask of the one that made
/// it, so the signals sent to the process are blocked around the spawn: a
/// SIGTERM or SIGINT then interrupts the main thread's wait and runs its
/// handler there. The signals of a crash stay open, for `onCrash`. Without
/// a thread the run goes on as it would without a watchdog.
fn startWatchdog(deadline_ms: i64) void {
    setWatchdogDeadline(deadline_ms);
    var all = linux.sigfillset();
    for ([_]linux.SIG{ .SEGV, .BUS, .ILL, .FPE }) |s| linux.sigdelset(&all, s);
    var before: linux.sigset_t = undefined;
    _ = linux.sigprocmask(linux.SIG.BLOCK, &all, &before);
    defer _ = linux.sigprocmask(linux.SIG.SETMASK, &before, null);
    const thread = std.Thread.spawn(.{ .stack_size = 256 * 1024 }, watchdogMain, .{}) catch return;
    thread.detach();
}

/// Move the watchdog to `watchdog_grace_ms` after `deadline_ms`.
fn setWatchdogDeadline(deadline_ms: i64) void {
    watchdog_deadline_ms.store(deadline_ms +| watchdog_grace_ms, .seq_cst);
}

/// Python's main on an uncaught exception: stop any command the decision
/// started, write the chained output, then the skip line, and exit 0 (or
/// the strict status).
fn emergencyExit(kind: []const u8, detail: []const u8) noreturn {
    if (emergency_gate) linux.exit_group(emergency_gate_status);
    ownOutput();
    guard.stopChild();
    if (emergency_json) {
        emergencyWriteJson(kind);
    } else {
        if (emergency_chain.len > 0) writeStdout(emergency_chain, "");
        emergencyWrite(kind, detail);
    }
    linux.exit_group(if (emergency_strict) strict_failure_exit else 0);
}

/// The skip line of a chained prolog that is still running at the time
/// limit, named as Python's subprocess names a command that ran out of time.
const chain_timeout_class = "TimeoutExpired";
const chain_timeout_text = "the chained prolog exceeded the time limit";

/// An OSError from running the chained prolog reaches Python's main, which
/// prints the failed decision when --json is on the command line, with the
/// exception class as the cause and its text as the message, and the skip
/// line otherwise.
fn chainFailure(arena: Allocator, env: envmap.Map, kind: []const u8, detail: []const u8) noreturn {
    if (!emergency_json) emergencyExit(kind, detail);
    const failed = guard.failureOutcome(arena, env.get("EESSI_SOFTWARE_SUBDIR") orelse "", kind, detail, null);
    const code: u8 = if (emergency_strict) strict_failure_exit else 0;
    ownOutput();
    jsonout.emit(arena, failed, env, false, emergency_strict, emergency_json_shell, code);
    linux.exit_group(code);
}

/// A failed `fsx.absPath`: out of memory, or the working directory that a
/// relative path needs cannot be read, as `os.getcwd` raises it. A removed
/// working directory is a FileNotFoundError, and the skip line carries its
/// text.
pub fn absPathFailure(err: (sys.Error || Allocator.Error)) noreturn {
    switch (err) {
        error.OutOfMemory => oom(),
        else => |e| emergencyExit(
            if (e == error.NotFound) "FileNotFoundError" else "OSError",
            sys.describe(e),
        ),
    }
}

/// Out of memory, as a MemoryError reaching Python's main.
pub fn oom() noreturn {
    emergencyExit("MemoryError", "out of memory");
}

/// A panic is an uncaught exception to the Python guard: the skip line
/// "eessi-arch-guard: skipped, panic: MESSAGE", then exit 0, or 78 with
/// --strict, so the task still starts.
pub const panic = std.debug.FullPanic(struct {
    fn f(msg: []const u8, _: ?usize) noreturn {
        emergencyExit("panic", msg);
    }
}.f);

fn onCrash(sig: linux.SIG) callconv(.c) void {
    emergencyExit("signal", switch (sig) {
        .SEGV => "SIGSEGV",
        .BUS => "SIGBUS",
        .ILL => "SIGILL",
        .FPE => "SIGFPE",
        else => "signal",
    });
}

fn onInterrupt(_: linux.SIG) callconv(.c) void {
    emergencyExit("KeyboardInterrupt", "");
}

/// SIGTERM during `--compare-config` writes nothing and exits 2, as SIGINT
/// does. Each evaluation puts its own SIGTERM action in place and restores
/// this one when it returns.
fn onCompareTerm(_: linux.SIG) callconv(.c) void {
    emergencyExit("SIGTERM", "");
}

/// The stack the crash handlers run on: a SIGSEGV from a stack overflow
/// has no stack left to run a handler on the thread's own.
var crash_stack: [64 * 1024]u8 align(16) = undefined;

fn installCrashHandlers() void {
    const alt: linux.stack_t = .{ .sp = &crash_stack, .flags = 0, .size = crash_stack.len };
    const on_stack = linux.errno(linux.sigaltstack(&alt, null)) == .SUCCESS;
    var act: linux.Sigaction = .{ .handler = .{ .handler = onCrash }, .mask = linux.sigemptyset(), .flags = if (on_stack) linux.SA.ONSTACK else 0 };
    for ([_]linux.SIG{ .SEGV, .BUS, .ILL, .FPE }) |s| _ = linux.sigaction(s, &act, null);
    var int_act: linux.Sigaction = .{ .handler = .{ .handler = onInterrupt }, .mask = linux.sigemptyset(), .flags = if (on_stack) linux.SA.ONSTACK else 0 };
    _ = linux.sigaction(.INT, &int_act, null);
    // A closed stdout must not kill the prolog: writes fail instead.
    var ign: linux.Sigaction = .{ .handler = .{ .handler = linux.SIG.IGN }, .mask = linux.sigemptyset(), .flags = 0 };
    _ = linux.sigaction(.PIPE, &ign, null);
}

// ---- arguments ---------------------------------------------------------

/// Flags `parseArgs` records.
pub const Args = struct {
    shell: bool = false,
    restore: bool = false,
    help: bool = false,
    version: bool = false,
    strict: bool = false,
    dry_run: bool = false,
    explain: bool = false,
    json: bool = false,
    chain: ?[]const u8 = null,
    timeout: ?[]const u8 = null,
    syslog: ?[]const u8 = null,
    check_submit: bool = false,
    partition: ?[]const u8 = null,
    constraint: ?[]const u8 = null,
    eb_stack: ?[]const u8 = null,
    target: ?[]const u8 = null,
    check_mount: bool = false,
    check_revision: bool = false,
    repo: ?[]const u8 = null,
    site: ?[]const u8 = null,
    eessi: ?[]const u8 = null,
    modulepath: ?[]const u8 = null,
    mountinfo: ?[]const u8 = null,
    require_input: bool = false,
    stat: ?[]const u8 = null,
    min: ?[]const u8 = null,
    compare_config: ?[]const u8 = null,
    check_config: ?[]const u8 = null,
};

const cli_spec: argparse.CommandSpec = .{
    .prog = tool,
    .usage = "",
    .help = help_text,
    .version = version_text,
    .policy = .prolog_lenient,
    .options = &.{
        .{ .name = "shell" },
        .{ .name = "strict" },
        .{ .name = "dry-run" },
        .{ .name = "explain" },
        .{ .name = "restore" },
        .{ .name = "json" },
        .{ .name = "chain", .kind = .optional_value },
        .{ .name = "timeout", .kind = .optional_value },
        .{ .name = "syslog", .kind = .optional_value },
        .{ .name = "check-submit" },
        .{ .name = "partition", .kind = .optional_value },
        .{ .name = "constraint", .kind = .optional_value },
        .{ .name = "eb-stack", .kind = .optional_value },
        .{ .name = "target", .kind = .optional_value },
        .{ .name = "check-mount" },
        .{ .name = "check-revision" },
        .{ .name = "repo", .kind = .optional_value },
        .{ .name = "site", .kind = .optional_value },
        .{ .name = "eessi", .kind = .optional_value },
        .{ .name = "modulepath", .kind = .optional_value },
        .{ .name = "mountinfo", .kind = .optional_value },
        .{ .name = "require-input" },
        .{ .name = "stat", .kind = .optional_value },
        .{ .name = "min", .kind = .optional_value },
        .{ .name = "compare-config", .kind = .optional_value },
        .{ .name = "check-config", .kind = .optional_value },
    },
};

/// parse_args: documented flags only; anything else is skipped.
pub fn parseArgs(gpa: Allocator, argv: []const []const u8) Allocator.Error!Args {
    var outcome = try argparse.parse(gpa, &cli_spec, argv);
    defer outcome.deinit(gpa);
    const p = switch (outcome) {
        .ok => |parsed| parsed,
        .action_done, .usage_error => unreachable,
    };
    return .{
        .shell = p.seen("shell"),
        .restore = p.seen("restore"),
        .help = p.help_requested,
        .version = p.version_requested,
        .strict = p.seen("strict"),
        .dry_run = p.seen("dry-run"),
        .explain = p.seen("explain"),
        .json = p.seen("json"),
        .chain = p.value("chain"),
        .timeout = p.value("timeout"),
        .syslog = p.value("syslog"),
        .check_submit = p.seen("check-submit"),
        .partition = p.value("partition"),
        .constraint = p.value("constraint"),
        .eb_stack = p.value("eb-stack"),
        .target = p.value("target"),
        .check_mount = p.seen("check-mount"),
        .check_revision = p.seen("check-revision"),
        .repo = p.value("repo"),
        .site = p.value("site"),
        .eessi = p.value("eessi"),
        .modulepath = p.value("modulepath"),
        .mountinfo = p.value("mountinfo"),
        .require_input = p.seen("require-input"),
        .stat = p.value("stat"),
        .min = p.value("min"),
        .compare_config = p.value("compare-config"),
        .check_config = p.value("check-config"),
    };
}

fn contains(argv: []const []const u8, word: []const u8) bool {
    for (argv) |a| if (std.mem.eql(u8, a, word)) return true;
    return false;
}

fn hasOption(argv: []const []const u8, word: []const u8) bool {
    for (argv) |a| {
        if (std.mem.eql(u8, a, word)) return true;
        if (a.len > word.len and a[word.len] == '=' and std.mem.startsWith(u8, a, word)) return true;
    }
    return false;
}

/// True when `--check-config` is the mode that runs.
/// Help, version, restore, check-mount, check-revision, explain,
/// check-submit and compare-config are earlier, and each one leaves this
/// check unused.
fn checkConfigSelected(argv: []const []const u8) bool {
    if (!hasOption(argv, "--check-config")) return false;
    if (contains(argv, "-h") or contains(argv, "--help") or contains(argv, "--version")) return false;
    if (contains(argv, "--restore") or contains(argv, "--check-mount") or contains(argv, "--check-revision")) return false;
    if (contains(argv, "--explain") or contains(argv, "--check-submit")) return false;
    if (hasOption(argv, "--compare-config")) return false;
    return true;
}

/// float() skips ASCII whitespace and whitespace outside ASCII, but not the
/// separators U+001C to U+001F that str.strip() removes, so one of them
/// beside the number makes the text invalid.
fn hasSeparatorControl(s: []const u8) bool {
    return std.mem.findAny(u8, s, "\x1c\x1d\x1e\x1f") != null;
}

/// float(text) as Python parses it: surrounding whitespace, a sign, digits
/// of any script with single underscores between them, a fraction, an
/// exponent, or inf/infinity/nan in any case.
fn pyFloat(arena: Allocator, input: []const u8) ?f64 {
    const raw = text.decimalToAscii(arena, input) catch return null;
    const s = text.pyStrip(raw);
    if (s.len == 0) return null;
    const lead = @intFromPtr(s.ptr) - @intFromPtr(raw.ptr);
    if (hasSeparatorControl(raw[0..lead]) or hasSeparatorControl(raw[lead + s.len ..])) return null;
    var body = s;
    var neg = false;
    if (body[0] == '+' or body[0] == '-') {
        neg = body[0] == '-';
        body = body[1..];
    }
    if (std.ascii.eqlIgnoreCase(body, "inf") or std.ascii.eqlIgnoreCase(body, "infinity"))
        return if (neg) -std.math.inf(f64) else std.math.inf(f64);
    if (std.ascii.eqlIgnoreCase(body, "nan")) return std.math.nan(f64);
    var clean: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var digits_before = false;
    var digits_after = false;
    var seen_digit_in_run = false;
    while (i < body.len and (std.ascii.isDigit(body[i]) or body[i] == '_')) : (i += 1) {
        if (body[i] == '_') {
            if (!seen_digit_in_run or i + 1 >= body.len or !std.ascii.isDigit(body[i + 1])) return null;
            continue;
        }
        seen_digit_in_run = true;
        digits_before = true;
        clean.append(arena, body[i]) catch return null;
    }
    if (i < body.len and body[i] == '.') {
        clean.append(arena, '.') catch return null;
        i += 1;
        seen_digit_in_run = false;
        while (i < body.len and (std.ascii.isDigit(body[i]) or body[i] == '_')) : (i += 1) {
            if (body[i] == '_') {
                if (!seen_digit_in_run or i + 1 >= body.len or !std.ascii.isDigit(body[i + 1])) return null;
                continue;
            }
            seen_digit_in_run = true;
            digits_after = true;
            clean.append(arena, body[i]) catch return null;
        }
    }
    if (!digits_before and !digits_after) return null;
    if (i < body.len and (body[i] == 'e' or body[i] == 'E')) {
        clean.append(arena, 'e') catch return null;
        i += 1;
        if (i < body.len and (body[i] == '+' or body[i] == '-')) {
            clean.append(arena, body[i]) catch return null;
            i += 1;
        }
        seen_digit_in_run = false;
        var exp_digits = false;
        while (i < body.len and (std.ascii.isDigit(body[i]) or body[i] == '_')) : (i += 1) {
            if (body[i] == '_') {
                if (!seen_digit_in_run or i + 1 >= body.len or !std.ascii.isDigit(body[i + 1])) return null;
                continue;
            }
            seen_digit_in_run = true;
            exp_digits = true;
            clean.append(arena, body[i]) catch return null;
        }
        if (!exp_digits) return null;
    }
    if (i != body.len) return null;
    if (clean.items[0] == '.') clean.insert(arena, 0, '0') catch return null;
    const v = std.fmt.parseFloat(f64, clean.items) catch return null;
    return if (neg) -v else v;
}

/// parse_timeout: a positive number of seconds at most TIMEOUT_MAX.
pub fn parseTimeout(arena: Allocator, s: []const u8) ?f64 {
    const v = pyFloat(arena, s) orelse return null;
    if (std.math.isNan(v) or v <= 0 or v > timeout_max) return null;
    return v;
}

// ---- the site configuration --------------------------------------------

/// Flat keys of the site configuration file.
pub const Settings = std.StringArrayHashMapUnmanaged([]const u8);

/// One variable an `[[env]]` rule sets.
pub const EnvSet = struct {
    name: []const u8,
    value: []const u8,
};

/// One `[[env]]` rule: a CPU target, an accelerator target, and the variables it sets or unsets.
pub const EnvRule = struct {
    target: ?[]const u8 = null,
    accel: ?[]const u8 = null,
    sets: []const EnvSet = &.{},
    unsets: []const []const u8 = &.{},
};

const Config = struct {
    path: ?[]const u8 = null,
    settings: ?Settings = null,
    env_rules: []const EnvRule = &.{},
    warning: ?[]const u8 = null,
};

fn pyStripBytes(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
}

fn unquoteConfigValue(v: []const u8) []const u8 {
    if (v.len >= 2 and ((v[0] == '"' and v[v.len - 1] == '"') or (v[0] == '\'' and v[v.len - 1] == '\''))) {
        return v[1 .. v.len - 1];
    }
    return v;
}

/// Match `value` against `pattern` where `*` matches any byte sequence and `?`
/// matches any single byte.
pub fn globMatch(pattern: []const u8, value: []const u8) bool {
    var pi: usize = 0;
    var vi: usize = 0;
    var star_pi: ?usize = null;
    var star_vi: usize = 0;
    while (vi < value.len) {
        if (pi < pattern.len and (pattern[pi] == '?' or pattern[pi] == value[vi])) {
            pi += 1;
            vi += 1;
        } else if (pi < pattern.len and pattern[pi] == '*') {
            star_pi = pi;
            pi += 1;
            star_vi = vi;
        } else if (star_pi) |sp| {
            pi = sp + 1;
            star_vi += 1;
            vi = star_vi;
        } else {
            return false;
        }
    }
    while (pi < pattern.len and pattern[pi] == '*') pi += 1;
    return pi == pattern.len;
}

/// parse_config_bytes: top-level KEY = VALUE lines; '#' comments; a key that
/// is not UTF-8 is skipped; a value that is not UTF-8 is kept as its bytes
/// and named in the returned list. Stops flat-key collection at section
/// headers (such as `[[env]]`), which are read by `parseEnvRules`.
pub fn parseConfigBytes(arena: Allocator, blob: []const u8, bad: *std.ArrayList([]const u8)) Allocator.Error!Settings {
    var settings: Settings = .empty;
    var i: usize = 0;
    while (i < blob.len) {
        var j = i;
        while (j < blob.len and blob[j] != '\n' and blob[j] != '\r') j += 1;
        const raw = blob[i..j];
        // bytes.splitlines: \r\n, \r and \n each end a line.
        i = if (j + 1 < blob.len and blob[j] == '\r' and blob[j + 1] == '\n') j + 2 else j + 1;
        const line = pyStripBytes(raw);
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') break;
        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        const key = pyStripBytes(line[0..eq]);
        const value = pyStripBytes(line[eq + 1 ..]);
        if (!std.unicode.utf8ValidateSlice(key) or key.len == 0) continue;
        if (!std.unicode.utf8ValidateSlice(value)) try bad.append(arena, key);
        try settings.put(arena, key, value);
    }
    return settings;
}

/// Parse optional hardware-keyed `[[env]]` blocks from site config bytes.
/// Each block supports:
///   target = <glob>         (matches EESSI_SOFTWARE_SUBDIR)
///   accel = <glob>          (matches EESSI_ACCEL_SUBDIR, or "none")
///   set.<VAR> = <value>     (sets VAR when matched)
///   unset = VAR1, VAR2      (unsets listed VARs when matched)
///   unset.<VAR> = true      (unsets VAR when matched)
pub fn parseEnvRules(arena: Allocator, blob: []const u8) Allocator.Error![]const EnvRule {
    var rules: std.ArrayList(EnvRule) = .empty;
    var in_env = false;
    var cur_target: ?[]const u8 = null;
    var cur_accel: ?[]const u8 = null;
    var cur_sets: std.ArrayList(EnvSet) = .empty;
    var cur_unsets: std.ArrayList([]const u8) = .empty;

    var i: usize = 0;
    while (i < blob.len) {
        var j = i;
        while (j < blob.len and blob[j] != '\n' and blob[j] != '\r') j += 1;
        const raw = blob[i..j];
        i = if (j + 1 < blob.len and blob[j] == '\r' and blob[j + 1] == '\n') j + 2 else j + 1;
        const line = pyStripBytes(raw);
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            if (in_env and (cur_sets.items.len > 0 or cur_unsets.items.len > 0)) {
                try rules.append(arena, .{
                    .target = cur_target,
                    .accel = cur_accel,
                    .sets = try cur_sets.toOwnedSlice(arena),
                    .unsets = try cur_unsets.toOwnedSlice(arena),
                });
            }
            cur_target = null;
            cur_accel = null;
            cur_sets = .empty;
            cur_unsets = .empty;
            in_env = std.mem.eql(u8, line, "[[env]]");
            continue;
        }
        if (!in_env) continue;
        const eq = std.mem.findScalar(u8, line, '=') orelse continue;
        const key = pyStripBytes(line[0..eq]);
        const val = unquoteConfigValue(pyStripBytes(line[eq + 1 ..]));
        if (!std.unicode.utf8ValidateSlice(key) or key.len == 0) continue;
        if (std.mem.eql(u8, key, "target")) {
            cur_target = val;
        } else if (std.mem.eql(u8, key, "accel")) {
            cur_accel = val;
        } else if (std.mem.startsWith(u8, key, "set.")) {
            const name = key["set.".len..];
            if (name.len > 0) try cur_sets.append(arena, .{ .name = name, .value = val });
        } else if (std.mem.eql(u8, key, "unset")) {
            var parts = std.mem.splitScalar(u8, val, ',');
            while (parts.next()) |part| {
                const name = unquoteConfigValue(pyStripBytes(part));
                if (name.len > 0) try cur_unsets.append(arena, name);
            }
        } else if (std.mem.startsWith(u8, key, "unset.")) {
            const name = key["unset.".len..];
            if (name.len > 0 and (std.mem.eql(u8, val, "true") or std.mem.eql(u8, val, "1") or std.mem.eql(u8, val, "yes"))) {
                try cur_unsets.append(arena, name);
            }
        }
    }
    if (in_env and (cur_sets.items.len > 0 or cur_unsets.items.len > 0)) {
        try rules.append(arena, .{
            .target = cur_target,
            .accel = cur_accel,
            .sets = try cur_sets.toOwnedSlice(arena),
            .unsets = try cur_unsets.toOwnedSlice(arena),
        });
    }
    return rules.toOwnedSlice(arena);
}

/// Apply hardware-keyed `[[env]]` site config rules to a successful `.reloaded`
/// or `.noop` guard outcome. Rules are applied in config order and validate
/// variable names and values against the guard's emission safety rules.
/// When `bound_prolog` is set, a set or unset whose prolog line is longer than `text.prolog_line_max` bytes, newline included, is skipped.
/// Slurm 17.11 reads that many bytes of a TaskProlog line.
/// A line of that length is kept.
pub fn applyEnvRules(arena: Allocator, rules: []const EnvRule, outcome: *guard.Outcome, env: envmap.Map, shell: bool, bound_prolog: bool) Allocator.Error!void {
    if (rules.len == 0) return;
    if (outcome.kind != .reloaded and outcome.kind != .noop) return;

    const cpu_target: []const u8 = blk: {
        if (outcome.changes.get("EESSI_SOFTWARE_SUBDIR")) |changed| break :blk changed orelse "";
        break :blk env.get("EESSI_SOFTWARE_SUBDIR") orelse "";
    };
    const accel_target: []const u8 = blk: {
        if (outcome.changes.get("EESSI_ACCEL_SUBDIR")) |changed| break :blk changed orelse "";
        break :blk env.get("EESSI_ACCEL_SUBDIR") orelse "";
    };

    for (rules) |rule| {
        if (rule.target) |pat| {
            if (cpu_target.len == 0 or !globMatch(pat, cpu_target)) continue;
        }
        if (rule.accel) |pat| {
            if (std.mem.eql(u8, pat, "none")) {
                if (accel_target.len != 0) continue;
            } else if (accel_target.len == 0 or !globMatch(pat, accel_target)) {
                continue;
            }
        }
        for (rule.unsets) |name| {
            if (!text.envName(name) or text.neverTouch(name)) continue;
            if (bound_prolog and !text.prologUnsetFits(name)) continue;
            if (outcome.changes.contains(name) or env.contains(name)) {
                try outcome.changes.put(arena, name, null);
            }
        }
        for (rule.sets) |item| {
            if (!text.envName(item.name) or text.neverTouch(item.name)) continue;
            if (!text.valueEmitOk(item.value, shell)) continue;
            if (bound_prolog and !text.prologExportFits(item.name, item.value)) continue;
            if (outcome.changes.get(item.name)) |existing| {
                if (existing != null and std.mem.eql(u8, existing.?, item.value)) continue;
                try outcome.changes.put(arena, item.name, item.value);
            } else if (env.get(item.name)) |cur| {
                if (std.mem.eql(u8, cur, item.value)) continue;
                try outcome.changes.put(arena, item.name, item.value);
            } else {
                try outcome.changes.put(arena, item.name, item.value);
            }
        }
    }
}

fn osErrorText(arena: Allocator, e: linux.E, path: []const u8) []const u8 {
    return common.pytext.osErrorErrno(arena, e, path) catch (sys.errnoText(e) orelse "error");
}

fn lstatRaw(path: []const u8, x: *linux.Statx) linux.E {
    var zb: [sys.path_max:0]u8 = undefined;
    const z = sys.z(&zb, path) catch return .NAMETOOLONG;
    const mask: linux.STATX = .{ .TYPE = true, .MODE = true, .UID = true };
    const flags = linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT | linux.AT.STATX_DONT_SYNC;
    return linux.errno(linux.statx(linux.AT.FDCWD, z.ptr, flags, mask, x));
}

/// _config_untrusted: the reason a config path is not trusted, or null.
pub fn configUntrusted(arena: Allocator, path: []const u8) ?[]const u8 {
    var x: linux.Statx = undefined;
    const e = lstatRaw(path, &x);
    if (e != .SUCCESS) return arena.print("{s} ({s})", .{ path, osErrorText(arena, e, path) }) catch path;
    if (!x.mask.TYPE or !x.mask.MODE or !x.mask.UID)
        return arena.print("{s} (incomplete stat)", .{path}) catch path;
    const fmt_bits = @as(u32, x.mode) & fsx.S.IFMT;
    if (fmt_bits == fsx.S.IFLNK) return arena.print("{s} is a symlink and is ignored", .{path}) catch path;
    if (fmt_bits != fsx.S.IFREG) return arena.print("{s} is not a regular file and is ignored", .{path}) catch path;
    if (x.uid != 0) return arena.print("{s} is not owned by root and is ignored", .{path}) catch path;
    if (x.mode & 0o022 != 0) return arena.print("{s} is writable by group or others and is ignored", .{path}) catch path;
    return null;
}

fn exists(path: []const u8) bool {
    _ = fsx.statAtFlags(fsx.cwd, path, linux.AT.SYMLINK_NOFOLLOW | linux.AT.NO_AUTOMOUNT | linux.AT.STATX_DONT_SYNC, fsx.type_statx_mask) catch return false;
    return true;
}

fn configReadWarning(arena: Allocator, path: []const u8, err: anyerror) ?[]const u8 {
    if (sys.asError(err)) |se| {
        const detail = common.pytext.osError(arena, se, path) catch return null;
        return arena.print("eessi-arch-guard: config ignored: {s}", .{detail}) catch null;
    }
    return arena.print("eessi-arch-guard: config ignored: {s}: {t}", .{ path, err }) catch null;
}

/// Whether an open config file is still one to trust: owned by root and not
/// writable by group or others. It is asked of the open descriptor, after the
/// path passed `configUntrusted`, so a swap in between is caught.
pub fn configDescriptorTrusted(uid: u32, mode: u32) bool {
    return uid == 0 and mode & 0o022 == 0;
}

/// The config at `path`, read through a descriptor opened without following a
/// link and checked again there. `siteConfig` calls it once `configUntrusted`
/// accepted the path.
pub fn readConfigFile(arena: Allocator, path: []const u8) Config {
    const f = fsx.openRegularNoAtime(fsx.cwd, path, false) catch |err|
        return .{ .path = path, .warning = configReadWarning(arena, path, err) };
    defer sys.close(f.fd);
    if (!configDescriptorTrusted(f.stat.uid, f.stat.mode))
        return .{ .path = path, .warning = arena.print("eessi-arch-guard: config ignored: {s} changed while it was read", .{path}) catch null };
    const blob = fsx.readAll(arena, f.fd, 1 << 20) catch |err|
        return .{ .path = path, .warning = configReadWarning(arena, path, err) };
    var bad: std.ArrayList([]const u8) = .empty;
    const settings = parseConfigBytes(arena, blob, &bad) catch return .{ .path = path };
    const env_rules = parseEnvRules(arena, blob) catch &.{};
    if (bad.items.len > 0) {
        const shown = std.mem.join(arena, " ", bad.items) catch "";
        return .{ .path = path, .settings = settings, .env_rules = env_rules, .warning = arena.print("eessi-arch-guard: config value kept with its original bytes: {s}", .{shown}) catch null };
    }
    return .{ .path = path, .settings = settings, .env_rules = env_rules };
}

/// site_config: /etc/eessi-arch-guard.conf, else the file beside the
/// program as it was invoked; the first that exists decides.
fn siteConfig(arena: Allocator, invoked: []const u8) Config {
    const beside = configBeside(arena, invoked) catch |err| absPathFailure(err);
    for ([_][]const u8{ "/etc/" ++ config_name, beside }) |path| {
        if (!exists(path)) continue;
        if (configUntrusted(arena, path)) |reason|
            return .{ .path = path, .warning = arena.print("eessi-arch-guard: config ignored: {s}", .{reason}) catch null };
        return readConfigFile(arena, path);
    }
    return .{};
}

fn chainPathOk(path: []const u8) bool {
    if (path.len == 0 or path[0] != '/' or text.hasLineBreakOrNul(path)) return false;
    return guard.lmodInvocable(path);
}

/// The time limit in seconds.
/// `--timeout` replaces the configuration file, and a value that is not a positive number at most `timeout_max` keeps the earlier limit.
pub fn resolveTimeout(arena: Allocator, cli_text: ?[]const u8, settings: ?Settings) struct { value: f64, warning: ?[]const u8 } {
    var chosen = default_timeout;
    var warnings: std.ArrayList([]const u8) = .empty;
    if (settings) |s| if (s.get("timeout")) |t| {
        if (parseTimeout(arena, t)) |v| chosen = v else warnings.append(arena, "eessi-arch-guard: config timeout is not a positive number of seconds at most " ++ timeout_max_text) catch oom();
    };
    if (cli_text) |t| {
        if (parseTimeout(arena, t)) |v| chosen = v else warnings.append(arena, "eessi-arch-guard: --timeout is not a positive number of seconds at most " ++ timeout_max_text) catch oom();
    }
    if (warnings.items.len == 0) return .{ .value = chosen, .warning = null };
    return .{ .value = chosen, .warning = std.mem.join(arena, " ", warnings.items) catch null };
}

fn writeMessage(arena: Allocator, fd: sys.fd_t, msg: []const u8) void {
    const b = text.messageBytes(arena, msg) catch return;
    cli.put(fd, b);
    cli.put(fd, "\n");
}

fn writeStdout(chain_out: []const u8, body: []const u8) void {
    ownOutput();
    emergency_chain = "";
    if (chain_out.len > 0) {
        cli.put(1, chain_out);
        if (chain_out[chain_out.len - 1] != '\n') cli.put(1, "\n");
    }
    cli.put(1, body);
}

/// The path this program was started by, for the config beside it: the
/// path execve was given, which the kernel passes as AT_EXECFN and gives a
/// script's interpreter, where the Python guard's __file__ comes from. A
/// PATH search makes it the link the search found, wherever that points.
/// Without AT_EXECFN, argv[0] when it names a path, else /proc/self/exe.
fn invokedPath(arena: Allocator, argv0: []const u8) []const u8 {
    const execfn = linux.getauxval(std.elf.AT.EXECFN);
    if (execfn != 0) return std.mem.span(@as([*:0]const u8, @ptrFromInt(execfn)));
    if (std.mem.findScalar(u8, argv0, '/') != null) return argv0;
    return selfExe(arena);
}

const config_name = "eessi-arch-guard.conf";

/// site_config's second candidate, os.path.join(os.path.dirname(
/// os.path.abspath(invoked)), "eessi-arch-guard.conf").
fn configBeside(gpa: Allocator, invoked: []const u8) (sys.Error || Allocator.Error)![]u8 {
    const abs = try fsx.absPath(gpa, invoked);
    defer gpa.free(abs);
    const cut = std.mem.findScalarLast(u8, abs, '/') orelse return gpa.dupe(u8, config_name);
    var head: []const u8 = abs[0 .. cut + 1];
    if (std.mem.findNone(u8, head, "/") != null) head = std.mem.trimEnd(u8, head, "/");
    return std.mem.concat(gpa, u8, &.{ head, if (std.mem.endsWith(u8, head, "/")) "" else "/", config_name });
}

fn selfExe(arena: Allocator) []const u8 {
    var buf: [sys.path_max]u8 = undefined;
    const n = sys.call(linux.readlinkat, .{ linux.AT.FDCWD, "/proc/self/exe", &buf, buf.len }) catch return "/proc/self/exe";
    return arena.dupe(u8, buf[0..n]) catch "/proc/self/exe";
}

const DryRunReport = struct {
    mode: []const u8,
    strict: bool,
    announce: bool,
    config_path: ?[]const u8,
    config_status: []const u8,
    config_warning: ?[]const u8,
    chain_path: ?[]const u8,
    chain_source: []const u8,
    chain_status: []const u8,
    timeout: f64,
    syslog_text: ?[]const u8,
    syslog_all: bool,
    syslog_pen: []const u8,
    job_id: []const u8,
    step_id: []const u8,
    local_id: ?[]const u8,
    cache_path: ?[]const u8,
    cache_hit: bool,
    cached_kind: ?guard.Kind,
    decision: guard.DryRunDecision,
    exit_code: u8,
};

fn formatTimeoutText(arena: Allocator, t: f64) Allocator.Error![]const u8 {
    if (!std.math.isNan(t) and !std.math.isInf(t) and @floor(t) == t and t >= 0.0 and t <= 2147483647.0) {
        return arena.print("{d}", .{@as(i64, @intFromFloat(t))});
    }
    return json.dumps(arena, .{ .float = t }, 0, false);
}

fn nonEmptySlice(s: []const u8) ?[]const u8 {
    return if (s.len > 0) s else null;
}

fn dryRunCause(d: guard.DryRunDecision) ?[]const u8 {
    if (d.kind == .skip) return jsonout.skipCause(d.detail);
    if (d.kind == .failed and d.marker.len > 0) {
        if (std.mem.find(u8, d.marker, "->")) |at| return d.marker[at + 2 ..];
    }
    return null;
}

fn dryRunJsonDoc(arena: Allocator, r: DryRunReport) Allocator.Error!Py {
    const d = r.decision;
    const decision_str = @tagName(d.kind);

    var config: std.ArrayList(Py.Entry) = .empty;
    try config.append(arena, .{ .key = "path", .value = Py.opt(r.config_path) });
    try config.append(arena, .{ .key = "status", .value = Py.s(r.config_status) });
    try config.append(arena, .{ .key = "warning", .value = Py.opt(r.config_warning) });

    var chain: std.ArrayList(Py.Entry) = .empty;
    try chain.append(arena, .{ .key = "path", .value = Py.opt(r.chain_path) });
    try chain.append(arena, .{ .key = "source", .value = Py.s(r.chain_source) });
    try chain.append(arena, .{ .key = "status", .value = Py.s(r.chain_status) });

    var syslog_e: std.ArrayList(Py.Entry) = .empty;
    try syslog_e.append(arena, .{ .key = "target", .value = Py.opt(r.syslog_text) });
    try syslog_e.append(arena, .{ .key = "all", .value = .{ .bool = r.syslog_all } });
    try syslog_e.append(arena, .{ .key = "pen", .value = Py.s(r.syslog_pen) });

    var job: std.ArrayList(Py.Entry) = .empty;
    try job.append(arena, .{ .key = "id", .value = Py.opt(nonEmptySlice(r.job_id)) });
    try job.append(arena, .{
        .key = "step",
        .value = Py.opt(if (r.job_id.len > 0) r.step_id else null),
    });
    try job.append(arena, .{ .key = "localid", .value = Py.opt(r.local_id) });

    var cache: std.ArrayList(Py.Entry) = .empty;
    try cache.append(arena, .{ .key = "path", .value = Py.opt(r.cache_path) });
    try cache.append(arena, .{ .key = "hit", .value = .{ .bool = r.cache_hit } });
    try cache.append(arena, .{
        .key = "cached_kind",
        .value = Py.opt(if (r.cached_kind) |k| @tagName(k) else null),
    });

    var modules_list: std.ArrayList(Py) = .empty;
    for (d.modules) |m| try modules_list.append(arena, Py.s(m));

    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "announce", .value = .{ .bool = r.announce } });
    try top.append(arena, .{ .key = "cache", .value = .{ .dict = cache.items } });
    try top.append(arena, .{ .key = "cached", .value = .{ .bool = r.cache_hit } });
    try top.append(arena, .{ .key = "cause", .value = Py.opt(dryRunCause(d)) });
    try top.append(arena, .{ .key = "chain", .value = .{ .dict = chain.items } });
    try top.append(arena, .{ .key = "compare_accel", .value = .{ .bool = d.compare_accel } });
    try top.append(arena, .{ .key = "config", .value = .{ .dict = config.items } });
    try top.append(arena, .{ .key = "decision", .value = Py.s(decision_str) });
    try top.append(arena, .{ .key = "detail", .value = Py.opt(d.detail) });
    try top.append(arena, .{ .key = "eessi", .value = Py.opt(nonEmptySlice(d.eessi)) });
    try top.append(arena, .{ .key = "exit", .value = .{ .int = r.exit_code } });
    try top.append(arena, .{ .key = "exit_semantic", .value = Py.s(jsonout.exitSemantic(r.exit_code)) });
    try top.append(arena, .{ .key = "job", .value = .{ .dict = job.items } });
    try top.append(arena, .{ .key = "kind", .value = Py.s("decision") });
    try top.append(arena, .{ .key = "marker", .value = Py.opt(nonEmptySlice(d.marker)) });
    try top.append(arena, .{ .key = "message", .value = Py.opt(d.message) });
    try top.append(arena, .{ .key = "mode", .value = Py.s(r.mode) });
    try top.append(arena, .{ .key = "modules", .value = .{ .list = modules_list.items } });
    try top.append(arena, .{ .key = "now", .value = Py.opt(nonEmptySlice(d.now_cpu)) });
    try top.append(arena, .{ .key = "now_accel", .value = Py.opt(nonEmptySlice(d.now_accel)) });
    try top.append(arena, .{ .key = "pin", .value = Py.opt(nonEmptySlice(d.pin)) });
    try top.append(arena, .{ .key = "reload_needed", .value = .{ .bool = jsonout.reloadNeeded(d.kind) } });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = jsonout.schema_version } });
    try top.append(arena, .{ .key = "shell", .value = .{ .bool = std.mem.eql(u8, r.mode, "shell") } });
    try top.append(arena, .{ .key = "strict", .value = .{ .bool = r.strict } });
    try top.append(arena, .{ .key = "syslog", .value = .{ .dict = syslog_e.items } });
    try top.append(arena, .{ .key = "timeout", .value = .{ .float = r.timeout } });
    try top.append(arena, .{ .key = "was", .value = Py.opt(nonEmptySlice(d.was_cpu)) });
    try top.append(arena, .{ .key = "was_accel", .value = Py.opt(nonEmptySlice(d.was_accel)) });
    return .{ .dict = top.items };
}

fn renderDryRunJson(arena: Allocator, r: DryRunReport) Allocator.Error![]u8 {
    const doc = try dryRunJsonDoc(arena, r);
    const pretty = try json.dumps(arena, doc, 0, true);
    const compact = try jsonline.compactJsonLine(arena, pretty);
    const line = try jsonline.pythonJsonCommas(arena, compact);
    return try std.fmt.allocPrint(arena, "{s}\n", .{line});
}

fn oneLineField(arena: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var buf: [2048]u8 = undefined;
    return arena.dupe(u8, text.formatBoundedParts(&buf, &.{s}, 500, true, std.math.maxInt(usize)));
}

fn renderDryRunText(arena: Allocator, r: DryRunReport) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    const d = r.decision;
    const config_line = if (std.mem.eql(u8, r.config_status, "none"))
        "none"
    else
        try arena.print("{s} ({s})", .{ if (r.config_path) |p| try oneLineField(arena, p) else "none", r.config_status });

    const chain_line = if (std.mem.eql(u8, r.chain_status, "none"))
        "none"
    else if (std.mem.eql(u8, r.chain_status, "skipped"))
        "none (skipped in --shell)"
    else
        try arena.print("{s} ({s}, {s})", .{
            if (r.chain_path) |p| (if (p.len > 0) try oneLineField(arena, p) else "(empty)") else "(empty)",
            r.chain_source,
            r.chain_status,
        });

    const step_line = if (r.job_id.len == 0)
        "none"
    else if (r.step_id.len > 0)
        try oneLineField(arena, r.step_id)
    else
        "(empty)";

    const localid_line = if (r.local_id) |lid|
        (if (lid.len > 0) try oneLineField(arena, lid) else "(empty)")
    else
        "unset";

    const cache_line = if (r.cache_path) |cp|
        (if (r.cache_hit)
            try arena.print("{s} (hit: {s})", .{ try oneLineField(arena, cp), if (r.cached_kind) |k| @tagName(k) else "unknown" })
        else
            try arena.print("{s} (miss)", .{try oneLineField(arena, cp)}))
    else
        "none";

    var mods_buf: std.ArrayList(u8) = .empty;
    for (d.modules, 0..) |m, idx| {
        if (idx > 0) try mods_buf.append(arena, ' ');
        try mods_buf.appendSlice(arena, try oneLineField(arena, m));
    }

    try out.print(arena, "mode: {s}\n", .{r.mode});
    try out.print(arena, "strict: {s}\n", .{if (r.strict) "true" else "false"});
    try out.print(arena, "announce: {s}\n", .{if (r.announce) "true" else "false"});
    try out.print(arena, "config: {s}\n", .{config_line});
    try out.print(arena, "chain: {s}\n", .{chain_line});
    try out.print(arena, "timeout: {s}\n", .{try formatTimeoutText(arena, r.timeout)});
    try out.print(arena, "syslog: {s}\n", .{if (r.syslog_text) |s| try oneLineField(arena, s) else "none"});
    try out.print(arena, "syslog_all: {s}\n", .{if (r.syslog_all) "true" else "false"});
    try out.print(arena, "syslog_pen: {s}\n", .{r.syslog_pen});
    try out.print(arena, "job: {s}\n", .{if (r.job_id.len > 0) try oneLineField(arena, r.job_id) else "none"});
    try out.print(arena, "step: {s}\n", .{step_line});
    try out.print(arena, "localid: {s}\n", .{localid_line});
    try out.print(arena, "cache: {s}\n", .{cache_line});
    try out.print(arena, "decision: {s}\n", .{@tagName(d.kind)});
    try out.print(arena, "was: {s}\n", .{if (d.was_cpu.len > 0) try oneLineField(arena, d.was_cpu) else "none"});
    try out.print(arena, "now: {s}\n", .{if (d.now_cpu.len > 0) try oneLineField(arena, d.now_cpu) else "none"});
    try out.print(arena, "was_accel: {s}\n", .{if (d.was_accel.len > 0) try oneLineField(arena, d.was_accel) else "none"});
    try out.print(arena, "now_accel: {s}\n", .{if (d.now_accel.len > 0) try oneLineField(arena, d.now_accel) else "none"});
    try out.print(arena, "compare_accel: {s}\n", .{if (d.compare_accel) "true" else "false"});
    try out.print(arena, "pin: {s}\n", .{if (d.pin.len > 0) try oneLineField(arena, d.pin) else "none"});
    try out.print(arena, "eessi: {s}\n", .{if (d.eessi.len > 0) try oneLineField(arena, d.eessi) else "none"});
    try out.print(arena, "modules: {s}\n", .{if (d.modules.len > 0) mods_buf.items else "none"});
    try out.print(arena, "marker: {s}\n", .{if (d.marker.len > 0) try oneLineField(arena, d.marker) else "none"});
    try out.print(arena, "detail: {s}\n", .{if (d.detail) |dt| try oneLineField(arena, dt) else "none"});
    try out.print(arena, "message: {s}\n", .{if (d.message) |msg| try oneLineField(arena, msg) else "none"});
    try out.print(arena, "exit: {d}\n", .{r.exit_code});
    return out.items;
}

fn submitSelector(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '.' and ch != '+' and ch != '-') return false;
    }
    return true;
}

/// The target `--target` names, refused next to `--partition` or `--constraint`.
fn directTarget(target: []const u8, partition: []const u8, constraint: []const u8, why: *[]const u8) ?[]const u8 {
    if (partition.len > 0 or constraint.len > 0) {
        why.* = "--target is used without --partition and --constraint";
        return null;
    }
    if (!text.safeRelSubdir(target)) {
        why.* = "--target needs one safe relative EESSI target, such as x86_64/amd/zen4";
        return null;
    }
    return target;
}

fn hasUpperAscii(s: []const u8) bool {
    for (s) |ch| {
        if (ch >= 'A' and ch <= 'Z') return true;
    }
    return false;
}

fn charCountStr(s: []const u8) isize {
    var n: isize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) i += text.nextChar(s[i..]).len;
    return n;
}

fn charPrefixLen(a: []const u8, b: []const u8) isize {
    var n: isize = 0;
    var ia: usize = 0;
    var ib: usize = 0;
    while (ia < a.len and ib < b.len) : (n += 1) {
        const ca = text.nextChar(a[ia..]);
        const cb = text.nextChar(b[ib..]);
        if (ca.cp == null and cb.cp == null) {
            if (a[ia] != b[ib]) break;
        } else if (ca.cp != cb.cp) {
            break;
        }
        ia += ca.len;
        ib += cb.len;
    }
    return n;
}

fn selectorHint(arena: Allocator, settings: Settings, prefix: []const u8, value: []const u8, kind: []const u8) []const u8 {
    var best: ?[]const u8 = null;
    var best_prefix: isize = -1;
    var best_delta: isize = -1_000_000_000;
    const value_chars = charCountStr(value);
    var it = settings.iterator();
    while (it.next()) |kv| {
        const k = kv.key_ptr.*;
        if (!std.mem.startsWith(u8, k, prefix)) continue;
        const cand = k[prefix.len..];
        const cp_len = charPrefixLen(value, cand);
        if (cp_len == 0) continue;
        const cand_chars = charCountStr(cand);
        const diff = cand_chars - value_chars;
        const length_delta = if (diff < 0) diff else -diff;
        const better = if (cp_len != best_prefix)
            cp_len > best_prefix
        else if (length_delta != best_delta)
            length_delta > best_delta
        else
            best == null or std.mem.order(u8, cand, best.?) == .gt;
        if (better) {
            best = cand;
            best_prefix = cp_len;
            best_delta = length_delta;
        }
    }
    const chosen = best orelse return "";
    return arena.print("; nearest known {s} is {s}{s}", .{ kind, prefix, chosen }) catch "";
}

/// The EESSI CPU target `submit_target.partition.NAME` selects, and `submit_target.constraint.NAME` when `--constraint` is set.
pub fn submitTarget(arena: Allocator, settings: ?Settings, partition: []const u8, constraint: []const u8, why: *[]const u8) ?[]const u8 {
    if (!submitSelector(partition)) {
        why.* = "--partition needs one safe partition name";
        return null;
    }
    if (constraint.len > 0 and !submitSelector(constraint)) {
        why.* = "--constraint needs one safe constraint name";
        return null;
    }
    const s: Settings = settings orelse .empty;
    const part_key = arena.print("submit_target.partition.{s}", .{partition}) catch oom();
    const target = s.get(part_key) orelse "";
    if (target.len == 0) {
        const hint = selectorHint(arena, s, "submit_target.partition.", partition, "partition");
        why.* = arena.print("site config has no {s} mapping{s}", .{ part_key, hint }) catch part_key;
        return null;
    }
    if (!std.mem.eql(u8, text.pyStrip(target), target) or hasUpperAscii(target) or !text.safeRelSubdir(target)) {
        const shown = text.pyRepr(arena, target) catch target;
        why.* = arena.print("{s} has invalid target value {s}", .{ part_key, shown }) catch part_key;
        return null;
    }
    if (constraint.len > 0) {
        const constraint_key = arena.print("submit_target.constraint.{s}", .{constraint}) catch oom();
        const other = s.get(constraint_key) orelse "";
        if (other.len == 0) {
            const hint = selectorHint(arena, s, "submit_target.constraint.", constraint, "constraint");
            why.* = arena.print("site config has no {s} mapping{s}", .{ constraint_key, hint }) catch constraint_key;
            return null;
        }
        if (!std.mem.eql(u8, text.pyStrip(other), other) or hasUpperAscii(other) or !text.safeRelSubdir(other)) {
            const shown = text.pyRepr(arena, other) catch other;
            why.* = arena.print("{s} has invalid target value {s}", .{ constraint_key, shown }) catch constraint_key;
            return null;
        }
        if (!std.mem.eql(u8, target, other)) {
            why.* = arena.print("{s} and {s} select different targets", .{ part_key, constraint_key }) catch "submit selectors select different targets";
            return null;
        }
    }
    return target;
}

/// "could not run eb-stack: <detail>", the detail cut to one line of at most
/// 200 characters as Python's `one_line(str(exc), 200)` does.
fn submitRunFailure(arena: Allocator, detail: []const u8) []const u8 {
    const shown = text.oneLine(arena, detail, 200) catch detail;
    return arena.print("could not run eb-stack: {s}", .{shown}) catch "could not run eb-stack";
}

fn makeSubmitDir(arena: Allocator, base: []const u8, why: *[]const u8) ?[]const u8 {
    return fsx.mkdtemp(arena, base, "eessi-arch-guard-submit-") catch |err| {
        why.* = switch (err) {
            error.OutOfMemory => oom(),
            else => |e| sys.describe(e),
        };
        return null;
    };
}

/// A new private directory for the planner inputs, under the directory
/// tempfile.gettempdir picks. When none takes a file, `why` is the text of
/// the FileNotFoundError Python raises; when the directory cannot be made it
/// is the OSError text, without the file name Python appends because that
/// name holds the random part Python chose.
fn submitWorkDir(arena: Allocator, env: envmap.Map, why: *[]const u8) ?[]const u8 {
    var temp: fsx.TempDir = .{};
    const base = temp.get(arena, env) catch |err| switch (err) {
        error.OutOfMemory => oom(),
        error.NoTempDir => {
            why.* = temp.message;
            return null;
        },
    };
    return makeSubmitDir(arena, base, why);
}

test "submitWorkDir uses fsx.mkdtemp with the submit prefix" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(arena, "eag-submit-mkdtemp");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(arena, fsx.cwd, base) catch {};

    var env: envmap.Map = .empty;
    try env.put(arena, "TMPDIR", base);
    var why: []const u8 = "";
    const work = submitWorkDir(arena, env, &why).?;
    const expected_prefix = try std.fmt.allocPrint(arena, "{s}/eessi-arch-guard-submit-", .{base});
    try std.testing.expect(std.mem.startsWith(u8, work, expected_prefix));
    try std.testing.expectEqual(expected_prefix.len + 8, work.len);
    const st = try fsx.statAt(fsx.cwd, work, false);
    try std.testing.expect(st.isDir());
    try std.testing.expectEqual(@as(u32, 0), st.perm() & 0o077);
}

const SubmitModule = struct {
    name: []const u8,
    file: []const u8,
};

fn plannerModule(arena: Allocator, module: []const u8) []const u8 {
    const hex = "0123456789abcdef";
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "EAGCheck") catch oom();
    for (module) |ch| {
        out.append(arena, hex[ch >> 4]) catch oom();
        out.append(arena, hex[ch & 15]) catch oom();
    }
    out.appendSlice(arena, "/1.0") catch oom();
    return out.items;
}

fn easyconfigFilename(arena: Allocator, module: []const u8) []const u8 {
    const identity = plannerModule(arena, module);
    return arena.print("{s}-1.0.eb", .{identity[0 .. identity.len - "/1.0".len]}) catch oom();
}

fn loadedSubmitModules(arena: Allocator, env: envmap.Map, why: *[]const u8) ?[]SubmitModule {
    const raw = env.get("LOADEDMODULES") orelse "";
    var found: std.ArrayList(SubmitModule) = .empty;
    var seen: std.ArrayList([]const u8) = .empty;
    var eessi_count: usize = 0;
    var any = false;
    var parts = std.mem.splitScalar(u8, raw, ':');
    while (parts.next()) |name| {
        if (name.len == 0) continue;
        any = true;
        if (!text.moduleName(name)) {
            why.* = "LOADEDMODULES contains an unsafe module name";
            return null;
        }
        if (listed(seen.items, name)) {
            why.* = arena.print("LOADEDMODULES has duplicate module entry: {s}", .{name}) catch "LOADEDMODULES has duplicate module entry";
            return null;
        }
        seen.append(arena, name) catch oom();
        if (std.mem.startsWith(u8, name, "EESSI/")) {
            const ver = name["EESSI/".len..];
            if (ver.len == 0 or std.mem.findScalar(u8, ver, '/') != null or eessi_count > 0) {
                why.* = "LOADEDMODULES has an invalid EESSI module entry";
                return null;
            }
            eessi_count += 1;
            continue;
        }
        found.append(arena, .{ .name = name, .file = easyconfigFilename(arena, name) }) catch oom();
    }
    if (!any) {
        why.* = "LOADEDMODULES is empty";
        return null;
    }
    return found.items;
}

const WalkFrame = struct {
    prefix: []const u8,
    depth: usize,
};

fn walkInventory(arena: Allocator, root_dir: sys.fd_t, found: *std.ArrayList([]const u8)) void {
    const max_walk_depth: usize = 32;
    var stack: std.ArrayList(WalkFrame) = .empty;
    stack.append(arena, .{ .prefix = "", .depth = 0 }) catch oom();
    var dir_buf: [64 * 1024]u8 align(8) = undefined;
    while (stack.items.len > 0) {
        const frame = stack.pop().?;
        const dir = if (frame.prefix.len == 0)
            root_dir
        else
            fsx.openDir(root_dir, frame.prefix, false) catch continue;
        defer if (frame.prefix.len != 0) sys.close(dir);

        var it = fsx.DirIter.initBorrowed(dir, &dir_buf);
        defer it.deinit(arena);
        while (it.next() catch null) |entry| {
            const kind = fsx.entryType(dir, entry) catch continue;
            const relative = if (frame.prefix.len > 0)
                std.fs.path.join(arena, &.{ frame.prefix, entry.name }) catch oom()
            else
                arena.dupe(u8, entry.name) catch oom();
            if (kind == fsx.DT.DIR) {
                if (entry.name.len == 0 or entry.name[0] == '.') continue;
                if (frame.depth + 1 <= max_walk_depth) {
                    stack.append(arena, .{ .prefix = relative, .depth = frame.depth + 1 }) catch oom();
                }
                continue;
            }
            if (kind != fsx.DT.REG and kind != fsx.DT.LNK) continue;
            if (kind == fsx.DT.LNK) {
                const file = fsx.openRegularNoAtime(dir, entry.name, true) catch continue;
                sys.close(file.fd);
            }
            const base = entry.name;
            if (base.len == 0 or base[0] == '.' or std.mem.eql(u8, base, "default") or std.mem.eql(u8, base, "modulerc")) continue;
            var name = relative;
            if (std.mem.endsWith(u8, base, ".lua")) {
                name = name[0 .. name.len - 4];
            }
            if (text.moduleName(name)) found.append(arena, arena.dupe(u8, name) catch oom()) catch oom();
        }
    }
}

fn inventoryModules(arena: Allocator, root: []const u8) []const []const u8 {
    const dir = fsx.openDir(fsx.cwd, root, true) catch return &.{};
    defer sys.close(dir);
    var found: std.ArrayList([]const u8) = .empty;
    walkInventory(arena, dir, &found);
    std.mem.sort([]const u8, found.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    var write_idx: usize = 0;
    for (found.items) |item| {
        if (write_idx > 0 and std.mem.eql(u8, found.items[write_idx - 1], item)) continue;
        found.items[write_idx] = item;
        write_idx += 1;
    }
    found.shrinkRetainingCapacity(write_idx);
    return found.items;
}

/// `modules/all` of the user and project trees EESSI-extend installs into,
/// for `target`: `PREFIX/versions/EESSI_VERSION/software/OS/TARGET/modules/all`
/// for `EESSI_USER_INSTALL` and `EESSI_PROJECT_INSTALL`, and for `HOME/eessi`,
/// EESSI-extend's default user prefix, when neither `EESSI_USER_INSTALL` nor
/// `EESSI_PROJECT_INSTALL` is in the environment. Unsafe values are skipped.
fn extendModuleRoots(arena: Allocator, env: envmap.Map, os_type: []const u8, target: []const u8) []const []const u8 {
    const eessi_version = env.get("EESSI_VERSION") orelse "";
    if (!text.safeRelSubdir(eessi_version)) return &.{};
    var bases: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "EESSI_USER_INSTALL", "EESSI_PROJECT_INSTALL" }) |name| {
        const value = env.get(name) orelse "";
        if (value.len > 0 and text.safeAbsolute(value)) bases.append(arena, value) catch oom();
    }
    const home = env.get("HOME") orelse "";
    const neither = env.get("EESSI_USER_INSTALL") == null and env.get("EESSI_PROJECT_INSTALL") == null;
    if (neither and home.len > 0 and text.safeAbsolute(home))
        bases.append(arena, std.fs.path.join(arena, &.{ home, "eessi" }) catch oom()) catch oom();
    var roots: std.ArrayList([]const u8) = .empty;
    outer: for (bases.items) |base| {
        const root = std.fs.path.join(arena, &.{ base, "versions", eessi_version, "software", os_type, target, "modules", "all" }) catch oom();
        for (roots.items) |seen| if (std.mem.eql(u8, seen, root)) continue :outer;
        roots.append(arena, root) catch oom();
    }
    return roots.items;
}

fn moduleTreeAvailable(root: []const u8) bool {
    const st = fsx.statAtFlags(fsx.cwd, root, 0, fsx.type_statx_mask) catch return false;
    return st.isDir();
}

/// Write `data` to a new file at `path`. Null on success, otherwise the
/// OSError text Python gives: the open names the file, and the write and
/// the close do not, because Python raises them when the buffered handle
/// is flushed and closed. A failed close replaces a failed write, as it
/// does when the `with` block closes the handle.
fn writeSubmitFile(arena: Allocator, path: []const u8, data: []const u8) ?[]const u8 {
    const fd = sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .NOFOLLOW = true }, 0o600) catch |err| {
        return pytext.osError(arena, err, path) catch oom();
    };
    const wrote = sys.writeAll(fd, data);
    const write_errno = sys.last_errno;
    if (guard.closeFd(fd)) |e| return sys.describeErrno(e);
    wrote catch |err| {
        sys.last_errno = write_errno;
        return sys.describe(err);
    };
    return null;
}

fn checkSubmitSemantic(code: u8) []const u8 {
    if (code == 0) return "ok";
    if (code == 1) return "missing";
    return "invalid";
}

fn optSelector(s: []const u8) ?[]const u8 {
    return if (s.len > 0) s else null;
}

/// One ASCII JSON line for ``--check-submit --json``, schema_version 1.
fn renderCheckSubmitJson(
    arena: Allocator,
    code: u8,
    partition: []const u8,
    constraint: []const u8,
    target: ?[]const u8,
    loaded: ?usize,
    missing: []const []const u8,
    message: ?[]const u8,
) Allocator.Error![]u8 {
    var missing_list: std.ArrayList(Py) = .empty;
    for (missing) |name| try missing_list.append(arena, Py.s(name));
    const loaded_value: Py = if (loaded) |n| .{ .int = @intCast(n) } else .null;
    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "constraint", .value = Py.opt(optSelector(constraint)) });
    try top.append(arena, .{ .key = "exit", .value = .{ .int = code } });
    try top.append(arena, .{ .key = "exit_semantic", .value = Py.s(checkSubmitSemantic(code)) });
    try top.append(arena, .{ .key = "kind", .value = Py.s("check-submit") });
    try top.append(arena, .{ .key = "loaded", .value = loaded_value });
    try top.append(arena, .{ .key = "message", .value = Py.opt(message) });
    try top.append(arena, .{ .key = "missing", .value = .{ .list = missing_list.items } });
    try top.append(arena, .{ .key = "partition", .value = Py.opt(optSelector(partition)) });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = jsonout.schema_version } });
    try top.append(arena, .{ .key = "target", .value = Py.opt(target) });
    const pretty = try json.dumps(arena, .{ .dict = top.items }, 0, true);
    const compact = try jsonline.compactJsonLine(arena, pretty);
    const line = try jsonline.pythonJsonCommas(arena, compact);
    return try std.fmt.allocPrint(arena, "{s}\n", .{line});
}

fn listed(missing: []const []const u8, name: []const u8) bool {
    for (missing) |item| if (std.mem.eql(u8, item, name)) return true;
    return false;
}

fn finishCheckSubmit(
    arena: Allocator,
    args: Args,
    partition: []const u8,
    constraint: []const u8,
    code: u8,
    target: ?[]const u8,
    loaded: ?usize,
    missing: []const []const u8,
    message: ?[]const u8,
    stderr_lines: []const []const u8,
) u8 {
    for (stderr_lines) |line| writeMessage(arena, 2, line);
    if (args.json) {
        const body = renderCheckSubmitJson(arena, code, partition, constraint, target, loaded, missing, message) catch oom();
        cli.put(1, body);
    } else if (code == 0) {
        if (message) |msg| cli.put(1, arena.print("eessi-arch-guard: check-submit: {s}\n", .{msg}) catch "");
    }
    return code;
}

/// The name Python shows for the eb-stack program in an exec error: the
/// path as `shutil.which` returned it, which keeps a relative PATH entry
/// relative, or the name as given when it holds a slash.
fn ebStackShown(arena: Allocator, selected: []const u8, resolved: []const u8, env: envmap.Map) []const u8 {
    if (std.mem.findScalar(u8, selected, '/') != null) return selected;
    return (proc.whichShutil(arena, selected, env.get("PATH")) catch null) orelse resolved;
}

fn checkSubmit(arena: Allocator, args: Args, env: envmap.Map, settings: ?Settings) u8 {
    const partition = args.partition orelse "";
    const constraint = args.constraint orelse "";
    var why: []const u8 = "";
    const target = (if (args.target) |direct| directTarget(direct, partition, constraint, &why) else submitTarget(arena, settings, partition, constraint, &why)) orelse {
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{why}) catch why;
        return finishCheckSubmit(arena, args, partition, constraint, 2, null, null, &.{}, why, &.{line});
    };
    const loaded = loadedSubmitModules(arena, env, &why) orelse {
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{why}) catch why;
        return finishCheckSubmit(arena, args, partition, constraint, 2, null, null, &.{}, why, &.{line});
    };
    const prefix = env.get("EESSI_PREFIX") orelse "";
    const os_type = env.get("EESSI_OS_TYPE") orelse "";
    if (!text.safeAbsolute(prefix) or !text.safeRelSubdir(os_type)) {
        const reason = "EESSI_PREFIX or EESSI_OS_TYPE is missing or unsafe";
        const line = "eessi-arch-guard: check-submit: " ++ reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, null, null, &.{}, reason, &.{line});
    }
    const configured = if (settings) |s| s.get("eb_stack") orelse "" else "";
    const cli_eb_stack = args.eb_stack orelse "";
    const selected = if (cli_eb_stack.len > 0)
        cli_eb_stack
    else if (configured.len > 0)
        configured
    else
        "eb-stack";
    const eb_stack = (if (std.mem.findScalar(u8, selected, '/') != null)
        (if (guard.lmodInvocable(selected)) selected else null)
    else if (if (env.get("PATH")) |p| p.len == 0 else false)
        null
    else
        guard.resolvePath(arena, selected, env)) orelse {
        const shown = text.oneLine(arena, selected, 200) catch selected;
        const reason = arena.print("eb-stack is not executable: {s}", .{shown}) catch shown;
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, null, null, &.{}, reason, &.{line});
    };
    const module_root = std.fs.path.join(arena, &.{ prefix, "software", os_type, target, "modules", "all" }) catch oom();
    if (!moduleTreeAvailable(module_root)) {
        const shown = text.oneLine(arena, module_root, 300) catch module_root;
        const reason = arena.print("target module tree is unavailable: {s}", .{shown}) catch shown;
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    }
    var all_found: std.ArrayList([]const u8) = .empty;
    all_found.appendSlice(arena, inventoryModules(arena, module_root)) catch oom();
    for (extendModuleRoots(arena, env, os_type, target)) |root| {
        for (inventoryModules(arena, root)) |name| {
            const seen = for (all_found.items) |have| {
                if (std.mem.eql(u8, have, name)) break true;
            } else false;
            if (!seen) all_found.append(arena, name) catch oom();
        }
    }
    std.mem.sort([]const u8, all_found.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    const installed = all_found.items;
    if (installed.len == 0) {
        const reason = arena.print("submit target has empty module inventory: {s}", .{target}) catch "submit target has empty module inventory";
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    }
    var made: []const u8 = "";
    const work = submitWorkDir(arena, env, &made) orelse {
        const reason = submitRunFailure(arena, made);
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    };
    defer fsx.deleteTree(arena, fsx.cwd, work) catch {};
    const easystack = std.fs.path.join(arena, &.{ work, "loaded.yml" }) catch oom();
    const installed_path = std.fs.path.join(arena, &.{ work, "installed.txt" }) catch oom();
    const unsupported = std.fs.path.join(arena, &.{ work, "unsupported.toml" }) catch oom();
    var plan: std.ArrayList(u8) = .empty;
    plan.appendSlice(arena, "easyconfigs:\n") catch oom();
    for (loaded) |module| plan.print(arena, "  - {s}\n", .{module.file}) catch oom();
    var inventory: std.ArrayList(u8) = .empty;
    for (installed) |name| inventory.print(arena, "{s}\n", .{plannerModule(arena, name)}) catch oom();
    const written = writeSubmitFile(arena, easystack, plan.items) orelse
        writeSubmitFile(arena, installed_path, inventory.items) orelse
        writeSubmitFile(arena, unsupported, "");
    if (written) |detail| {
        const reason = submitRunFailure(arena, detail);
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    }
    const clean_env = envmap.stripStartup(arena, env) catch {
        const reason = "could not prepare eb-stack environment";
        const line = "eessi-arch-guard: check-submit: " ++ reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    };
    const child_env = envmap.toEnvp(arena, clean_env) catch {
        const reason = "could not prepare eb-stack environment";
        const line = "eessi-arch-guard: check-submit: " ++ reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    };
    const child_args = [_][]const u8{ eb_stack, "stack", "arch", "--arch", target, "--easystack", easystack, "--installed", installed_path, "--unsupported", unsupported };
    const eb_stack_abs = fsx.absPath(arena, eb_stack) catch |err| switch (err) {
        error.OutOfMemory => oom(),
        else => |e| {
            const reason = arena.print("could not run eb-stack: {s}", .{sys.describe(e)}) catch oom();
            const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch oom();
            return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
        },
    };
    const result = proc.run(arena, eb_stack_abs, &child_args, child_env, .{
        .stdout_limit = 8 << 20,
        .stderr_limit = 8 << 20,
        .timeout_ms = null,
        .new_session = false,
        .exec_error = true,
    }) catch |err| {
        const detail = pytext.osError(arena, err, ebStackShown(arena, selected, eb_stack, env)) catch oom();
        const shown = text.oneLine(arena, detail, 200) catch detail;
        const reason = arena.print("could not run eb-stack: {s}", .{shown}) catch "could not run eb-stack";
        const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
        return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
    };
    const code: u8 = switch (result.term) {
        .exited => |value| value,
        .signaled => 2,
    };
    if (code == 0) {
        const summary = arena.print("{d} loaded module(s) available for {s}", .{ loaded.len, target }) catch "";
        return finishCheckSubmit(arena, args, partition, constraint, 0, target, @intCast(loaded.len), &.{}, summary, &.{});
    }
    var missing: std.ArrayList([]const u8) = .empty;
    var lines_out: std.ArrayList([]const u8) = .empty;
    const out_text = text.universalNewlines(arena, result.stdout) catch oom();
    const err_text = text.universalNewlines(arena, result.stderr) catch oom();
    var stdout_lines = text.splitLines(out_text);
    const flagged = common.simd.Finder.init(" is flagged on ");
    while (stdout_lines.next()) |line| {
        const cut = flagged.find(line) orelse continue;
        const file = line[0..cut];
        for (loaded) |module| {
            if (!std.mem.eql(u8, file, module.file)) continue;
            if (listed(missing.items, module.name)) continue;
            missing.append(arena, module.name) catch oom();
            lines_out.append(arena, arena.print("eessi-arch-guard: check-submit: loaded module absent from {s}: {s}", .{ target, module.name }) catch module.name) catch oom();
        }
    }
    if (code == 1 and missing.items.len > 0) {
        return finishCheckSubmit(arena, args, partition, constraint, 1, target, @intCast(loaded.len), missing.items, null, lines_out.items);
    }
    const err_trim = text.pyStrip(err_text);
    const out_trim = text.pyStrip(out_text);
    const raw = if (err_trim.len > 0)
        err_trim
    else if (out_trim.len > 0)
        out_trim
    else switch (result.term) {
        .exited => |value| arena.print("exit {d}", .{value}) catch "exit",
        .signaled => |sig| arena.print("exit -{d}", .{sig}) catch "exit",
    };
    const shown = text.oneLine(arena, raw, 300) catch raw;
    const reason = arena.print("eb-stack failed: {s}", .{shown}) catch shown;
    const line = arena.print("eessi-arch-guard: check-submit: {s}", .{reason}) catch reason;
    return finishCheckSubmit(arena, args, partition, constraint, 2, target, @intCast(loaded.len), &.{}, reason, &.{line});
}

const NamedConfig = struct {
    config: Config = .{},
    message: ?[]const u8 = null,
};

fn readFailure(arena: Allocator, path: []const u8, err: anyerror) []const u8 {
    if (sys.asError(err)) |se| {
        const detail = common.pytext.osError(arena, se, path) catch "error";
        return arena.print("cannot read {s}: {s}", .{ path, detail }) catch "cannot read the configuration file";
    }
    return arena.print("cannot read {s}", .{path}) catch "cannot read the configuration file";
}

/// The file `--compare-config` names. The root-ownership rule stays on the
/// configuration in use. This read accepts the regular file the operator
/// named, and refuses a symlink or any other non-regular file.
fn loadCompareFile(arena: Allocator, path: []const u8) NamedConfig {
    compare_read_deadline_ms = watchdog_deadline_ms.load(.seq_cst);
    if (path.len == 0 or text.hasLineBreakOrNul(path)) {
        return .{ .message = "--compare-config needs one configuration file" };
    }
    var x: linux.Statx = undefined;
    const e = lstatRaw(path, &x);
    if (e != .SUCCESS) {
        const detail = osErrorText(arena, e, path);
        return .{ .message = arena.print("cannot read {s}: {s}", .{ path, detail }) catch "cannot read the configuration file" };
    }
    if (!x.mask.TYPE) {
        return .{ .message = arena.print("cannot read {s}: incomplete stat", .{path}) catch "cannot read the configuration file" };
    }
    const fmt_bits = @as(u32, x.mode) & fsx.S.IFMT;
    if (fmt_bits == fsx.S.IFLNK) {
        return .{ .message = arena.print("{s} is a symlink", .{path}) catch "the configuration file is a symlink" };
    }
    if (fmt_bits != fsx.S.IFREG) {
        return .{ .message = arena.print("{s} is not a regular file", .{path}) catch "the configuration file is not a regular file" };
    }
    const f = fsx.openRegularNoAtime(fsx.cwd, path, false) catch |err|
        return .{ .message = readFailure(arena, path, err) };
    defer sys.close(f.fd);
    const blob = fsx.readAll(arena, f.fd, 1 << 20) catch |err|
        return .{ .message = readFailure(arena, path, err) };
    var bad: std.ArrayList([]const u8) = .empty;
    const settings = parseConfigBytes(arena, blob, &bad) catch oom();
    const env_rules = parseEnvRules(arena, blob) catch oom();
    var warning: ?[]const u8 = null;
    if (bad.items.len > 0) {
        const shown = std.mem.join(arena, " ", bad.items) catch "";
        warning = arena.print("eessi-arch-guard: config value kept with its original bytes: {s}", .{shown}) catch null;
    }
    return .{ .config = .{ .path = path, .settings = settings, .env_rules = env_rules, .warning = warning } };
}

fn outcomeForRules(
    arena: Allocator,
    env: envmap.Map,
    d: guard.DryRunDecision,
    rules: []const EnvRule,
    shell: bool,
    bound_prolog: bool,
) Allocator.Error!guard.Outcome {
    var outcome: guard.Outcome = .{
        .kind = d.kind,
        .detail = d.detail,
        .message = d.message,
    };
    if (d.kind == .reloaded) {
        if (d.now_cpu.len > 0) try outcome.changes.put(arena, "EESSI_SOFTWARE_SUBDIR", d.now_cpu);
        if (d.compare_accel and !std.mem.eql(u8, d.was_accel, d.now_accel)) {
            if (d.now_accel.len == 0)
                try outcome.changes.put(arena, "EESSI_ACCEL_SUBDIR", null)
            else
                try outcome.changes.put(arena, "EESSI_ACCEL_SUBDIR", d.now_accel);
        }
        if (d.marker.len > 0) try outcome.changes.put(arena, "EESSI_ARCH_GUARD_RELOADED", d.marker);
    } else if (d.kind == .failed and d.marker.len > 0) {
        try outcome.changes.put(arena, "EESSI_ARCH_GUARD_FAILED", d.marker);
    }
    try applyEnvRules(arena, rules, &outcome, env, shell, bound_prolog);
    return outcome;
}

fn evalDry(ctx: *guard.Ctx, env: envmap.Map, timeout_s: f64) error{Os}!guard.DryRunDecision {
    return guard.limitedDryRun(ctx, env, guard.deadlineAfter(guard.nowMs(), timeout_s));
}

fn compareFail(arena: Allocator, as_json: bool, message: []const u8) u8 {
    ownOutput();
    const stderr_text = std.fmt.allocPrint(arena, "eessi-arch-guard: {s}\n", .{message}) catch oom();
    cli.put(2, stderr_text);
    if (as_json) cli.put(1, compare.renderJson(arena, &.{}, 2, message) catch oom());
    return 2;
}

fn armCompareWatchdog(deadline_ms: i64) void {
    if (comptime @import("builtin").is_test) {
        setWatchdogDeadline(deadline_ms);
        return;
    }
    startWatchdog(deadline_ms);
}

fn runCompare(arena: Allocator, args: Args, env: envmap.Map, argv0: []const u8, ctx: *guard.Ctx) u8 {
    emergency_gate = true;
    emergency_gate_status = 2;
    const term_act: linux.Sigaction = .{ .handler = .{ .handler = onCompareTerm }, .mask = linux.sigemptyset(), .flags = 0 };
    var prior_term: linux.Sigaction = undefined;
    _ = linux.sigaction(.TERM, &term_act, &prior_term);
    defer _ = linux.sigaction(.TERM, &prior_term, null);
    const path = args.compare_config orelse return compareFail(arena, args.json, "--compare-config needs one configuration file");
    // A stat of FILE, or of the configuration in use, does not return when
    // that mount is stalled. The watchdog therefore starts before either
    // read, on the command-line limit, and moves to the sum of the two
    // configuration limits once both are known. Time counts from started_ms.
    const started_ms = guard.nowMs();
    armCompareWatchdog(guard.deadlineAfter(started_ms, resolveTimeout(arena, args.timeout, null).value));
    const named = loadCompareFile(arena, path);
    if (named.message) |message| return compareFail(arena, args.json, message);
    const in_use = siteConfig(arena, invokedPath(arena, argv0));
    if (in_use.warning) |w| writeMessage(arena, 2, w);
    if (named.config.warning) |w| writeMessage(arena, 2, w);
    const t_use = resolveTimeout(arena, args.timeout, in_use.settings);
    const t_file = resolveTimeout(arena, args.timeout, named.config.settings);
    if (t_use.warning) |w| writeMessage(arena, 2, w);
    if (t_file.warning) |w| {
        if (t_use.warning == null or !std.mem.eql(u8, t_use.warning.?, w)) writeMessage(arena, 2, w);
    }
    setWatchdogDeadline(guard.deadlineAfter(started_ms, t_use.value + t_file.value));
    const left = evalDry(ctx, env, t_use.value) catch
        return compareFail(arena, args.json, if (guard.os_failure.text.len > 0) guard.os_failure.text else "cannot evaluate the decision");
    if (compare.terminated(left)) return 2;
    const right = evalDry(ctx, env, t_file.value) catch
        return compareFail(arena, args.json, if (guard.os_failure.text.len > 0) guard.os_failure.text else "cannot evaluate the decision");
    if (compare.terminated(right)) return 2;
    const shell = args.shell;
    const bound = !shell and !args.json;
    const left_o = outcomeForRules(arena, env, left, in_use.env_rules, shell, bound) catch oom();
    const right_o = outcomeForRules(arena, env, right, named.config.env_rules, shell, bound) catch oom();
    const diffs = compare.diffDecision(arena, left, left_o.changes, right, right_o.changes, args.strict) catch oom();
    const status: u8 = if (diffs.len == 0) 0 else 1;
    ownOutput();
    if (args.json) {
        cli.put(1, compare.renderJson(arena, diffs, status, null) catch oom());
    } else {
        cli.put(1, compare.renderText(arena, diffs) catch oom());
    }
    return status;
}

const CheckFile = union(enum) {
    blob: []const u8,
    message: []const u8,
};

/// The configuration file `siteConfig` would look at, or null when neither exists.
fn checkConfigPath(arena: Allocator, invoked: []const u8) ?[]const u8 {
    const beside = configBeside(arena, invoked) catch |err| absPathFailure(err);
    for ([_][]const u8{ "/etc/" ++ config_name, beside }) |path| {
        if (exists(path)) return path;
    }
    return null;
}

/// The bytes `--check-config` checks.
/// As with `--compare-config`, a regular file the operator named is read
/// whoever owns it, and a symlink or any other non-regular file is refused.
/// The read records the watchdog deadline already armed for this call, so a
/// stat that does not return is ended with the command-line limit.
fn loadCheckFile(arena: Allocator, path: []const u8) CheckFile {
    compare_read_deadline_ms = watchdog_deadline_ms.load(.seq_cst);
    if (path.len == 0 or text.hasLineBreakOrNul(path)) return .{ .message = "--check-config needs one configuration file" };
    var x: linux.Statx = undefined;
    const e = lstatRaw(path, &x);
    if (e != .SUCCESS) {
        const detail = osErrorText(arena, e, path);
        return .{ .message = arena.print("cannot read {s}: {s}", .{ path, detail }) catch "cannot read the configuration file" };
    }
    if (!x.mask.TYPE) return .{ .message = arena.print("cannot read {s}: incomplete stat", .{path}) catch "cannot read the configuration file" };
    const fmt_bits = @as(u32, x.mode) & fsx.S.IFMT;
    if (fmt_bits == fsx.S.IFLNK) return .{ .message = arena.print("{s} is a symlink", .{path}) catch "the configuration file is a symlink" };
    if (fmt_bits != fsx.S.IFREG) return .{ .message = arena.print("{s} is not a regular file", .{path}) catch "the configuration file is not a regular file" };
    const f = fsx.openRegularNoAtime(fsx.cwd, path, false) catch |err| return .{ .message = readFailure(arena, path, err) };
    defer sys.close(f.fd);
    const blob = fsx.readAll(arena, f.fd, 1 << 20) catch |err| return .{ .message = readFailure(arena, path, err) };
    return .{ .blob = blob };
}

fn checkConfigFail(arena: Allocator, as_json: bool, message: []const u8) u8 {
    ownOutput();
    const stderr_text = std.fmt.allocPrint(arena, "eessi-arch-guard: {s}\n", .{message}) catch oom();
    cli.put(2, stderr_text);
    if (as_json) cli.put(1, checkconfig.renderJson(arena, &.{}, 2, message) catch oom());
    return 2;
}

/// `--check-config [FILE]`: reads one configuration file and reports its
/// findings. It runs no chain, writes no cache and sends no syslog event.
/// The watchdog is armed on the command-line limit before the path is
/// stated. A bad `--timeout` keeps that default and is reported once the
/// read has returned.
fn runCheckConfig(arena: Allocator, args: Args, argv0: []const u8) u8 {
    emergency_gate = true;
    emergency_gate_status = 2;
    const term_act: linux.Sigaction = .{ .handler = .{ .handler = onCompareTerm }, .mask = linux.sigemptyset(), .flags = 0 };
    var prior_term: linux.Sigaction = undefined;
    _ = linux.sigaction(.TERM, &term_act, &prior_term);
    defer _ = linux.sigaction(.TERM, &prior_term, null);
    const limit = resolveTimeout(arena, args.timeout, null);
    armCompareWatchdog(guard.deadlineAfter(guard.nowMs(), limit.value));
    compare_read_deadline_ms = watchdog_deadline_ms.load(.seq_cst);
    const named = args.check_config orelse empty;
    const path = if (named.len > 0) named else checkConfigPath(arena, invokedPath(arena, argv0)) orelse {
        if (limit.warning) |w| writeMessage(arena, 2, w);
        return checkConfigFail(arena, args.json, "no " ++ config_name ++ " in /etc or beside the program");
    };
    const blob = switch (loadCheckFile(arena, path)) {
        .blob => |b| b,
        .message => |m| {
            if (limit.warning) |w| writeMessage(arena, 2, w);
            return checkConfigFail(arena, args.json, m);
        },
    };
    const findings = checkconfig.checkConfigBytes(arena, blob) catch oom();
    const status = checkconfig.exitStatus(findings);
    const body = (if (args.json) checkconfig.renderJson(arena, findings, status, null) else checkconfig.renderText(arena, findings)) catch oom();
    if (limit.warning) |w| writeMessage(arena, 2, w);
    ownOutput();
    cli.put(1, body);
    return status;
}

/// `limitedDryRun` does not write the cache or the restore workspace, and
/// this path does not run `--chain` or send syslog.
/// `--shell`, `--dry-run` and `--check-submit` do not change this output:
/// the mode order runs `--explain` before `--check-submit`, and `--explain`
/// replaces the decision those other two modes would print.
fn explainRun(arena: Allocator, argv0: []const u8, args: Args, env: envmap.Map, ctx: *guard.Ctx) u8 {
    const started_ms = guard.nowMs();
    const cfg = siteConfig(arena, invokedPath(arena, argv0));
    if (cfg.warning) |w| writeMessage(arena, 2, w);
    const t = resolveTimeout(arena, args.timeout, cfg.settings);
    if (t.warning) |w| writeMessage(arena, 2, w);
    const deadline_ms = guard.deadlineAfter(started_ms, t.value);
    startWatchdog(deadline_ms);
    const decision = guard.limitedDryRun(ctx, env, deadline_ms) catch {
        ownOutput();
        emergencyWrite(guard.os_failure.class, guard.os_failure.text);
        return explain.explainExit(args.strict, .failed);
    };
    const recorded = env.get("EESSI_SOFTWARE_SUBDIR") orelse empty;
    const recorded_accel = env.get("EESSI_ACCEL_SUBDIR") orelse empty;
    const view = explain.viewOf(decision, recorded, recorded_accel);
    const body = (if (args.json) explain.renderJson(arena, view) else explain.renderText(arena, view)) catch oom();
    ownOutput();
    cli.put(1, body);
    return explain.explainExit(args.strict, decision.kind);
}

/// True when parsed arguments select `--check-config` over every earlier mode.
fn checkConfigWins(args: Args) bool {
    if (args.check_config == null) return false;
    if (args.help or args.version or args.restore or args.check_mount or args.check_revision) return false;
    if (args.explain or args.check_submit) return false;
    if (args.compare_config != null) return false;
    return true;
}

/// Arm the crash status of a gate command.
/// `--check-mount` and `--check-revision` exit 1.
/// `--restore` exits 2, and so does `--check-submit` when it is the mode that runs.
/// `--explain` is earlier than `--check-submit`, so the two together keep the decision's crash status.
/// `--check-config` exits 2 only when it is the mode that runs.
fn armEmergencyGate(args: Args) void {
    if (args.check_revision or args.check_mount) {
        emergency_gate = true;
        emergency_gate_status = 1;
    } else if (args.restore or (args.check_submit and !args.explain) or args.compare_config != null or checkConfigWins(args)) {
        emergency_gate = true;
        emergency_gate_status = 2;
    }
}

fn realMain(arena: Allocator, argv0: []const u8, argv: []const []const u8, envp: proc.Envp) u8 {
    const args = parseArgs(arena, argv) catch emergencyExit("MemoryError", "out of memory");
    emergency_strict = args.strict;
    armEmergencyGate(args);
    if (args.help) {
        cli.put(1, help_text);
        return 0;
    }
    if (args.version) {
        cli.put(1, version_text);
        return 0;
    }
    const env = envmap.fromEnvp(arena, envp) catch emergencyExit("MemoryError", "out of memory");
    var ctx: guard.Ctx = .{
        .arena = arena,
        .env = env,
        .strict = args.strict,
        .self_exe = selfExe(arena),
    };
    if (args.restore) return guard.restoreMain(&ctx);
    if (args.check_mount) return sitetools.runMount(arena, .{
        .repo = args.repo,
        .site = args.site,
        .eessi = args.eessi,
        .modulepath = args.modulepath,
        .mountinfo = args.mountinfo,
        .require_input = args.require_input,
        .json = args.json,
    }, env);
    if (args.check_revision) return sitetools.runRevisionWithRepo(arena, args.stat, args.repo, args.min, args.json);
    if (args.explain) return explainRun(arena, argv0, args, env, &ctx);
    if (args.compare_config != null and !args.check_submit) return runCompare(arena, args, env, argv0, &ctx);
    if (checkConfigWins(args)) return runCheckConfig(arena, args, argv0);

    // The time limit counts from here: it covers the chained prolog and
    // the decision together.
    const started_ms = guard.nowMs();
    // The watchdog keeps the same limit for the calls of this program that
    // no deadline check reaches, the read of the configuration file among
    // them, so it starts with the limit of the command line and moves once
    // the file is read. --check-submit is a command a person runs, not a
    // prolog: it has no skip line and no watchdog.
    if (!args.check_submit) startWatchdog(guard.deadlineAfter(started_ms, resolveTimeout(arena, args.timeout, null).value));
    var chain_out: []const u8 = "";
    const cfg = siteConfig(arena, invokedPath(arena, argv0));
    const config_status: []const u8 = if (cfg.settings != null)
        "loaded"
    else if (cfg.path != null or cfg.warning != null)
        "ignored"
    else
        "none";
    var notes: std.ArrayList([]const u8) = .empty;
    if (cfg.warning) |w| notes.append(arena, w) catch oom();
    if (args.check_submit) {
        for (notes.items) |n| writeMessage(arena, 2, n);
        return checkSubmit(arena, args, env, cfg.settings);
    }
    var chain: ?[]const u8 = null;
    var chain_path: ?[]const u8 = null;
    var chain_source: []const u8 = "none";
    var chain_status: []const u8 = "none";
    if (args.shell) {
        chain_status = "skipped";
    } else {
        chain = args.chain;
        if (chain == null) {
            chain = if (cfg.settings) |s| s.get("chain") else null;
            if (chain) |ch| {
                if (ch.len == 0) {
                    chain = null;
                } else {
                    chain_source = "config";
                    chain_path = ch;
                    if (chainPathOk(ch)) {
                        chain_status = "valid";
                    } else {
                        chain_status = "invalid";
                        notes.append(arena, arena.print("eessi-arch-guard: config chain is not an absolute executable: {s}", .{text.oneLine(arena, ch, 200) catch ch}) catch "") catch oom();
                        chain = null;
                    }
                }
            }
        } else {
            chain_source = "cli";
            chain_path = chain.?;
            if (chainPathOk(chain.?)) {
                chain_status = "valid";
            } else {
                chain_status = "invalid";
                notes.append(arena, "eessi-arch-guard: --chain is not an absolute executable") catch oom();
                chain = null;
            }
        }
    }
    for (notes.items) |n| writeMessage(arena, 2, n);
    const t = resolveTimeout(arena, args.timeout, cfg.settings);
    const deadline_ms = guard.deadlineAfter(started_ms, t.value);
    setWatchdogDeadline(deadline_ms);
    if (chain) |path| {
        if (!args.dry_run) {
            const envp_c = envmap.toEnvp(arena, env) catch envp;
            // The chained prolog has what is left of the time limit. At the
            // limit it gets SIGTERM, a second later SIGKILL, and the run
            // ends with the skip line: the task starts without its lines.
            const left = deadline_ms - guard.nowMs();
            if (left <= 0) chainFailure(arena, env, chain_timeout_class, chain_timeout_text);
            const r = proc.run(arena, path, &.{path}, envp_c, .{
                .stdout_limit = 64 << 20,
                .stderr_limit = 64 << 20,
                .timeout_ms = @intCast(@min(left, std.math.maxInt(u32))),
                .grace_ms = 1_000,
                .new_session = false,
                .exec_error = true,
            }) catch |err| {
                if (err == error.TimedOut) chainFailure(arena, env, chain_timeout_class, chain_timeout_text);
                if (sys.asError(err)) |se| {
                    const cls = switch (se) {
                        error.NotFound => "FileNotFoundError",
                        error.AccessDenied => "PermissionError",
                        error.NotDir => "NotADirectoryError",
                        error.IsDir => "IsADirectoryError",
                        else => "OSError",
                    };
                    const msg = common.pytext.osError(arena, se, path) catch sys.describe(se);
                    chainFailure(arena, env, cls, msg);
                }
                chainFailure(arena, env, "OSError", @errorName(err));
            };
            if (r.stderr.len > 0) cli.put(2, r.stderr);
            // A chain killed by a signal is 1, as a negative returncode is.
            const code: u8 = switch (r.term) {
                .exited => |x| x,
                .signaled => 1,
            };
            chain_out = r.stdout;
            emergency_chain = chain_out;
            emergency_chain_ready.store(true, .seq_cst);
            if (code != 0) {
                writeStdout(chain_out, "");
                return code;
            }
        }
    }

    if (t.warning) |w| writeMessage(arena, 2, w);
    const sl = syslog.resolve(arena, args.syslog, env, cfg.settings);
    if (sl.target_warning) |w| writeMessage(arena, 2, w);
    if (sl.pen_warning) |w| writeMessage(arena, 2, w);

    if (args.dry_run) {
        const mode: []const u8 = if (args.shell) "shell" else "prolog";
        const announce = !args.shell and std.mem.eql(u8, env.get("SLURM_LOCALID") orelse "0", "0");
        const job_id = env.get("SLURM_JOB_ID") orelse empty;
        const step_id = env.get("SLURM_STEP_ID") orelse "batch";
        const local_id = env.get("SLURM_LOCALID");
        const cache_probe = guard.probeCacheReadonly(&ctx, env, args.shell);
        const decision = guard.limitedDryRun(&ctx, env, deadline_ms) catch {
            ownOutput();
            emergencyWrite(guard.os_failure.class, guard.os_failure.text);
            return if (args.strict) strict_failure_exit else 0;
        };
        const exit_code: u8 = if (args.strict and decision.kind == .failed) strict_failure_exit else 0;
        const report: DryRunReport = .{
            .mode = mode,
            .strict = args.strict,
            .announce = announce,
            .config_path = cfg.path,
            .config_status = config_status,
            .config_warning = cfg.warning,
            .chain_path = chain_path,
            .chain_source = chain_source,
            .chain_status = chain_status,
            .timeout = t.value,
            .syslog_text = syslog.formatTarget(arena, sl.target),
            .syslog_all = sl.log_all,
            .syslog_pen = sl.pen,
            .job_id = job_id,
            .step_id = step_id,
            .local_id = local_id,
            .cache_path = cache_probe.path,
            .cache_hit = cache_probe.hit,
            .cached_kind = cache_probe.cached_kind,
            .decision = decision,
            .exit_code = exit_code,
        };
        const body = (if (args.json) renderDryRunJson(arena, report) else renderDryRunText(arena, report)) catch oom();
        ownOutput();
        cli.put(1, body);
        return exit_code;
    }

    // An OSError the decision does not catch: Python's main reports it as a
    // skip, after the chained output, and leaves the environment.
    var outcome = guard.limitedDecide(&ctx, env, args.shell, deadline_ms) catch {
        const was = env.get("EESSI_SOFTWARE_SUBDIR") orelse "";
        const failed = guard.failureOutcome(
            arena,
            was,
            guard.os_failure.class,
            guard.os_failure.text,
            null,
        );
        syslog.emitEmergency(arena, sl, env, guard.os_failure.class, guard.os_failure.text, args.strict);
        const code: u8 = if (args.strict) strict_failure_exit else 0;
        if (args.json) {
            ownOutput();
            jsonout.emit(arena, failed, env, false, args.strict, args.shell, code);
        } else {
            writeStdout(chain_out, "");
            emergencyWrite(guard.os_failure.class, guard.os_failure.text);
        }
        return code;
    };
    applyEnvRules(arena, cfg.env_rules, &outcome, env, args.shell, !args.shell and !args.json) catch oom();
    const announce = !args.shell and std.mem.eql(u8, env.get("SLURM_LOCALID") orelse "0", "0");
    var body: []u8 = &.{};
    if (!args.json) {
        body = envmap.render(arena, outcome.changes, outcome.message, args.shell, announce) catch |err| {
            const cls = if (err == error.OutOfMemory) "MemoryError" else "ValueError";
            const detail = envmap.renderErrorText(err);
            syslog.emitEmergency(arena, sl, env, cls, detail, args.strict);
            const code: u8 = if (args.strict) strict_failure_exit else 0;
            writeStdout(chain_out, "");
            emergencyWrite(cls, detail);
            return code;
        };
    }
    syslog.emitDecision(arena, sl, outcome, env, guard.last_cached, args.strict);
    if (args.shell) if (outcome.message) |m| if (m.len > 0) writeMessage(arena, 2, m);
    if (std.mem.eql(u8, env.get("EESSI_ARCH_GUARD_VERBOSE") orelse empty, "1")) if (outcome.detail) |d| if (d.len > 0) writeMessage(arena, 2, d);
    const code: u8 = if (args.strict and outcome.kind == .failed) strict_failure_exit else 0;
    if (args.json) {
        ownOutput();
        jsonout.emit(arena, outcome, env, guard.last_cached, args.strict, args.shell, code);
    } else {
        writeStdout(chain_out, body);
    }
    return code;
}

/// Run the command line and return the exit status. Before anything can
/// fail it notes whether this is local task 0 and whether --shell and
/// --strict were given, and installs the crash handlers, so that a crash
/// prints the skip line where that run would print it.
pub fn main(init: std.process.Init.Minimal) u8 {
    emergency_announce = localTaskZero(init.environ.block.slice.ptr);
    emergency_was = rawEnvWas(init.environ.block.slice.ptr);
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const arena = arena_state.allocator();
    const all = init.args.toSlice(arena) catch emergencyExit("MemoryError", "out of memory");
    const argv0: []const u8 = if (all.len > 0) all[0] else "";
    const argv = arena.alloc([]const u8, if (all.len > 0) all.len - 1 else 0) catch emergencyExit("MemoryError", "out of memory");
    for (argv, 0..) |*a, i| a.* = all[i + 1];
    emergency_shell = contains(argv, "--shell") or contains(argv, "--dry-run") or contains(argv, "--explain");
    emergency_strict = contains(argv, "--strict");
    emergency_json_shell = contains(argv, "--shell");
    const compare_config = hasOption(argv, "--compare-config");
    const check_config = checkConfigSelected(argv);
    emergency_json = contains(argv, "--json") and !contains(argv, "--dry-run") and !contains(argv, "--explain") and !contains(argv, "--check-submit") and !contains(argv, "--check-mount") and !contains(argv, "--check-revision") and !compare_config and !check_config;
    if (compare_config or check_config) {
        emergency_gate = true;
        emergency_gate_status = 2;
    }
    installCrashHandlers();
    return realMain(arena, argv0, argv, init.environ.block.slice.ptr);
}

test {
    _ = text;
    _ = envmap;
    _ = guard;
    _ = syslog;
    _ = sitetools;
    _ = @import("pydecode.zig");
    _ = @import("submit_target_test.zig");
    _ = @import("syslog_pen_test.zig");
    _ = @import("cpuscope_test.zig");
    _ = @import("policy_test.zig");
    _ = @import("measure_test.zig");
    _ = @import("fuzz_test.zig");
    _ = explain;
    _ = compare;
    _ = checkconfig;
}

test "explain replaces check-submit for the crash status" {
    emergency_gate = false;
    emergency_gate_status = 1;
    armEmergencyGate(.{ .explain = true, .check_submit = true, .shell = true, .dry_run = true });
    try std.testing.expect(!emergency_gate);
    armEmergencyGate(.{ .check_submit = true });
    try std.testing.expect(emergency_gate and emergency_gate_status == 2);
    emergency_gate = false;
    armEmergencyGate(.{ .explain = true, .restore = true });
    try std.testing.expect(emergency_gate and emergency_gate_status == 2);
    emergency_gate = false;
    armEmergencyGate(.{ .explain = true, .check_mount = true });
    try std.testing.expect(emergency_gate and emergency_gate_status == 1);
    emergency_gate = false;
    armEmergencyGate(.{ .explain = true, .dry_run = true, .shell = true });
    try std.testing.expect(!emergency_gate);
    emergency_gate = false;
}

test "parseArgs" {
    const gpa = std.testing.allocator;
    const a = try parseArgs(gpa, &.{ "--shell", "--chain", "--strict", "--timeout=5", "x" });
    try std.testing.expect(a.shell and a.strict);
    try std.testing.expectEqualStrings("", a.chain.?);
    try std.testing.expectEqualStrings("5", a.timeout.?);
    const b = try parseArgs(gpa, &.{"--timeout"});
    try std.testing.expectEqualStrings("", b.timeout.?);
    const c = try parseArgs(gpa, &.{ "--timeout", "-h", "--chain", "/bin/true", "--chain=-x" });
    try std.testing.expect(c.help);
    try std.testing.expectEqualStrings("", c.timeout.?);
    try std.testing.expectEqualStrings("-x", c.chain.?);
    const d = try parseArgs(gpa, &.{ "--chain", "", "--timeout", "7" });
    try std.testing.expectEqualStrings("", d.chain.?);
    try std.testing.expectEqualStrings("7", d.timeout.?);
    const e = try parseArgs(gpa, &.{ "--dry-run", "--json" });
    try std.testing.expect(e.dry_run and e.json);
    const explained = try parseArgs(gpa, &.{ "--explain", "--json" });
    try std.testing.expect(explained.explain and explained.json and !explained.dry_run);
    const together = try parseArgs(gpa, &.{ "--explain", "--shell", "--dry-run", "--check-submit", "--strict" });
    try std.testing.expect(together.explain and together.shell and together.dry_run and together.check_submit and together.strict);
    const f = try parseArgs(gpa, &.{ "--check-submit", "--json", "--partition", "cpu", "--constraint=zen4", "--eb-stack", "/opt/bin/eb-stack" });
    try std.testing.expect(f.check_submit and f.json);
    try std.testing.expectEqualStrings("cpu", f.partition.?);
    try std.testing.expectEqualStrings("zen4", f.constraint.?);
    try std.testing.expectEqualStrings("/opt/bin/eb-stack", f.eb_stack.?);
    const g = try parseArgs(gpa, &.{ "--check-mount", "--json" });
    try std.testing.expect(g.check_mount and g.json);
    const h = try parseArgs(gpa, &.{ "--check-revision", "--json", "--stat", "stat.txt", "--min", "3" });
    try std.testing.expect(h.check_revision and h.json);
    try std.testing.expectEqualStrings("stat.txt", h.stat.?);
    try std.testing.expectEqualStrings("3", h.min.?);
    const i = try parseArgs(gpa, &.{ "--compare-config", "other.conf", "--json" });
    try std.testing.expect(i.json);
    try std.testing.expectEqualStrings("other.conf", i.compare_config.?);
    const j = try parseArgs(gpa, &.{"--compare-config"});
    try std.testing.expectEqualStrings("", j.compare_config.?);
    const k = try parseArgs(gpa, &.{"--compare-config=rules.conf"});
    try std.testing.expectEqualStrings("rules.conf", k.compare_config.?);
    const l = try parseArgs(gpa, &.{ "--check-config", "draft.conf" });
    try std.testing.expectEqualStrings("draft.conf", l.check_config.?);
    const m = try parseArgs(gpa, &.{ "--check-config", "--json" });
    try std.testing.expect(m.json);
    try std.testing.expectEqualStrings("", m.check_config.?);
    const n = try parseArgs(gpa, &.{"--check-config=draft.conf"});
    try std.testing.expectEqualStrings("draft.conf", n.check_config.?);
    try std.testing.expect(k.check_config == null);
    const again = try parseArgs(gpa, &.{ "--check-config", "a.conf", "--check-config", "b.conf" });
    try std.testing.expectEqualStrings("b.conf", again.check_config.?);
    const cleared = try parseArgs(gpa, &.{ "--check-config=a.conf", "--check-config" });
    try std.testing.expectEqualStrings("", cleared.check_config.?);
    const eq = try parseArgs(gpa, &.{ "--check-config=a.conf", "--check-config=b.conf" });
    try std.testing.expectEqualStrings("b.conf", eq.check_config.?);
}

test "check-config is the mode only when no earlier mode is given" {
    try std.testing.expect(checkConfigSelected(&.{"--check-config"}));
    try std.testing.expect(checkConfigSelected(&.{ "--check-config", "draft.conf" }));
    try std.testing.expect(checkConfigSelected(&.{"--check-config=draft.conf"}));
    try std.testing.expect(checkConfigSelected(&.{ "--dry-run", "--shell", "--check-config", "draft.conf" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--explain", "--check-config", "draft.conf" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--compare-config", "a.conf", "--check-config", "b.conf" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--check-config", "draft.conf", "--compare-config=same.conf" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--check-submit", "--check-config" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--help", "--check-config", "draft.conf" }));
    try std.testing.expect(!checkConfigSelected(&.{ "-h", "--check-config" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--version", "--check-config" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--check-mount", "--check-config=draft.conf" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--check-config", "a.conf", "--check-revision" }));
    try std.testing.expect(!checkConfigSelected(&.{ "--restore", "--check-config" }));
    try std.testing.expect(!checkConfigSelected(&.{"--version"}));
    try std.testing.expect(checkConfigWins(.{ .check_config = "" }));
    try std.testing.expect(checkConfigWins(.{ .check_config = "draft.conf", .dry_run = true, .shell = true }));
    try std.testing.expect(!checkConfigWins(.{ .explain = true, .check_config = "draft.conf" }));
    try std.testing.expect(!checkConfigWins(.{ .check_submit = true, .check_config = "" }));
    try std.testing.expect(!checkConfigWins(.{ .compare_config = "a.conf", .check_config = "b.conf" }));
    try std.testing.expect(!checkConfigWins(.{}));
}

test "loadCheckFile reads a regular file owned by any user and refuses other kinds" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-check-config");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/" ++ config_name, .{base});
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
    try sys.writeAll(fd, "timeout = 15\n");
    sys.close(fd);
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.chmod((try sys.z(&zb, path)).ptr, 0o666)));
    if (linux.getuid() == 0) {
        try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.chown((try sys.z(&zb, path)).ptr, 65534, 65534)));
    }
    try std.testing.expectEqualStrings("timeout = 15\n", loadCheckFile(a, path).blob);
    try std.testing.expect(std.mem.find(u8, loadCheckFile(a, base).message, "not a regular file") != null);
    const fifo = try std.fmt.allocPrint(a, "{s}/fifo.conf", .{base});
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mknodat(fsx.cwd, (try sys.z(&zb, fifo)).ptr, 0o010000 | 0o600, 0)));
    try std.testing.expect(std.mem.find(u8, loadCheckFile(a, fifo).message, "not a regular file") != null);
    const link = try std.fmt.allocPrint(a, "{s}/link.conf", .{base});
    var ztarget: [sys.path_max:0]u8 = undefined;
    var zlink: [sys.path_max:0]u8 = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat((try sys.z(&ztarget, path)).ptr, fsx.cwd, (try sys.z(&zlink, link)).ptr)));
    try std.testing.expect(std.mem.find(u8, loadCheckFile(a, link).message, "is a symlink") != null);
    const absent = try std.fmt.allocPrint(a, "{s}/absent.conf", .{base});
    try std.testing.expect(std.mem.find(u8, loadCheckFile(a, absent).message, "No such file or directory") != null);
    try std.testing.expectEqualStrings("--check-config needs one configuration file", loadCheckFile(a, "a\nb.conf").message);
    try std.testing.expectEqualStrings("--check-config needs one configuration file", loadCheckFile(a, "").message);
    const invoked = try std.fmt.allocPrint(a, "{s}/eessi-arch-guard", .{base});
    const found = checkConfigPath(a, invoked).?;
    if (!exists("/etc/" ++ config_name)) try std.testing.expectEqualStrings(try configBeside(a, invoked), found);
    const bin = try std.fmt.allocPrint(a, "{s}/bin", .{base});
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, bin)).ptr, 0o700);
    const linked_conf = try std.fmt.allocPrint(a, "{s}/" ++ config_name, .{bin});
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat((try sys.z(&ztarget, path)).ptr, fsx.cwd, (try sys.z(&zlink, linked_conf)).ptr)));
    if (!exists("/etc/" ++ config_name)) {
        const linked_invoked = try std.fmt.allocPrint(a, "{s}/eessi-arch-guard", .{bin});
        const linked_path = checkConfigPath(a, linked_invoked).?;
        try std.testing.expectEqualStrings(try configBeside(a, linked_invoked), linked_path);
        try std.testing.expect(std.mem.find(u8, loadCheckFile(a, linked_path).message, "is a symlink") != null);
    }
}

test "check-config sets the crash status only when it is the mode" {
    const prior_gate = emergency_gate;
    const prior_status = emergency_gate_status;
    defer {
        emergency_gate = prior_gate;
        emergency_gate_status = prior_status;
    }
    emergency_gate = false;
    emergency_gate_status = 1;
    armEmergencyGate(.{ .check_config = "draft.conf" });
    try std.testing.expect(emergency_gate and emergency_gate_status == 2);
    emergency_gate = false;
    armEmergencyGate(.{ .explain = true, .check_config = "draft.conf" });
    try std.testing.expect(!emergency_gate);
    emergency_gate = false;
    armEmergencyGate(.{ .help = true, .check_config = "" });
    try std.testing.expect(!emergency_gate);
    emergency_gate = false;
    armEmergencyGate(.{ .version = true, .check_config = "" });
    try std.testing.expect(!emergency_gate);
    emergency_gate = false;
    armEmergencyGate(.{ .check_mount = true, .check_config = "draft.conf" });
    try std.testing.expect(emergency_gate and emergency_gate_status == 1);
    emergency_gate = false;
    armEmergencyGate(.{ .check_revision = true, .check_config = "draft.conf" });
    try std.testing.expect(emergency_gate and emergency_gate_status == 1);
    emergency_gate = false;
    armEmergencyGate(.{ .dry_run = true, .shell = true, .check_config = "" });
    try std.testing.expect(emergency_gate and emergency_gate_status == 2);
    emergency_gate = false;
    armEmergencyGate(.{ .compare_config = "a.conf", .check_config = "b.conf" });
    try std.testing.expect(emergency_gate and emergency_gate_status == 2);
}

test "runCheckConfig arms the watchdog before stating FILE" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const prior_gate = emergency_gate;
    const prior_status = emergency_gate_status;
    const prior_deadline = watchdog_deadline_ms.load(.seq_cst);
    const prior_owner = output_owner.load(.seq_cst);
    const prior_read = compare_read_deadline_ms;
    defer {
        emergency_gate = prior_gate;
        emergency_gate_status = prior_status;
        watchdog_deadline_ms.store(prior_deadline, .seq_cst);
        output_owner.store(prior_owner, .seq_cst);
        compare_read_deadline_ms = prior_read;
    }
    watchdog_deadline_ms.store(std.math.maxInt(i64), .seq_cst);
    compare_read_deadline_ms = std.math.maxInt(i64);
    output_owner.store(owner_none, .seq_cst);
    const before = guard.nowMs();
    const status = runCheckConfig(a, .{ .check_config = "/nonexistent/eessi-arch-guard-check.conf", .timeout = "10" }, "eessi-arch-guard");
    const after = guard.nowMs();
    try std.testing.expectEqual(@as(u8, 2), status);
    try std.testing.expect(compare_read_deadline_ms != std.math.maxInt(i64));
    const low = guard.deadlineAfter(before, 10) +| watchdog_grace_ms;
    const high = guard.deadlineAfter(after, 10) +| watchdog_grace_ms;
    try std.testing.expect(compare_read_deadline_ms >= low);
    try std.testing.expect(compare_read_deadline_ms <= high);
    try std.testing.expectEqual(compare_read_deadline_ms, watchdog_deadline_ms.load(.seq_cst));
    output_owner.store(owner_none, .seq_cst);
    const bare_before = guard.nowMs();
    const bare = runCheckConfig(a, .{ .check_config = "" }, "eessi-arch-guard");
    const bare_after = guard.nowMs();
    try std.testing.expect(bare == 0 or bare == 1 or bare == 2);
    const bare_low = guard.deadlineAfter(bare_before, default_timeout) +| watchdog_grace_ms;
    const bare_high = guard.deadlineAfter(bare_after, default_timeout) +| watchdog_grace_ms;
    try std.testing.expect(compare_read_deadline_ms >= bare_low);
    try std.testing.expect(compare_read_deadline_ms <= bare_high);
}

test "loadCompareFile reads a regular file and refuses a symlink or a non-regular file" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-compare-config");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/other.conf", .{base});
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
    try sys.writeAll(fd, "timeout = 15\n\n[[env]]\nset.UCX_TLS = rc,sm,self\n");
    sys.close(fd);
    const loaded = loadCompareFile(a, path);
    try std.testing.expect(loaded.message == null);
    try std.testing.expectEqualStrings("15", loaded.config.settings.?.get("timeout").?);
    try std.testing.expectEqual(@as(usize, 1), loaded.config.env_rules.len);
    try std.testing.expectEqualStrings("UCX_TLS", loaded.config.env_rules[0].sets[0].name);
    try std.testing.expectEqualStrings("rc,sm,self", loaded.config.env_rules[0].sets[0].value);
    const missing = loadCompareFile(a, "/nonexistent/eessi-arch-guard.conf");
    try std.testing.expect(missing.message != null);
    try std.testing.expect(std.mem.find(u8, missing.message.?, "cannot read") != null);
    const directory = loadCompareFile(a, base);
    try std.testing.expect(directory.message != null);
    try std.testing.expect(std.mem.find(u8, directory.message.?, "not a regular file") != null);
    const fifo = try std.fmt.allocPrint(a, "{s}/fifo.conf", .{base});
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.mknodat(fsx.cwd, (try sys.z(&zb, fifo)).ptr, 0o010000 | 0o600, 0)));
    const piped = loadCompareFile(a, fifo);
    try std.testing.expect(piped.message != null);
    try std.testing.expect(std.mem.find(u8, piped.message.?, "not a regular file") != null);
    const link = try std.fmt.allocPrint(a, "{s}/link.conf", .{base});
    var ztarget: [sys.path_max:0]u8 = undefined;
    var zlink: [sys.path_max:0]u8 = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.symlinkat((try sys.z(&ztarget, path)).ptr, fsx.cwd, (try sys.z(&zlink, link)).ptr)));
    const linked = loadCompareFile(a, link);
    try std.testing.expect(linked.message != null);
    try std.testing.expect(std.mem.find(u8, linked.message.?, "is a symlink") != null);
    const blank = loadCompareFile(a, "");
    try std.testing.expectEqualStrings("--compare-config needs one configuration file", blank.message.?);

    var env: envmap.Map = .empty;
    try env.put(a, "EESSI_SOFTWARE_SUBDIR", "x86_64/amd/zen2");
    const d: guard.DryRunDecision = .{
        .kind = .noop,
        .was_cpu = "x86_64/amd/zen2",
        .now_cpu = "x86_64/amd/zen2",
        .detail = "target already matches this node",
    };
    const plain = try outcomeForRules(a, env, d, &.{}, false, true);
    const ruled = try outcomeForRules(a, env, d, loaded.config.env_rules, false, true);
    const diffs = try compare.diffDecision(a, d, plain.changes, d, ruled.changes, false);
    try std.testing.expectEqual(@as(usize, 1), diffs.len);
    try std.testing.expectEqualStrings("env.UCX_TLS", diffs[0].field);
    try std.testing.expectEqualStrings("rc,sm,self", diffs[0].file.?);
}

test "runCompare arms the watchdog before reading FILE" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const prior_gate = emergency_gate;
    const prior_status = emergency_gate_status;
    const prior_deadline = watchdog_deadline_ms.load(.seq_cst);
    const prior_owner = output_owner.load(.seq_cst);
    const prior_read = compare_read_deadline_ms;
    defer {
        emergency_gate = prior_gate;
        emergency_gate_status = prior_status;
        watchdog_deadline_ms.store(prior_deadline, .seq_cst);
        output_owner.store(prior_owner, .seq_cst);
        compare_read_deadline_ms = prior_read;
    }
    watchdog_deadline_ms.store(std.math.maxInt(i64), .seq_cst);
    compare_read_deadline_ms = std.math.maxInt(i64);
    const env: envmap.Map = .empty;
    var ctx: guard.Ctx = .{ .arena = a, .env = env, .strict = false, .self_exe = "" };
    const before = guard.nowMs();
    const status = runCompare(a, .{ .compare_config = "/nonexistent/eessi-arch-guard-compare.conf" }, env, "eessi-arch-guard", &ctx);
    const after = guard.nowMs();
    try std.testing.expectEqual(@as(u8, 2), status);
    try std.testing.expect(compare_read_deadline_ms != std.math.maxInt(i64));
    const low = guard.deadlineAfter(before, default_timeout) +| watchdog_grace_ms;
    const high = guard.deadlineAfter(after, default_timeout) +| watchdog_grace_ms;
    try std.testing.expect(compare_read_deadline_ms >= low);
    try std.testing.expect(compare_read_deadline_ms <= high);
    try std.testing.expectEqual(compare_read_deadline_ms, watchdog_deadline_ms.load(.seq_cst));
}

test "runCompare moves the watchdog to the sum of the two limits" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const base = try @import("scratch_test.zig").alloc(a, "eag-compare-watchdog");
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(fsx.cwd, (try sys.z(&zb, base)).ptr, 0o700);
    defer fsx.deleteTree(a, fsx.cwd, base) catch {};
    const path = try std.fmt.allocPrint(a, "{s}/other.conf", .{base});
    const fd = try sys.openat(fsx.cwd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, 0o600);
    // The file says 15. --timeout replaces timeout in both configurations, so the sum is 20.
    try sys.writeAll(fd, "timeout = 15\n");
    sys.close(fd);
    const prior_gate = emergency_gate;
    const prior_status = emergency_gate_status;
    const prior_deadline = watchdog_deadline_ms.load(.seq_cst);
    const prior_owner = output_owner.load(.seq_cst);
    const prior_read = compare_read_deadline_ms;
    defer {
        emergency_gate = prior_gate;
        emergency_gate_status = prior_status;
        watchdog_deadline_ms.store(prior_deadline, .seq_cst);
        output_owner.store(prior_owner, .seq_cst);
        compare_read_deadline_ms = prior_read;
    }
    watchdog_deadline_ms.store(std.math.maxInt(i64), .seq_cst);
    compare_read_deadline_ms = std.math.maxInt(i64);
    const env: envmap.Map = .empty;
    var ctx: guard.Ctx = .{ .arena = a, .env = env, .strict = false, .self_exe = "" };
    const before = guard.nowMs();
    const status = runCompare(a, .{ .compare_config = path, .timeout = "10" }, env, "eessi-arch-guard", &ctx);
    const after = guard.nowMs();
    try std.testing.expectEqual(@as(u8, 0), status);
    const early_low = guard.deadlineAfter(before, 10) +| watchdog_grace_ms;
    const early_high = guard.deadlineAfter(after, 10) +| watchdog_grace_ms;
    try std.testing.expect(compare_read_deadline_ms >= early_low);
    try std.testing.expect(compare_read_deadline_ms <= early_high);
    const got = watchdog_deadline_ms.load(.seq_cst);
    const sum_low = guard.deadlineAfter(before, 20) +| watchdog_grace_ms;
    const sum_high = guard.deadlineAfter(after, 20) +| watchdog_grace_ms;
    try std.testing.expect(got >= sum_low);
    try std.testing.expect(got <= sum_high);
}

test "parseEnvRules and applyEnvRules match CPU and accel globs safely" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const conf =
        \\timeout = 12
        \\syslog = local
        \\
        \\[[env]]
        \\target = x86_64/amd/*
        \\set.UCX_TLS = "rc,sm,self"
        \\set.SLURM_JOB_ID = forbidden
        \\unset = OMPI_MCA_btl_openib_allow_ib
        \\
        \\[[env]]
        \\accel = nvidia/cc9*
        \\set.NCCL_NET_GDR_LEVEL = PIX
    ;

    var bad: std.ArrayList([]const u8) = .empty;
    const settings = try parseConfigBytes(a, conf, &bad);
    try std.testing.expectEqualStrings("12", settings.get("timeout").?);
    try std.testing.expect(settings.get("target") == null);

    const rules = try parseEnvRules(a, conf);
    try std.testing.expectEqual(@as(usize, 2), rules.len);

    var env: envmap.Map = .empty;
    try env.put(a, "EESSI_SOFTWARE_SUBDIR", "x86_64/amd/zen4");
    try env.put(a, "EESSI_ACCEL_SUBDIR", "nvidia/cc90");
    try env.put(a, "OMPI_MCA_btl_openib_allow_ib", "1");

    var out: guard.Outcome = .{ .kind = .noop };
    try applyEnvRules(a, rules, &out, env, false, true);
    try std.testing.expectEqualStrings("rc,sm,self", out.changes.get("UCX_TLS").?.?);
    try std.testing.expectEqualStrings("PIX", out.changes.get("NCCL_NET_GDR_LEVEL").?.?);
    try std.testing.expect(out.changes.get("OMPI_MCA_btl_openib_allow_ib").? == null);
    try std.testing.expect(!out.changes.contains("SLURM_JOB_ID"));
}

test "a prolog rule line past the Slurm read is skipped and an earlier rule stays" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const export_exact_n = text.prolog_line_max - ("export ".len + "V".len + 1 + 1);
    const exact = try a.alloc(u8, export_exact_n);
    @memset(exact, 'x');
    const over = try a.alloc(u8, export_exact_n + 1);
    @memset(over, 'y');
    const sub_over = try a.alloc(u8, export_exact_n + 1);
    @memset(sub_over, 's');
    const long_unset = try a.alloc(u8, text.prolog_line_max - ("unset ".len + 1) + 1);
    long_unset[0] = 'U';
    @memset(long_unset[1..], 'A');
    const conf = try std.fmt.allocPrint(a, "[[env]]\ntarget = x86_64/amd/*\nset.KEEP = yes\nset.V = {s}\nset.W = {s}\nset.EESSI_SOFTWARE_SUBDIR = {s}\nunset = {s},SHORT\n", .{ exact, over, sub_over, long_unset });
    const rules = try parseEnvRules(a, conf);

    var env: envmap.Map = .empty;
    try env.put(a, "EESSI_SOFTWARE_SUBDIR", "x86_64/amd/zen4");
    try env.put(a, "SHORT", "1");
    try env.put(a, "W", "short");
    try env.put(a, long_unset, "1");

    var bound: guard.Outcome = .{ .kind = .reloaded };
    try bound.changes.put(a, "LOADEDMODULES", "EESSI/2025.06");
    try applyEnvRules(a, rules, &bound, env, false, true);
    try std.testing.expectEqualStrings("EESSI/2025.06", bound.changes.get("LOADEDMODULES").?.?);
    try std.testing.expectEqualStrings("yes", bound.changes.get("KEEP").?.?);
    try std.testing.expectEqualStrings(exact, bound.changes.get("V").?.?);
    try std.testing.expect(!bound.changes.contains("W"));
    try std.testing.expect(!bound.changes.contains("EESSI_SOFTWARE_SUBDIR"));
    try std.testing.expect(bound.changes.get("SHORT").? == null);
    try std.testing.expect(!bound.changes.contains(long_unset));
    const body = try envmap.render(a, bound.changes, null, false, false);
    try std.testing.expect(std.mem.find(u8, body, "export LOADEDMODULES=EESSI/2025.06\n") != null);
    try std.testing.expect(std.mem.find(u8, body, "export KEEP=yes\n") != null);
    try std.testing.expect(std.mem.find(u8, body, "unset SHORT\n") != null);
    const at = std.mem.find(u8, body, "export V=").?;
    const nl = std.mem.findScalar(u8, body[at..], '\n').?;
    try std.testing.expectEqual(text.prolog_line_max, nl + 1);

    var loose: guard.Outcome = .{ .kind = .reloaded };
    try applyEnvRules(a, rules, &loose, env, false, false);
    try std.testing.expectEqualStrings(over, loose.changes.get("W").?.?);
    try std.testing.expectEqualStrings(sub_over, loose.changes.get("EESSI_SOFTWARE_SUBDIR").?.?);
    try std.testing.expect(loose.changes.get(long_unset).? == null);
    try std.testing.expectError(error.LineTooLong, envmap.render(a, loose.changes, null, false, false));
    const shell = try envmap.render(a, loose.changes, null, true, false);
    try std.testing.expect(std.mem.find(u8, shell, over) != null);
    const doc = try jsonout.decisionView(a, loose, env, false, false, false, 0);
    const rendered = try json.dumps(a, doc, 0, true);
    try std.testing.expect(std.mem.find(u8, rendered, sub_over) != null);
}

test "submitTarget requires agreeing site mappings" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var settings: Settings = .empty;
    try settings.put(a, "submit_target.partition.cpu", "x86_64/amd/zen4");
    try settings.put(a, "submit_target.constraint.zen4", "x86_64/amd/zen4");
    try settings.put(a, "submit_target.constraint.zen2", "x86_64/amd/zen2");
    var why: []const u8 = "";
    try std.testing.expectEqualStrings("x86_64/amd/zen4", submitTarget(a, settings, "cpu", "zen4", &why).?);
    try std.testing.expect(submitTarget(a, settings, "cpu", "zen2", &why) == null);
    try std.testing.expect(std.mem.indexOf(u8, why, "different targets") != null);
    try std.testing.expect(submitTarget(a, settings, "cp", "", &why) == null);
    try std.testing.expectEqualStrings("site config has no submit_target.partition.cp mapping; nearest known partition is submit_target.partition.cpu", why);
    try std.testing.expect(submitTarget(a, settings, "cpu", "zen", &why) == null);
    try std.testing.expectEqualStrings("site config has no submit_target.constraint.zen mapping; nearest known constraint is submit_target.constraint.zen4", why);
    try settings.put(a, "submit_target.partition.blank", "");
    try std.testing.expect(submitTarget(a, settings, "blank", "", &why) == null);
    try std.testing.expectEqualStrings("site config has no submit_target.partition.blank mapping; nearest known partition is submit_target.partition.blank", why);
}

test "renderCheckSubmitJson is schema_version 1" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const missing = [_][]const u8{"OnlyOther/1.0"};
    const absent = try renderCheckSubmitJson(a, 1, "cpu", "zen4", "x86_64/amd/zen4", 2, &missing, null);
    try std.testing.expectEqualStrings(
        "{\"constraint\": \"zen4\", \"exit\": 1, \"exit_semantic\": \"missing\", \"kind\": \"check-submit\", \"loaded\": 2, \"message\": null, \"missing\": [\"OnlyOther/1.0\"], \"partition\": \"cpu\", \"schema_version\": 1, \"target\": \"x86_64/amd/zen4\"}\n",
        absent,
    );
    const invalid = try renderCheckSubmitJson(a, 2, "", "", null, null, &.{}, "--partition needs one safe partition name");
    try std.testing.expectEqualStrings(
        "{\"constraint\": null, \"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-submit\", \"loaded\": null, \"message\": \"--partition needs one safe partition name\", \"missing\": [], \"partition\": null, \"schema_version\": 1, \"target\": null}\n",
        invalid,
    );
}

test "writeSubmitFile reports the errno of a failed write without the file name" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("[Errno 28] No space left on device", writeSubmitFile(a, "/dev/full", "x").?);
}

test "writeSubmitFile reports the errno of a failed open with the file name" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const path = "/nonexistent-eessi-arch-guard-dir/planner.yml";
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory: '" ++ path ++ "'", writeSubmitFile(a, path, "x").?);
}

test "writeSubmitFile writes the file name in repr form" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings(
        "[Errno 2] No such file or directory: \"/nonexistent-eessi-arch-guard-dir/it's\"",
        writeSubmitFile(a, "/nonexistent-eessi-arch-guard-dir/it's", "x").?,
    );
}

test "makeSubmitDir reports the errno of a failed mkdtemp" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var why: []const u8 = "";
    try std.testing.expect(makeSubmitDir(a, "/nonexistent-eessi-arch-guard-dir", &why) == null);
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory", why);
}

test "inventoryModules deduplicates .lua and non-.lua module entries" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const env: envmap.Map = .empty;
    var why: []const u8 = "";
    const work = submitWorkDir(a, env, &why).?;
    defer fsx.deleteTree(a, fsx.cwd, work) catch {};
    const mod_dir = try std.fs.path.join(a, &.{ work, "R" });
    var zb: [sys.path_max:0]u8 = undefined;
    _ = linux.mkdirat(linux.AT.FDCWD, (try sys.z(&zb, mod_dir)).ptr, 0o755);
    for ([_][]const u8{ "4.4.2", "4.4.2.lua" }) |name| {
        const p = try std.fs.path.join(a, &.{ mod_dir, name });
        try std.testing.expect(writeSubmitFile(a, p, "-- mod\n") == null);
    }
    const items = inventoryModules(a, work);
    try std.testing.expectEqual(@as(usize, 1), items.len);
    try std.testing.expectEqualStrings("R/4.4.2", items[0]);
}

test "renderDryRunText and renderDryRunJson format a decision summary" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const mods = [_][]const u8{ "R/4.4.2", "GCC/13.2.0" };
    const report: DryRunReport = .{
        .mode = "prolog",
        .strict = false,
        .announce = true,
        .config_path = "/etc/eessi-arch-guard.conf",
        .config_status = "loaded",
        .config_warning = null,
        .chain_path = "/etc/slurm/task_prolog.site",
        .chain_source = "config",
        .chain_status = "valid",
        .timeout = 15.0,
        .syslog_text = null,
        .syslog_all = false,
        .syslog_pen = "32473",
        .job_id = "42",
        .step_id = "0",
        .local_id = "0",
        .cache_path = "/tmp/cache",
        .cache_hit = false,
        .cached_kind = null,
        .decision = .{
            .kind = .reloaded,
            .was_cpu = "x86_64/amd/zen4",
            .now_cpu = "x86_64/amd/zen2",
            .eessi = "EESSI/2025.06",
            .modules = &mods,
            .marker = "x86_64/amd/zen4->x86_64/amd/zen2",
            .message = "eessi-arch-guard: would reload modules for x86_64/amd/zen2 (loaded for x86_64/amd/zen4)",
        },
        .exit_code = 0,
    };
    const txt = try renderDryRunText(a, report);
    try std.testing.expect(std.mem.find(u8, txt, "config: /etc/eessi-arch-guard.conf (loaded)\n") != null);
    try std.testing.expect(std.mem.find(u8, txt, "chain: /etc/slurm/task_prolog.site (config, valid)\n") != null);
    try std.testing.expect(std.mem.find(u8, txt, "timeout: 15\n") != null);
    try std.testing.expect(std.mem.find(u8, txt, "decision: reloaded\n") != null);
    try std.testing.expect(std.mem.find(u8, txt, "modules: R/4.4.2 GCC/13.2.0\n") != null);
    const js = try renderDryRunJson(a, report);
    try std.testing.expect(std.mem.find(u8, js, "\"schema_version\"") != null);
    try std.testing.expect(std.mem.find(u8, js, "\"kind\"") != null);
    try std.testing.expect(std.mem.find(u8, js, "decision") != null);
    try std.testing.expect(std.mem.find(u8, js, "R/4.4.2") != null);
    try std.testing.expect(std.mem.find(u8, js, "GCC/13.2.0") != null);
    try std.testing.expect(std.mem.find(u8, js, "\"exit\": 0") != null);
    try std.testing.expect(std.mem.endsWith(u8, js, "\n"));
}

test "oneLineField replaces invalid UTF-8 bytes with question marks" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("x86_64/?/zen4", try oneLineField(a, "x86_64/\xff/zen4"));
    try std.testing.expectEqualStrings("job??1", try oneLineField(a, "job\xe2\x821"));
}

test "localTaskZero reads the first SLURM_LOCALID" {
    const first = [_:null]?[*:0]const u8{ "PATH=/bin", "SLURM_LOCALID=0", "SLURM_LOCALID=3" };
    const other = [_:null]?[*:0]const u8{"SLURM_LOCALID=3"};
    const blank = [_:null]?[*:0]const u8{"SLURM_LOCALID="};
    const unset = [_:null]?[*:0]const u8{"PATH=/bin"};
    try std.testing.expect(localTaskZero(&first));
    try std.testing.expect(!localTaskZero(&other));
    try std.testing.expect(!localTaskZero(&blank));
    try std.testing.expect(localTaskZero(&unset));
}

test "pyFloat follows Python's float()" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqual(@as(?f64, 1000.0), pyFloat(a, " 1_000 "));
    try std.testing.expectEqual(@as(?f64, 0.5), pyFloat(a, ".5"));
    try std.testing.expectEqual(@as(?f64, 5.0), pyFloat(a, "5."));
    try std.testing.expectEqual(@as(?f64, 2e3), pyFloat(a, "+2E3"));
    try std.testing.expect(std.math.isInf(pyFloat(a, "-Infinity").?));
    try std.testing.expectEqual(@as(?f64, 3.0), pyFloat(a, "\xd9\xa3"));
    try std.testing.expectEqual(@as(?f64, 10.5), pyFloat(a, "\xef\xbc\x91\xef\xbc\x90.\xe0\xa5\xab"));
    try std.testing.expectEqual(@as(?f64, 100.0), pyFloat(a, " 1_\xd9\xa0\xd9\xa0\xc2\xa0"));
    try std.testing.expect(pyFloat(a, "\xc2\xb2") == null);
    try std.testing.expect(pyFloat(a, "\xd9\xa3\xff") == null);
    try std.testing.expect(pyFloat(a, "1__0") == null);
    try std.testing.expect(pyFloat(a, "_1") == null);
    try std.testing.expect(pyFloat(a, "1e") == null);
    try std.testing.expect(pyFloat(a, ".") == null);
    try std.testing.expect(pyFloat(a, "0x10") == null);
    try std.testing.expect(pyFloat(a, "\x1c5") == null);
    try std.testing.expect(pyFloat(a, "5\x1f") == null);
    try std.testing.expect(pyFloat(a, " \x1e 5") == null);
    try std.testing.expectEqual(@as(?f64, 5.0), pyFloat(a, "\x0b5\x0c\u{a0}"));
    try std.testing.expect(parseTimeout(a, "inf") == null);
    try std.testing.expect(parseTimeout(a, "0") == null);
    try std.testing.expect(parseTimeout(a, "2147483.648") == null);
    try std.testing.expect(parseTimeout(a, "9223372036") == null);
    try std.testing.expectEqual(@as(?f64, 2147483.647), parseTimeout(a, "2147483.647"));
}

test "parseConfigBytes keeps other keys after a bad value" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var bad: std.ArrayList([]const u8) = .empty;
    const s = try parseConfigBytes(a, "# c\r\nchain = /bin/true\ntimeout=\xff\n \nnoeq\n=x\ntimeout = 30\r", &bad);
    try std.testing.expectEqualStrings("/bin/true", s.get("chain").?);
    try std.testing.expectEqualStrings("30", s.get("timeout").?);
    try std.testing.expectEqual(@as(usize, 1), bad.items.len);
}

fn expectNormPath(gpa: Allocator, path: []const u8, want: []const u8) !void {
    const got = try fsx.normPath(gpa, path);
    defer gpa.free(got);
    try std.testing.expectEqualStrings(want, got);
}

test "normPath follows posixpath.normpath" {
    const cases = [_][2][]const u8{
        .{ "", "." },               .{ "/", "/" },             .{ "//", "//" },
        .{ "///", "/" },            .{ "//a/b", "//a/b" },     .{ "///a//b/", "/a/b" },
        .{ "/a/./b/../c", "/a/c" }, .{ "/..", "/" },           .{ "/../a", "/a" },
        .{ "a/../..", ".." },       .{ "../a/..", ".." },      .{ "./", "." },
        .{ "a/b/../../..", ".." },  .{ "/a/b/../../..", "/" }, .{ "//./x/../y", "//y" },
        .{ "a//b/./c/", "a/b/c" },
    };
    for (cases) |c| try expectNormPath(std.testing.allocator, c[0], c[1]);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, expectNormPath, .{ "/a/./b/../c", "/a/c" });
}

/// Leave the working directory removed, for a test; `restore` puts it back.
pub const RemovedCwd = struct {
    here_z: [sys.path_max:0]u8,

    /// Record the working directory, then remove the directory the process is in.
    pub fn enter() !RemovedCwd {
        var self: RemovedCwd = undefined;
        var buf: [sys.path_max]u8 = undefined;
        const here = try fsx.realpath(fsx.cwd, ".", &buf);
        _ = try sys.z(&self.here_z, here);
        var root_buf: [sys.path_max]u8 = undefined;
        const scratch_root = try @import("scratch_test.zig").root(&root_buf);
        var gone_buf: [sys.path_max]u8 = undefined;
        const gone = try std.fmt.bufPrint(&gone_buf, "{s}/eag-removed-cwd-{d}", .{ scratch_root, linux.getpid() });
        var gone_z_buf: [sys.path_max:0]u8 = undefined;
        const gone_z = try sys.z(&gone_z_buf, gone);
        try std.testing.expectEqual(@as(usize, 0), linux.mkdirat(fsx.cwd, gone_z.ptr, 0o700));
        try std.testing.expectEqual(@as(usize, 0), linux.chdir(gone_z.ptr));
        try sys.unlinkat(fsx.cwd, gone, linux.AT.REMOVEDIR);
        return self;
    }

    /// Return to the working directory `enter` recorded.
    pub fn restore(self: *RemovedCwd) void {
        _ = linux.chdir(&self.here_z);
    }
};

fn expectConfigBeside(gpa: Allocator, invoked: []const u8, want: []const u8) !void {
    const got = try configBeside(gpa, invoked);
    defer gpa.free(got);
    try std.testing.expectEqualStrings(want, got);
}

test "configBeside is the config in the directory of the normalized path" {
    const t = std.testing.allocator;
    try expectConfigBeside(t, "/usr/local/bin/eessi-arch-guard", "/usr/local/bin/eessi-arch-guard.conf");
    try expectConfigBeside(t, "/eessi-arch-guard", "/eessi-arch-guard.conf");
    try expectConfigBeside(t, "//eessi-arch-guard", "//eessi-arch-guard.conf");
    try expectConfigBeside(t, "/opt/./x/../bin//eessi-arch-guard", "/opt/bin/eessi-arch-guard.conf");
    var buf: [sys.path_max]u8 = undefined;
    const cwd = try fsx.realpath(fsx.cwd, ".", &buf);
    const want = try std.mem.concat(t, u8, &.{ cwd, "/link/eessi-arch-guard.conf" });
    defer t.free(want);
    try expectConfigBeside(t, "./link/eessi-arch-guard", want);
    try std.testing.checkAllAllocationFailures(t, expectConfigBeside, .{ "link/../link/eessi-arch-guard", want });
}

test "configBeside reports a removed working directory for a relative path" {
    var gone = try RemovedCwd.enter();
    defer gone.restore();
    try std.testing.expectError(error.NotFound, configBeside(std.testing.allocator, "bin/eessi-arch-guard"));
    const abs = try configBeside(std.testing.allocator, "/opt/bin/eessi-arch-guard");
    defer std.testing.allocator.free(abs);
    try std.testing.expectEqualStrings("/opt/bin/eessi-arch-guard.conf", abs);
}

test "extendModuleRoots follows EESSI-extend's user and project prefixes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tail = "/versions/2026.06/software/linux/x86_64/amd/zen4/modules/all";

    var env: envmap.Map = .empty;
    try env.put(arena, "EESSI_VERSION", "2026.06");
    try env.put(arena, "HOME", "/home/alice");
    var roots = extendModuleRoots(arena, env, "linux", "x86_64/amd/zen4");
    try std.testing.expectEqual(@as(usize, 1), roots.len);
    try std.testing.expectEqualStrings("/home/alice/eessi" ++ tail, roots[0]);

    // A project prefix alone is not a user prefix, but EESSI-extend then uses no default.
    try env.put(arena, "EESSI_PROJECT_INSTALL", "/p");
    roots = extendModuleRoots(arena, env, "linux", "x86_64/amd/zen4");
    try std.testing.expectEqual(@as(usize, 1), roots.len);
    try std.testing.expectEqualStrings("/p" ++ tail, roots[0]);

    try env.put(arena, "EESSI_USER_INSTALL", "/u");
    roots = extendModuleRoots(arena, env, "linux", "x86_64/amd/zen4");
    try std.testing.expectEqual(@as(usize, 2), roots.len);
    try std.testing.expectEqualStrings("/u" ++ tail, roots[0]);
    try std.testing.expectEqualStrings("/p" ++ tail, roots[1]);

    // Set but empty is a user prefix to EESSI-extend: no default, nothing read for it.
    try env.put(arena, "EESSI_USER_INSTALL", "");
    roots = extendModuleRoots(arena, env, "linux", "x86_64/amd/zen4");
    try std.testing.expectEqual(@as(usize, 1), roots.len);
    try std.testing.expectEqualStrings("/p" ++ tail, roots[0]);

    try env.put(arena, "EESSI_VERSION", "../x");
    try std.testing.expectEqual(@as(usize, 0), extendModuleRoots(arena, env, "linux", "x86_64/amd/zen4").len);
}

test "osErrorText uses standard strerror descriptions for any errno" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("[Errno 2] No such file or directory: '/missing'", osErrorText(a, .NOENT, "/missing"));
    try std.testing.expectEqualStrings("[Errno 36] File name too long: '/long'", osErrorText(a, .NAMETOOLONG, "/long"));
    try std.testing.expectEqualStrings("[Errno 30] Read-only file system: '/ro'", osErrorText(a, .ROFS, "/ro"));
    try std.testing.expectEqualStrings("[Errno 28] No space left on device: '/full'", osErrorText(a, .NOSPC, "/full"));
}

test "configReadWarning formats sys.Error with Python quoting and keeps non-sys errors" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const saved = sys.last_errno;
    defer sys.last_errno = saved;

    sys.last_errno = .ACCES;
    try std.testing.expectEqualStrings(
        "eessi-arch-guard: config ignored: [Errno 13] Permission denied: \"/etc/it's\\udcff.conf\"",
        configReadWarning(a, "/etc/it's\xff.conf", error.AccessDenied).?,
    );
    sys.last_errno = .PERM;
    try std.testing.expectEqualStrings(
        "eessi-arch-guard: config ignored: [Errno 1] Operation not permitted: '/etc/a\\'b\"c'",
        configReadWarning(a, "/etc/a'b\"c", error.AccessDenied).?,
    );
    try std.testing.expectEqualStrings(
        "eessi-arch-guard: config ignored: /etc/it's.conf: StreamTooLong",
        configReadWarning(a, "/etc/it's.conf", error.StreamTooLong).?,
    );
}

test "osErrorText and configUntrusted match Python repr quoting" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const path = "/nonexistent/it's\nconf";
    try std.testing.expectEqualStrings(
        "[Errno 2] No such file or directory: \"/nonexistent/it's\\nconf\"",
        osErrorText(a, .NOENT, path),
    );
    try std.testing.expectEqualStrings(
        "/nonexistent/it's\nconf ([Errno 2] No such file or directory: \"/nonexistent/it's\\nconf\")",
        configUntrusted(a, path).?,
    );
    try std.testing.expectEqualStrings(
        "[Errno 2] No such file or directory: '/nonexistent/a\\'b\"c\\nconf'",
        osErrorText(a, .NOENT, "/nonexistent/a'b\"c\nconf"),
    );
    const unknown_999: linux.E = @fromBackingInt(@as(u16, 999));
    try std.testing.expectEqualStrings(
        "[Errno 999] Unknown error 999: \"/nonexistent/it's\\nconf\"",
        osErrorText(a, unknown_999, path),
    );
}

test "formatEmergencyLine truncates long detail and replaces invalid UTF-8" {
    var buf: [2048]u8 = undefined;
    const long: [520]u8 = @splat('x');
    const got = formatEmergencyLine(&buf, "OSError", &long);
    try std.testing.expectEqual(@as(usize, 500), got.len);
    try std.testing.expect(std.mem.startsWith(u8, got, "eessi-arch-guard: skipped, OSError: "));
    try std.testing.expect(std.mem.endsWith(u8, got, "..."));

    const bad = formatEmergencyLine(&buf, "OSError", "bad\xff\nmsg\x7f  ");
    try std.testing.expectEqualStrings("eessi-arch-guard: skipped, OSError: bad? msg", bad);
}

test "the watchdog sleeps to its deadline and sees a deadline moved earlier" {
    var near: std.atomic.Value(i64) = .init(guard.nowMs() + 150);
    const started = guard.nowMs();
    sleepUntil(&near);
    try std.testing.expect(guard.nowMs() - started >= 150);

    // A deadline a minute away, moved into the past while the thread sleeps.
    var far: std.atomic.Value(i64) = .init(guard.nowMs() + 60_000);
    const sleeper = try std.Thread.spawn(.{}, sleepUntil, .{&far});
    const moved = guard.nowMs();
    far.store(moved, .seq_cst);
    sleeper.join();
    try std.testing.expect(guard.nowMs() - moved < 50 * watchdog_slice_ms);
}

test "the watchdog deadline is the grace after the time limit" {
    defer watchdog_deadline_ms.store(std.math.maxInt(i64), .seq_cst);
    setWatchdogDeadline(1_000);
    try std.testing.expectEqual(1_000 + watchdog_grace_ms, watchdog_deadline_ms.load(.seq_cst));
    setWatchdogDeadline(std.math.maxInt(i64));
    try std.testing.expectEqual(std.math.maxInt(i64), watchdog_deadline_ms.load(.seq_cst));
}

test "writableNow is false for a full pipe only" {
    var fds: [2]i32 = undefined;
    try std.testing.expectEqual(linux.E.SUCCESS, linux.errno(linux.pipe2(&fds, .{ .NONBLOCK = true })));
    defer sys.close(fds[0]);
    defer sys.close(fds[1]);
    try std.testing.expect(writableNow(fds[1]));
    const block: [4096]u8 = @splat('x');
    while (linux.errno(linux.write(fds[1], &block, block.len)) == .SUCCESS) {}
    try std.testing.expect(!writableNow(fds[1]));
}

test "the first thread to take the output keeps it" {
    defer output_owner.store(owner_none, .seq_cst);
    output_owner.store(owner_none, .seq_cst);
    try std.testing.expect(takeOutput(owner_main));
    try std.testing.expect(takeOutput(owner_main));
    try std.testing.expect(!takeOutput(owner_watchdog));
    output_owner.store(owner_none, .seq_cst);
    try std.testing.expect(takeOutput(owner_watchdog));
    try std.testing.expect(takeOutput(owner_watchdog));
    try std.testing.expect(!takeOutput(owner_main));
}
