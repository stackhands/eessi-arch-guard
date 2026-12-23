//! The two site tools: `--check-mount` says whether the EESSI repository is on
//! a CernVM-FS mount and whether the site module directory precedes the EESSI
//! one on MODULEPATH; `--check-revision` reads the client revision from
//! `cvmfs_config stat` output and compares it with a minimum. Neither changes
//! the environment or a mount.
const std = @import("std");
const linux = std.os.linux;
const common = @import("zig_common");
const text = @import("text.zig");
const envmap = @import("envmap.zig");
const jsonline = @import("jsonline.zig");

const sys = common.sys;
const fsx = common.fsx;
const Allocator = std.mem.Allocator;
const cli = common.cli;

pub const default_repo = "/cvmfs/software.eessi.io";
pub const default_mountinfo = "/proc/self/mountinfo";
/// The largest `cvmfs_config stat` output that is read.
pub const stat_read_max: usize = 1 << 20;
/// The largest mountinfo that is read.
pub const mountinfo_read_max: usize = 64 << 20;

/// Why a file could not be read: the text after "cannot read PATH: ".
pub const ReadFailure = []const u8;

/// The contents of a regular file. A FIFO or directory is refused before a
/// read, so a hostile path cannot block the tool. `failure` receives the
/// reason when the result is null.
pub fn readRegular(arena: Allocator, path: []const u8, max: usize, failure: *ReadFailure) ?[]u8 {
    const fd = fsx.openReadOnlyNoAtime(fsx.cwd, path, true) catch |err| {
        failure.* = sys.describe(err);
        return null;
    };
    defer sys.close(fd);
    defer fsx.adviseDontNeed(fd);
    const st = fsx.fstat(fd) catch |err| {
        failure.* = sys.describe(err);
        return null;
    };
    if (!st.isReg()) {
        failure.* = "not a regular file";
        return null;
    }
    return fsx.readAll(arena, fd, max) catch |err| {
        failure.* = if (err == error.StreamTooLong)
            "file too large"
        else if (sys.asError(err)) |se| sys.describe(se) else "out of memory";
        return null;
    };
}

/// Lexical path normalization. Surrounding whitespace is removed, a NUL byte
/// ends the path (as the kernel's C string does), `.` and empty components
/// are dropped, and `..` pops a component. Repeated slashes collapse and a
/// trailing slash is dropped. `/` stays `/`. A relative path keeps a leading
/// `..` when it cannot be popped.
pub fn norm(arena: Allocator, path: []const u8) Allocator.Error![]const u8 {
    var stripped = common.pytext.pyStrip(path);
    if (std.mem.indexOfScalar(u8, stripped, 0)) |nul| stripped = stripped[0..nul];
    if (stripped.len == 0) return "";
    const absolute = stripped[0] == '/';
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, stripped, '/');
    while (it.next()) |comp| {
        if (comp.len == 0 or std.mem.eql(u8, comp, ".")) continue;
        if (std.mem.eql(u8, comp, "..")) {
            if (parts.items.len == 0) {
                if (!absolute) try parts.append(arena, "..");
                continue;
            }
            if (!absolute and std.mem.eql(u8, parts.items[parts.items.len - 1], "..")) {
                try parts.append(arena, "..");
            } else {
                parts.items.len -= 1;
            }
            continue;
        }
        try parts.append(arena, comp);
    }
    if (parts.items.len == 0) return if (absolute) "/" else ".";
    var out: std.ArrayList(u8) = .empty;
    if (absolute) {
        for (parts.items) |comp| {
            try out.append(arena, '/');
            try out.appendSlice(arena, comp);
        }
    } else {
        for (parts.items, 0..) |comp, i| {
            if (i != 0) try out.append(arena, '/');
            try out.appendSlice(arena, comp);
        }
    }
    return out.items;
}

fn covers(target: []const u8, path: []const u8) bool {
    return std.mem.eql(u8, target, "/") or std.mem.eql(u8, path, target) or
        (path.len > target.len and std.mem.startsWith(u8, path, target) and path[target.len] == '/');
}

/// `child` is a directory strictly below `parent` (not `parent` itself).
fn strictlyUnder(parent: []const u8, child: []const u8) bool {
    if (!(child.len > parent.len and std.mem.startsWith(u8, child, parent))) return false;
    if (std.mem.eql(u8, parent, "/")) return true;
    return child[parent.len] == '/';
}

fn cvmfsKind(arena: Allocator, fstype: []const u8, source: []const u8) Allocator.Error!?[]const u8 {
    if (std.mem.eql(u8, fstype, "fuse.cvmfs")) return fstype;
    if (std.mem.eql(u8, fstype, "fuse") and std.mem.eql(u8, source, "cvmfs2")) {
        return try std.fmt.allocPrint(arena, "{s}, source cvmfs2", .{fstype});
    }
    return null;
}

const ParsedMount = struct {
    target: []const u8,
    fstype: []const u8,
    source: []const u8,
    dev: []const u8,
};

fn parseMounts(arena: Allocator, mountinfo: []const u8) Allocator.Error![]ParsedMount {
    var list: std.ArrayList(ParsedMount) = .empty;
    var lines = text.splitLines(mountinfo);
    while (lines.next()) |line| {
        const cut = std.mem.find(u8, line, " - ") orelse continue;
        const head = line[0..cut];
        const tail = line[cut + 3 ..];
        const fields = try common.pytext.pySplit(arena, head);
        if (fields.len < 6) continue;
        const target = try norm(arena, try unescape(arena, fields[4]));
        if (target.len == 0 or target[0] != '/') continue;
        const parts = try common.pytext.pySplit(arena, tail);
        if (parts.len == 0) continue;
        try list.append(arena, .{
            .target = target,
            .fstype = parts[0],
            .source = if (parts.len > 1) parts[1] else "",
            .dev = fields[2],
        });
    }
    return list.items;
}

fn selectMount(path: []const u8, mounts: []const ParsedMount) ?ParsedMount {
    var best: ?ParsedMount = null;
    for (mounts) |m| {
        if (!covers(m.target, path)) continue;
        if (best == null or m.target.len >= best.?.target.len) best = m;
    }
    return best;
}

/// mountinfo writes space, tab, newline and backslash as \ooo; an escape
/// that is not three octal digits up to \377 stays as written.
pub fn unescape(arena: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    return common.mountinfo.unescape(arena, raw);
}

/// A mount: where it is, its file system type and its source, the two
/// fields after the ` - ` of a mountinfo line.
pub const Mount = struct { target: []const u8, fstype: []const u8, source: []const u8 = "" };

/// The last, longest mount that holds `path`.
pub fn holdingMount(arena: Allocator, mountinfo: []const u8, path_in: []const u8) Allocator.Error!?Mount {
    const path = try norm(arena, path_in);
    const held = selectMount(path, try parseMounts(arena, mountinfo)) orelse return null;
    return .{ .target = held.target, .fstype = held.fstype, .source = held.source };
}

/// File system type when `repo` is on CernVM-FS. Only an exact `fuse.cvmfs`
/// mount, or an exact `fuse` mount whose source is `cvmfs2`, counts. A mount
/// stacked strictly under `repo` fails the check: the repository tree would
/// not be the CernVM-FS tree.
pub fn clientMount(arena: Allocator, mountinfo: []const u8, repo: []const u8) Allocator.Error!?[]const u8 {
    const path = try norm(arena, repo);
    const mounts = try parseMounts(arena, mountinfo);
    const held = selectMount(path, mounts) orelse return null;
    const kind = (try cvmfsKind(arena, held.fstype, held.source)) orelse return null;
    for (mounts) |m| if (strictlyUnder(path, m.target)) return null;
    return kind;
}

pub const Order = enum { both_missing, site_missing, eessi_missing, site_first, eessi_first, same };

/// Where the site module directory sits relative to the EESSI one.
pub fn order(arena: Allocator, modulepath: []const u8, site: []const u8, eessi: []const u8) Allocator.Error!Order {
    const site_n = try norm(arena, site);
    const eessi_n = try norm(arena, eessi);
    var site_at: ?usize = null;
    var eessi_at: ?usize = null;
    var index: usize = 0;
    var it = std.mem.splitScalar(u8, modulepath, ':');
    while (it.next()) |raw| {
        const item = try norm(arena, raw);
        if (item.len == 0) continue;
        if (site_at == null and std.mem.eql(u8, item, site_n)) site_at = index;
        if (eessi_at == null and std.mem.eql(u8, item, eessi_n)) eessi_at = index;
        index += 1;
    }
    if (site_at == null and eessi_at == null) return .both_missing;
    if (site_at == null) return .site_missing;
    if (eessi_at == null) return .eessi_missing;
    if (site_at.? < eessi_at.?) return .site_first;
    if (site_at.? > eessi_at.?) return .eessi_first;
    return .same;
}

pub const Report = struct { status: u8, text: []const u8 };

const MountView = struct {
    status: u8,
    text: []const u8,
    mount: []const u8,
    fstype: ?[]const u8,
    order_name: []const u8,
    site: []const u8,
    eessi: []const u8,
};

fn mountView(arena: Allocator, mountinfo: []const u8, modulepath: []const u8, repo: []const u8, site: []const u8, eessi: []const u8) Allocator.Error!MountView {
    var out: std.ArrayList(u8) = .empty;
    var failed = false;
    var mount_name: []const u8 = undefined;
    var fstype: ?[]const u8 = null;
    if (try clientMount(arena, mountinfo, repo)) |kind| {
        try out.print(arena, "ok   {s} is on a cvmfs mount ({s})\n", .{ repo, kind });
        mount_name = "cvmfs";
        fstype = kind;
    } else {
        const held = try holdingMount(arena, mountinfo, repo);
        const where: []const u8 = if (held) |h| h.fstype else "no mount";
        try out.print(arena, "FAIL {s} is not on a cvmfs mount ({s})\n", .{ repo, where });
        failed = true;
        if (std.mem.eql(u8, where, "no mount")) {
            mount_name = "absent";
        } else {
            mount_name = "other";
            fstype = where;
        }
    }
    const site_n = try norm(arena, site);
    const eessi_n = try norm(arena, eessi);
    const ord = try order(arena, modulepath, site, eessi);
    switch (ord) {
        .site_first => try out.print(arena, "ok   site modules {s} precede {s}\n", .{ site_n, eessi_n }),
        .eessi_first => {
            try out.print(arena, "FAIL site modules {s} are behind {s}\n", .{ site_n, eessi_n });
            failed = true;
        },
        .site_missing => {
            try out.print(arena, "FAIL site modules {s} are not on MODULEPATH\n", .{site_n});
            failed = true;
        },
        .eessi_missing => {
            try out.print(arena, "FAIL EESSI modules {s} are not on MODULEPATH\n", .{eessi_n});
            failed = true;
        },
        .both_missing => {
            try out.print(arena, "FAIL neither {s} nor {s} is on MODULEPATH\n", .{ site_n, eessi_n });
            failed = true;
        },
        .same => {
            try out.print(arena, "FAIL site modules {s} and the EESSI modules are the same path\n", .{site_n});
            failed = true;
        },
    }
    return .{
        .status = if (failed) 1 else 0,
        .text = out.items,
        .mount = mount_name,
        .fstype = fstype,
        .order_name = @tagName(ord),
        .site = site_n,
        .eessi = eessi_n,
    };
}

/// The verdict lines and the exit status: 0 when the repository is on a
/// CernVM-FS mount and the site modules come first, else 1.
pub fn report(arena: Allocator, mountinfo: []const u8, modulepath: []const u8, repo: []const u8, site: []const u8, eessi: []const u8) Allocator.Error!Report {
    const view = try mountView(arena, mountinfo, modulepath, repo, site, eessi);
    return .{ .status = view.status, .text = view.text };
}

/// A module directory for an install prefix: the prefix itself when it
/// already ends in modules/all.
pub fn modulesDir(arena: Allocator, value: []const u8) Allocator.Error![]const u8 {
    const v = try norm(arena, value);
    if (std.mem.eql(u8, v, "/")) return "/modules/all";
    if (std.mem.endsWith(u8, v, "/modules/all")) return v;
    return std.fmt.allocPrint(arena, "{s}/modules/all", .{v});
}

/// True when a shell expanded an unset install variable to /modules/all.
pub fn placeholderModules(arena: Allocator, value: []const u8) Allocator.Error!bool {
    return std.mem.eql(u8, try norm(arena, value), "/modules/all");
}

/// The revision in `cvmfs_config stat` output, in either of its forms.
///
/// `cvmfs_config stat -v` prints one `Label: value` line for each fact. The
/// first line whose label ends in `revision`, in any case (`Revision`,
/// `Catalog revision`, `File Catalog Revision`), gives the number; what
/// follows the number after a blank, such as `(expires in 3 minutes)`, is
/// ignored. Plain `cvmfs_config stat` prints a header row of column names
/// and one row of values: the number is the value under `REVISION`. A
/// leading byte order mark is ignored. A number that does not fit 64 bits
/// is not a revision.
pub fn revisionOf(data: []const u8) ?u64 {
    var body = data;
    if (std.mem.startsWith(u8, body, "\xef\xbb\xbf")) body = body[3..];
    var column: ?usize = null;
    var lines = text.splitLines(body);
    while (lines.next()) |raw| {
        const line = common.pytext.pyStrip(raw);
        if (column) |at| {
            if (line.len == 0) continue;
            var cells = std.mem.tokenizeAny(u8, line, " \t");
            var index: usize = 0;
            while (cells.next()) |cell| : (index += 1) {
                if (index == at) return std.fmt.parseInt(u64, cell, 10) catch null;
            }
            return null;
        }
        if (revisionColumn(line)) |at| {
            column = at;
            continue;
        }
        const rest = labelRest(line) orelse continue;
        var i: usize = 0;
        while (i < rest.len and isSpace(rest[i])) i += 1;
        if (i >= rest.len or rest[i] != ':') continue;
        i += 1;
        while (i < rest.len and isSpace(rest[i])) i += 1;
        const start = i;
        while (i < rest.len and rest[i] >= '0' and rest[i] <= '9') i += 1;
        if (i == start) continue;
        const digits = rest[start..i];
        // `4x` is no number; `34648 (expires in 3 minutes)` is one.
        if (i < rest.len and !isSpace(rest[i])) continue;
        return std.fmt.parseInt(u64, digits, 10) catch continue;
    }
    return null;
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0b or c == 0x0c;
}

/// `line` after its label, when the text before the first colon ends in the
/// word `revision`, matched without regard to case.
fn labelRest(line: []const u8) ?[]const u8 {
    const word = "revision";
    const colon = std.mem.findScalar(u8, line, ':') orelse return null;
    var end = colon;
    while (end > 0 and isSpace(line[end - 1])) end -= 1;
    if (end < word.len or !std.ascii.eqlIgnoreCase(line[end - word.len .. end], word)) return null;
    if (end > word.len and !isSpace(line[end - word.len - 1])) return null;
    return line[end..];
}

/// The index of the `REVISION` column when `line` is the header row of
/// plain `cvmfs_config stat`: several names, no colon, one of them
/// `REVISION`.
fn revisionColumn(line: []const u8) ?usize {
    if (std.mem.findScalar(u8, line, ':') != null) return null;
    var names = std.mem.tokenizeAny(u8, line, " \t");
    var index: usize = 0;
    var found: ?usize = null;
    while (names.next()) |name| : (index += 1) {
        if (found == null and std.mem.eql(u8, name, "REVISION")) found = index;
    }
    return if (index > 1) found else null;
}

pub const Gate = struct { status: u8, text: []const u8 };

/// Exit status and message: `minimum` null reports `found`; a smaller
/// `found` is behind (1); no revision is 2.
pub fn gate(arena: Allocator, found: ?u64, minimum: ?u64) Allocator.Error!Gate {
    const f = found orelse return .{ .status = 2, .text = "eessi-arch-guard: no revision in the stat output\n" };
    if (minimum) |m| {
        if (f < m) return .{ .status = 1, .text = try std.fmt.allocPrint(arena, "behind revision {d} is older than {d}\n", .{ f, m }) };
    }
    return .{ .status = 0, .text = try std.fmt.allocPrint(arena, "revision {d}\n", .{f}) };
}

const Py = common.json.Py;

fn mountSemantic(status: u8) []const u8 {
    return switch (status) {
        0 => "ok",
        1 => "failed",
        else => "invalid",
    };
}

fn revisionSemantic(status: u8) []const u8 {
    return switch (status) {
        0 => "ok",
        1 => "behind",
        else => "invalid",
    };
}

fn pyCount(n: ?u64) Py {
    const v = n orelse return .null;
    // This JSON model cannot store a wider count.
    if (v > std.math.maxInt(i64)) return .null;
    return .{ .int = @intCast(v) };
}

fn countFits(n: ?u64) bool {
    const v = n orelse return true;
    return v <= std.math.maxInt(i64);
}

fn oneJsonLine(arena: Allocator, doc: Py) Allocator.Error![]u8 {
    const pretty = try common.json.dumps(arena, doc, 0, true);
    const compact = try jsonline.compactJsonLine(arena, pretty);
    const line = try jsonline.pythonJsonCommas(arena, compact);
    return try std.fmt.allocPrint(arena, "{s}\n", .{line});
}

const MountDoc = struct {
    status: u8,
    repo: ?[]const u8 = null,
    mount: ?[]const u8 = null,
    fstype: ?[]const u8 = null,
    order: ?[]const u8 = null,
    site: ?[]const u8 = null,
    eessi: ?[]const u8 = null,
    message: ?[]const u8 = null,
};

fn renderMountJson(arena: Allocator, doc: MountDoc) Allocator.Error![]u8 {
    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "eessi", .value = Py.opt(doc.eessi) });
    try top.append(arena, .{ .key = "exit", .value = .{ .int = doc.status } });
    try top.append(arena, .{ .key = "exit_semantic", .value = Py.s(mountSemantic(doc.status)) });
    try top.append(arena, .{ .key = "fstype", .value = Py.opt(doc.fstype) });
    try top.append(arena, .{ .key = "kind", .value = Py.s("check-mount") });
    try top.append(arena, .{ .key = "message", .value = Py.opt(doc.message) });
    try top.append(arena, .{ .key = "mount", .value = Py.opt(doc.mount) });
    try top.append(arena, .{ .key = "order", .value = Py.opt(doc.order) });
    try top.append(arena, .{ .key = "repo", .value = Py.opt(doc.repo) });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = 1 } });
    try top.append(arena, .{ .key = "site", .value = Py.opt(doc.site) });
    return oneJsonLine(arena, .{ .dict = top.items });
}

const RevisionDoc = struct {
    status: u8,
    source: ?[]const u8 = null,
    revision: ?u64 = null,
    minimum: ?u64 = null,
    message: ?[]const u8 = null,
};

fn renderRevisionJson(arena: Allocator, doc: RevisionDoc) Allocator.Error![]u8 {
    var message = doc.message;
    var revision = doc.revision;
    var minimum = doc.minimum;
    if (doc.status == 2) {
        if (!countFits(revision)) revision = null;
        if (!countFits(minimum)) minimum = null;
    } else if (!countFits(revision) or !countFits(minimum)) {
        if (message == null) {
            if (revision != null and minimum != null and doc.status == 1) {
                message = try std.fmt.allocPrint(arena, "behind revision {d} is older than {d}", .{ revision.?, minimum.? });
            } else if (revision != null and minimum != null and !countFits(minimum)) {
                message = try std.fmt.allocPrint(arena, "revision {d} is at least {d}", .{ revision.?, minimum.? });
            } else if (revision) |n| {
                message = try std.fmt.allocPrint(arena, "revision {d}", .{n});
            }
        }
        if (!countFits(revision)) revision = null;
        if (!countFits(minimum)) minimum = null;
    }
    var top: std.ArrayList(Py.Entry) = .empty;
    try top.append(arena, .{ .key = "exit", .value = .{ .int = doc.status } });
    try top.append(arena, .{ .key = "exit_semantic", .value = Py.s(revisionSemantic(doc.status)) });
    try top.append(arena, .{ .key = "kind", .value = Py.s("check-revision") });
    try top.append(arena, .{ .key = "message", .value = Py.opt(message) });
    try top.append(arena, .{ .key = "minimum", .value = pyCount(minimum) });
    try top.append(arena, .{ .key = "revision", .value = pyCount(revision) });
    try top.append(arena, .{ .key = "schema_version", .value = .{ .int = 1 } });
    try top.append(arena, .{ .key = "source", .value = Py.opt(doc.source) });
    return oneJsonLine(arena, .{ .dict = top.items });
}

fn plainSentence(text_in: []const u8) []const u8 {
    var s = text_in;
    if (std.mem.endsWith(u8, s, "\n")) s = s[0 .. s.len - 1];
    const prefix = "eessi-arch-guard: ";
    if (std.mem.startsWith(u8, s, prefix)) s = s[prefix.len..];
    return s;
}

pub const MountArgs = struct {
    repo: ?[]const u8 = null,
    site: ?[]const u8 = null,
    eessi: ?[]const u8 = null,
    modulepath: ?[]const u8 = null,
    mountinfo: ?[]const u8 = null,
    require_input: bool = false,
    json: bool = false,
};

fn say(fd: sys.fd_t, arena: Allocator, comptime fmt: []const u8, args: anytype) void {
    const msg = std.fmt.allocPrint(arena, fmt, args) catch return;
    cli.put(fd, msg);
}

fn envOr(env: envmap.Map, name: []const u8) []const u8 {
    return env.get(name) orelse "";
}

/// `--check-mount`: the exit status, with the report on stdout. Status 2 is
/// a usage or read error, named on stderr.
pub fn runMount(arena: Allocator, a: MountArgs, env: envmap.Map) u8 {
    return runMountImpl(arena, a, env) catch {
        say(2, arena, "eessi-arch-guard: out of memory\n", .{});
        return 2;
    };
}

fn finishMount(
    arena: Allocator,
    as_json: bool,
    doc: MountDoc,
    stderr_text: ?[]const u8,
    stdout_text: ?[]const u8,
) Allocator.Error!u8 {
    if (stderr_text) |t| cli.put(2, t);
    if (as_json) {
        cli.put(1, try renderMountJson(arena, doc));
    } else if (stdout_text) |t| cli.put(1, t);
    return doc.status;
}

fn mountError(arena: Allocator, as_json: bool, doc: MountDoc, message: []const u8) Allocator.Error!u8 {
    const stderr_text = try std.fmt.allocPrint(arena, "eessi-arch-guard: {s}\n", .{message});
    return finishMount(arena, as_json, doc, stderr_text, null);
}

fn runMountImpl(arena: Allocator, a: MountArgs, env: envmap.Map) Allocator.Error!u8 {
    const env_repo = envOr(env, "EESSI_CVMFS_REPO");
    const repo: []const u8 = a.repo orelse (if (env_repo.len > 0) env_repo else default_repo);
    const modulepath: []const u8 = a.modulepath orelse envOr(env, "MODULEPATH");
    const site_raw = if (a.site != null and a.site.?.len > 0) a.site.? else envOr(env, "EESSI_SITE_SOFTWARE_PATH");
    const eessi_raw = if (a.eessi != null and a.eessi.?.len > 0) a.eessi.? else envOr(env, "EESSI_SOFTWARE_PATH");
    var site = common.pytext.pyStrip(site_raw);
    var eessi = common.pytext.pyStrip(eessi_raw);
    if (site.len == 0 or eessi.len == 0) {
        const message = "--check-mount needs --site and --eessi, or EESSI_SITE_SOFTWARE_PATH and EESSI_SOFTWARE_PATH";
        return mountError(arena, a.json, .{
            .status = 2,
            .repo = repo,
            .site = if (site.len == 0) null else try norm(arena, site),
            .eessi = if (eessi.len == 0) null else try norm(arena, eessi),
            .message = message,
        }, message);
    }
    if (a.require_input and
        (try placeholderModules(arena, site) or try placeholderModules(arena, eessi) or
            try placeholderModules(arena, try modulesDir(arena, site)) or
            try placeholderModules(arena, try modulesDir(arena, eessi))))
    {
        const message = "--require-input: install paths are missing (unset shell variables expand to /modules/all)";
        return mountError(arena, a.json, .{
            .status = 2,
            .repo = repo,
            .site = try norm(arena, site),
            .eessi = try norm(arena, eessi),
            .message = message,
        }, message);
    }
    if (a.site == null or a.site.?.len == 0) site = try modulesDir(arena, site);
    if (a.eessi == null or a.eessi.?.len == 0) eessi = try modulesDir(arena, eessi);
    const path: []const u8 = if (a.mountinfo != null and a.mountinfo.?.len > 0) a.mountinfo.? else default_mountinfo;
    var why: ReadFailure = "";
    const data = readRegular(arena, path, mountinfo_read_max, &why) orelse {
        const message = try std.fmt.allocPrint(arena, "cannot read {s}: {s}", .{ path, why });
        return mountError(arena, a.json, .{
            .status = 2,
            .repo = repo,
            .site = try norm(arena, site),
            .eessi = try norm(arena, eessi),
            .message = message,
        }, message);
    };
    // A caller-supplied table is what the operator handed us. The live
    // mountinfo is this namespace's table, so the path's device has to be
    // the device of the row that covers it.
    if (std.mem.eql(u8, path, default_mountinfo)) {
        if (try clientMount(arena, data, repo)) |kind| {
            if (!try deviceAgreesMount(arena, data, repo)) {
                const line = try std.fmt.allocPrint(arena, "FAIL {s} is not on a cvmfs mount (device mismatch)\n", .{repo});
                return finishMount(arena, a.json, .{
                    .status = 1,
                    .repo = repo,
                    .mount = "device-mismatch",
                    .fstype = kind,
                    .site = try norm(arena, site),
                    .eessi = try norm(arena, eessi),
                }, null, if (a.json) null else line);
            }
        }
    }
    const view = try mountView(arena, data, modulepath, repo, site, eessi);
    return finishMount(arena, a.json, .{
        .status = view.status,
        .repo = repo,
        .mount = view.mount,
        .fstype = view.fstype,
        .order = view.order_name,
        .site = view.site,
        .eessi = view.eessi,
    }, null, if (a.json) null else view.text);
}

const DevPair = struct { major: u32, minor: u32 };

fn parseDevPair(text_in: []const u8) ?DevPair {
    const colon = std.mem.findScalar(u8, text_in, ':') orelse return null;
    if (colon == 0 or colon + 1 >= text_in.len) return null;
    const major = std.fmt.parseInt(u32, text_in[0..colon], 10) catch return null;
    const minor = std.fmt.parseInt(u32, text_in[colon + 1 ..], 10) catch return null;
    return .{ .major = major, .minor = minor };
}

const Follow = union(enum) { missing, failed, dev: DevPair };

fn followDev(path: []const u8, flags: u32) Follow {
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) return .failed;
    const st = fsx.statAtFlags(fsx.cwd, path, flags, fsx.type_statx_mask) catch |err| {
        return if (err == error.NotFound) .missing else .failed;
    };
    return .{ .dev = .{
        .major = @truncate(st.dev >> 32),
        .minor = @truncate(st.dev),
    } };
}

fn deviceAgrees(path: []const u8, dev_text: []const u8) bool {
    const want = parseDevPair(dev_text) orelse return false;
    const follow = linux.AT.NO_AUTOMOUNT | linux.AT.STATX_DONT_SYNC;
    switch (followDev(path, follow)) {
        .dev => |got| return got.major == want.major and got.minor == want.minor,
        .failed => return false,
        .missing => switch (followDev(path, follow | linux.AT.SYMLINK_NOFOLLOW)) {
            .dev => return false,
            else => return true,
        },
    }
}

fn deviceAgreesMount(arena: Allocator, mountinfo: []const u8, repo: []const u8) Allocator.Error!bool {
    const path = try norm(arena, repo);
    const held = selectMount(path, try parseMounts(arena, mountinfo)) orelse return false;
    return deviceAgrees(path, held.dev);
}

/// Catalog revision from the `user.revision` xattr. Null unless `repo_path`
/// is on a CernVM-FS mount in this mount namespace and `stat` reports that
/// mount's device. A directory with a self-set `user.revision` is not enough.
pub fn liveRevision(arena: Allocator, repo_path: []const u8) ?u64 {
    var why: ReadFailure = "";
    const info = readRegular(arena, default_mountinfo, mountinfo_read_max, &why) orelse return null;
    const path = norm(arena, repo_path) catch return null;
    if ((clientMount(arena, info, path) catch return null) == null) return null;
    if (!(deviceAgreesMount(arena, info, path) catch return null)) return null;
    const t = (common.fsprofile.readCvmfsTelemetryPath(arena, path) catch return null) orelse return null;
    return t.revision;
}

/// `--check-revision`: reads `cvmfs_config stat` output from `stat`, or
/// reads the live `user.revision` xattr from `repo` via `fgetxattr(2)` when
/// `--stat` is omitted and `--repo` is provided; with `min` fails when the
/// revision is older. Status 2 is a usage or read error or no revision.
pub fn runRevision(arena: Allocator, stat: ?[]const u8, min: ?[]const u8) u8 {
    return runRevisionWithRepo(arena, stat, null, min, false);
}

/// Like `runRevision`, with optional `--repo PATH` for live CVMFS xattr lookup
/// when `--stat` is not given.
pub fn runRevisionWithRepo(arena: Allocator, stat: ?[]const u8, repo: ?[]const u8, min: ?[]const u8, as_json: bool) u8 {
    return runRevisionImpl(arena, stat, repo, min, as_json) catch {
        say(2, arena, "eessi-arch-guard: out of memory\n", .{});
        return 2;
    };
}

fn parseMin(arena: Allocator, raw: []const u8) Allocator.Error!union(enum) { value: u64, failure: []const u8 } {
    var t = std.mem.trim(u8, raw, " \t\n\r\x0b\x0c");
    if (t.len > 0 and (t[0] == '+' or t[0] == '-')) {
        if (t[0] == '-') {
            const digits = t[1..];
            const v = std.fmt.parseInt(u64, digits, 10) catch return .{ .failure = try std.fmt.allocPrint(arena, "--min needs an integer, got '{s}'", .{raw}) };
            if (v == 0) return .{ .value = 0 };
            return .{ .failure = "--min must be zero or more" };
        }
        t = t[1..];
    }
    const v = std.fmt.parseInt(u64, t, 10) catch return .{ .failure = try std.fmt.allocPrint(arena, "--min needs an integer, got '{s}'", .{raw}) };
    return .{ .value = v };
}

fn finishRevision(
    arena: Allocator,
    as_json: bool,
    doc: RevisionDoc,
    stderr_text: ?[]const u8,
    stdout_text: ?[]const u8,
) Allocator.Error!u8 {
    if (stderr_text) |t| cli.put(2, t);
    if (as_json) {
        cli.put(1, try renderRevisionJson(arena, doc));
    } else if (stdout_text) |t| cli.put(1, t);
    return doc.status;
}

fn revisionError(
    arena: Allocator,
    as_json: bool,
    source: ?[]const u8,
    minimum: ?u64,
    message: []const u8,
) Allocator.Error!u8 {
    const stderr_text = try std.fmt.allocPrint(arena, "eessi-arch-guard: {s}\n", .{message});
    return finishRevision(arena, as_json, .{
        .status = 2,
        .source = source,
        .minimum = minimum,
        .message = message,
    }, stderr_text, null);
}

fn runRevisionImpl(arena: Allocator, stat: ?[]const u8, repo: ?[]const u8, min: ?[]const u8, as_json: bool) Allocator.Error!u8 {
    const source: ?[]const u8 = if (stat != null) "stat" else if (repo != null) "xattr" else null;
    var minimum: ?u64 = null;
    if (min) |m| switch (try parseMin(arena, m)) {
        .value => |v| minimum = v,
        .failure => |msg| return revisionError(arena, as_json, source, null, msg),
    };
    const found: ?u64 = if (stat) |path| blk: {
        var why: ReadFailure = "";
        const data = readRegular(arena, path, stat_read_max, &why) orelse {
            const message = try std.fmt.allocPrint(arena, "cannot read {s}: {s}", .{ path, why });
            return revisionError(arena, as_json, source, minimum, message);
        };
        break :blk revisionOf(data);
    } else if (repo) |repo_path| blk: {
        break :blk liveRevision(arena, repo_path) orelse {
            const message = try std.fmt.allocPrint(arena, "cannot read user.revision xattr from {s}", .{repo_path});
            return revisionError(arena, as_json, source, minimum, message);
        };
    } else {
        return revisionError(arena, as_json, null, minimum, "--check-revision needs --stat FILE");
    };
    const g = try gate(arena, found, minimum);
    const stderr_text: ?[]const u8 = if (g.status == 0) null else g.text;
    const stdout_text: ?[]const u8 = if (g.status == 0) g.text else null;
    return finishRevision(arena, as_json, .{
        .status = g.status,
        .source = source,
        .revision = found,
        .minimum = minimum,
        .message = if (g.status == 2) plainSentence(g.text) else null,
    }, stderr_text, if (as_json) null else stdout_text);
}

test "unescape keeps an out-of-range or non-octal escape as written" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("\\777", try unescape(a, "\\777"));
    try std.testing.expectEqualStrings("a b", try unescape(a, "a\\040b"));
    try std.testing.expectEqualStrings("bad\\800path name", try unescape(a, "bad\\800path\\040name"));
}

test "a cvmfs mount holds the repository and the root disk does not" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const mount =
        "36 35 0:36 / / rw,relatime - ext4 /dev/sda1 rw\n" ++
        "47 36 0:47 / /cvmfs/software.eessi.io rw,nosuid,nodev - fuse.cvmfs software.eessi.io rw\n";
    try std.testing.expectEqualStrings("fuse.cvmfs", (try clientMount(a, mount, "/cvmfs/software.eessi.io")).?);
    try std.testing.expectEqualStrings("fuse.cvmfs", (try clientMount(a, mount, "/cvmfs//software.eessi.io")).?);
    try std.testing.expect((try clientMount(a, mount, "/cvmfs/other.example")) == null);
    const plain = "36 35 0:36 / / rw - ext4 /dev/sda1 rw\n";
    try std.testing.expect((try clientMount(a, plain, "/cvmfs/software.eessi.io")) == null);
}

test "the client's own mount, type fuse with the source cvmfs2, is a cvmfs mount" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const mount =
        "36 35 0:36 / / rw,relatime - ext4 /dev/sda1 rw\n" ++
        "759 36 0:71 / /cvmfs/software.eessi.io ro,nosuid,nodev,relatime shared:759 - fuse cvmfs2 ro,user_id=0,group_id=0,default_permissions,allow_other\n" ++
        "760 36 0:72 / /mnt/sshfs rw - fuse.sshfs host:/data rw\n" ++
        "761 36 0:73 / /mnt/other rw - fuse other-daemon rw\n";
    try std.testing.expectEqualStrings("fuse, source cvmfs2", (try clientMount(a, mount, "/cvmfs/software.eessi.io/versions")).?);
    const held = (try holdingMount(a, mount, "/cvmfs/software.eessi.io")).?;
    try std.testing.expectEqualStrings("cvmfs2", held.source);
    // Another FUSE file system is not one, whatever its type says.
    try std.testing.expect((try clientMount(a, mount, "/mnt/sshfs/x")) == null);
    try std.testing.expect((try clientMount(a, mount, "/mnt/other/x")) == null);
    const rep = try report(a, mount, "", "/cvmfs/software.eessi.io", "/opt/site/modules/all", "/cvmfs/software.eessi.io/m");
    try std.testing.expect(std.mem.startsWith(u8, rep.text, "ok   /cvmfs/software.eessi.io is on a cvmfs mount (fuse, source cvmfs2)\n"));
}

test "an escaped mount point is found by its unescaped name" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const mountinfo =
        "36 35 0:36 / / rw,relatime - ext4 /dev/sda1 rw\n" ++
        "48 36 0:48 / /mnt/bad\\800path\\040name rw - ext4 /dev/sdb1 rw\n";
    const got = (try holdingMount(a, mountinfo, "/mnt/bad\\800path name/sub")).?;
    try std.testing.expectEqualStrings("/mnt/bad\\800path name", got.target);
    try std.testing.expectEqualStrings("ext4", got.fstype);
}

test "the site path has to precede the EESSI path" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const site = "/opt/site/modules/all";
    const eessi = "/cvmfs/software.eessi.io/versions/2026.06/software/linux/x86_64/amd/zen4/modules/all";
    try std.testing.expectEqual(Order.site_first, try order(a, site ++ ":" ++ eessi, site, eessi));
    try std.testing.expectEqual(Order.eessi_first, try order(a, eessi ++ ":" ++ site, site, eessi));
    try std.testing.expectEqual(Order.site_first, try order(a, site ++ "/:" ++ eessi ++ "/", site, eessi));
    try std.testing.expectEqual(Order.site_first, try order(a, "/opt/site//modules/all:" ++ eessi, site, eessi));
    try std.testing.expectEqual(Order.site_missing, try order(a, eessi, site, eessi));
    try std.testing.expectEqual(Order.eessi_missing, try order(a, site, site, eessi));
    try std.testing.expectEqual(Order.site_missing, try order(a, "/opt/site-extra/modules/all:" ++ eessi, site, eessi));
    try std.testing.expectEqual(Order.same, try order(a, site, site, site));
    try std.testing.expectEqual(Order.both_missing, try order(a, "/x", site, eessi));
}

test "revisionOf reads the three labels and ignores the rest" {
    try std.testing.expectEqual(@as(?u64, 42), revisionOf("Revision: 42\nExpires in: 4 minutes\n"));
    try std.testing.expectEqual(@as(?u64, 7), revisionOf("Catalog revision: 7\n"));
    try std.testing.expectEqual(@as(?u64, 9), revisionOf("repository REVISION :  9  \n"));
    try std.testing.expectEqual(@as(?u64, 42), revisionOf("\xef\xbb\xbfRevision: 42\n"));
    try std.testing.expectEqual(@as(?u64, 42), revisionOf("Comment: \xff\xfe\nRevision: 42\n"));
    try std.testing.expect(revisionOf("Connected via proxy DIRECT\n") == null);
    try std.testing.expect(revisionOf("Revision: 4x\n") == null);
    try std.testing.expectEqual(@as(?u64, 9223372036854775807), revisionOf("Revision: 9223372036854775807\n"));
    try std.testing.expectEqual(@as(?u64, 9223372036854775808), revisionOf("Revision: 9223372036854775808\n"));
    try std.testing.expectEqual(@as(?u64, 18446744073709551615), revisionOf("Revision: 18446744073709551615\n"));
    try std.testing.expect(revisionOf("Revision: 18446744073709551616\n") == null);
}

test "revisionOf reads what the client prints" {
    // `cvmfs_config stat -v`.
    try std.testing.expectEqual(@as(?u64, 34648), revisionOf("Version: 2.15.0\nPID: 2091167\nFile Catalog Revision: 34648 (expires in 3 minutes)\nNumber of loaded catalogs: 179\n"));
    // Plain `cvmfs_config stat`: a header row and a row of values.
    const table =
        "VERSION PID UPTIME(M) MEM(K) REVISION EXPIRES(M) NOCATALOGS CACHEUSE(K)\n" ++
        "2.15.0 2091167 2054 42436 34648 0 179 11768235\n";
    try std.testing.expectEqual(@as(?u64, 34648), revisionOf(table));
    try std.testing.expectEqual(@as(?u64, 34648), revisionOf("Running /usr/bin/cvmfs_talk:\n\n" ++ table));
    // A header with no row of values, a short row, and a value that is no number.
    try std.testing.expect(revisionOf("VERSION PID REVISION\n") == null);
    try std.testing.expect(revisionOf("VERSION PID REVISION\n2.15.0 17\n") == null);
    try std.testing.expect(revisionOf("VERSION PID REVISION\n2.15.0 17 n/a\n") == null);
    // The word inside another word, or glued to the number, is no label.
    try std.testing.expect(revisionOf("Prerevision: 5\n") == null);
    try std.testing.expect(revisionOf("Revision: 34648(expires)\n") == null);
    try std.testing.expect(revisionOf("Revision of the day\n") == null);
}

test "gate reports, compares and names a missing revision" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var g = try gate(a, 42, null);
    try std.testing.expectEqual(@as(u8, 0), g.status);
    try std.testing.expectEqualStrings("revision 42\n", g.text);
    g = try gate(a, 42, 40);
    try std.testing.expectEqual(@as(u8, 0), g.status);
    g = try gate(a, 42, 42);
    try std.testing.expectEqual(@as(u8, 0), g.status);
    g = try gate(a, 42, 50);
    try std.testing.expectEqual(@as(u8, 1), g.status);
    try std.testing.expect(std.mem.find(u8, g.text, "behind") != null);
    g = try gate(a, null, 50);
    try std.testing.expectEqual(@as(u8, 2), g.status);
    try std.testing.expect(std.mem.find(u8, g.text, "no revision") != null);
}

test "norm resolves dot and dotdot and stops at a NUL" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("/tmp/evil", try norm(a, "/cvmfs/software.eessi.io/../../tmp/evil"));
    try std.testing.expectEqualStrings("/cvmfs/software.eessi.io", try norm(a, "/cvmfs/software.eessi.io\x00/../../tmp"));
    try std.testing.expectEqualStrings("/cvmfs/software.eessi.io", try norm(a, "/cvmfs/./software.eessi.io/"));
    try std.testing.expectEqualStrings("/", try norm(a, "/../../"));
    try std.testing.expectEqualStrings(".", try norm(a, "."));
}

test "a dotdot path and a stacked or spoofed mount are not cvmfs" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const parent =
        "36 35 0:36 / / rw - ext4 /dev/sda1 rw\n" ++
        "47 36 0:47 / /cvmfs/software.eessi.io rw - fuse.cvmfs software.eessi.io rw\n";
    try std.testing.expect((try clientMount(a, parent, "/cvmfs/software.eessi.io/../../tmp/evil")) == null);
    const spoof =
        "36 35 0:36 / / rw - ext4 /dev/sda1 rw\n" ++
        "50 36 0:50 / /tmp/evil rw - fuse.notcvmfs evil rw\n" ++
        "51 36 0:51 / /tmp/also rw - fuse.evil cvmfs2 rw\n";
    try std.testing.expect((try clientMount(a, spoof, "/tmp/evil")) == null);
    try std.testing.expect((try clientMount(a, spoof, "/tmp/also")) == null);
    const stacked = parent ++ "48 47 0:48 / /cvmfs/software.eessi.io/versions rw - tmpfs evil rw\n";
    try std.testing.expect((try clientMount(a, stacked, "/cvmfs/software.eessi.io")) == null);
    try std.testing.expect((try clientMount(a, stacked, "/cvmfs/software.eessi.io/versions")) == null);
}

test "mount json is one sorted line" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ok_line = try renderMountJson(a, .{
        .status = 0,
        .repo = "/cvmfs/software.eessi.io",
        .mount = "cvmfs",
        .fstype = "fuse.cvmfs",
        .order = "site_first",
        .site = "/opt/site/modules/all",
        .eessi = "/cvmfs/software.eessi.io/modules/all",
    });
    try std.testing.expectEqualStrings(
        "{\"eessi\": \"/cvmfs/software.eessi.io/modules/all\", \"exit\": 0, \"exit_semantic\": \"ok\", \"fstype\": \"fuse.cvmfs\", \"kind\": \"check-mount\", \"message\": null, \"mount\": \"cvmfs\", \"order\": \"site_first\", \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"/opt/site/modules/all\"}\n",
        ok_line,
    );
    const mismatch = try renderMountJson(a, .{
        .status = 1,
        .repo = "/cvmfs/software.eessi.io",
        .mount = "device-mismatch",
        .fstype = "fuse.cvmfs",
        .site = "/opt/site/modules/all",
        .eessi = "/cvmfs/software.eessi.io/modules/all",
    });
    try std.testing.expectEqualStrings(
        "{\"eessi\": \"/cvmfs/software.eessi.io/modules/all\", \"exit\": 1, \"exit_semantic\": \"failed\", \"fstype\": \"fuse.cvmfs\", \"kind\": \"check-mount\", \"message\": null, \"mount\": \"device-mismatch\", \"order\": null, \"repo\": \"/cvmfs/software.eessi.io\", \"schema_version\": 1, \"site\": \"/opt/site/modules/all\"}\n",
        mismatch,
    );
}

test "revision json is one sorted line and names a count past signed 64 bits" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ok_line = try renderRevisionJson(a, .{ .status = 0, .source = "stat", .revision = 42 });
    try std.testing.expectEqualStrings(
        "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": null, \"minimum\": null, \"revision\": 42, \"schema_version\": 1, \"source\": \"stat\"}\n",
        ok_line,
    );
    const behind = try renderRevisionJson(a, .{ .status = 1, .source = "stat", .revision = 42, .minimum = 50 });
    try std.testing.expectEqualStrings(
        "{\"exit\": 1, \"exit_semantic\": \"behind\", \"kind\": \"check-revision\", \"message\": null, \"minimum\": 50, \"revision\": 42, \"schema_version\": 1, \"source\": \"stat\"}\n",
        behind,
    );
    const huge = try renderRevisionJson(a, .{
        .status = 1,
        .source = "stat",
        .revision = 42,
        .minimum = std.math.maxInt(u64),
    });
    try std.testing.expect(std.mem.indexOf(u8, huge, "\"minimum\": null") != null);
    try std.testing.expect(std.mem.indexOf(u8, huge, "\"revision\": 42") != null);
    try std.testing.expect(std.mem.indexOf(u8, huge, "18446744073709551615") != null);
    try std.testing.expect(std.mem.indexOf(u8, huge, "\"exit_semantic\": \"behind\"") != null);
    const edge = try renderRevisionJson(a, .{
        .status = 0,
        .source = "stat",
        .revision = std.math.maxInt(i64),
    });
    try std.testing.expect(std.mem.indexOf(u8, edge, "\"revision\": 9223372036854775807") != null);
    try std.testing.expect(std.mem.indexOf(u8, edge, "\"message\": null") != null);
    const past = try renderRevisionJson(a, .{
        .status = 0,
        .source = "stat",
        .revision = @as(u64, std.math.maxInt(i64)) + 1,
    });
    try std.testing.expect(std.mem.indexOf(u8, past, "\"revision\": null") != null);
    try std.testing.expect(std.mem.indexOf(u8, past, "9223372036854775808") != null);
    const both = try renderRevisionJson(a, .{
        .status = 0,
        .source = "xattr",
        .revision = std.math.maxInt(u64),
        .minimum = std.math.maxInt(u64),
    });
    try std.testing.expectEqualStrings(
        "{\"exit\": 0, \"exit_semantic\": \"ok\", \"kind\": \"check-revision\", \"message\": \"revision 18446744073709551615 is at least 18446744073709551615\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"xattr\"}\n",
        both,
    );
}

test "a revision error keeps its sentence when a count does not fit" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const kept = try renderRevisionJson(a, .{
        .status = 2,
        .source = "stat",
        .revision = std.math.maxInt(u64),
        .minimum = std.math.maxInt(u64),
        .message = "no revision in the stat output",
    });
    try std.testing.expectEqualStrings(
        "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": \"no revision in the stat output\", \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
        kept,
    );
    const bare = try renderRevisionJson(a, .{
        .status = 2,
        .source = "stat",
        .minimum = std.math.maxInt(u64),
    });
    try std.testing.expectEqualStrings(
        "{\"exit\": 2, \"exit_semantic\": \"invalid\", \"kind\": \"check-revision\", \"message\": null, \"minimum\": null, \"revision\": null, \"schema_version\": 1, \"source\": \"stat\"}\n",
        bare,
    );
}

test "liveRevision ignores user.revision on a directory that is not cvmfs" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const tmp = try fsx.mkdtemp(a, "/tmp", "eag-xattr-");
    defer fsx.deleteTree(a, fsx.cwd, tmp) catch {};
    const fd = try fsx.openDir(fsx.cwd, tmp, false);
    defer sys.close(fd);
    _ = std.os.linux.fsetxattr(fd, "user.revision", "34648", 5, 0);
    try std.testing.expect(liveRevision(a, tmp) == null);
}
