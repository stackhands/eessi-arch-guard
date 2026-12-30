const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) {
        std.debug.print("quote-check needs the command, the help page, the golden file and the revision helper\n", .{});
        return error.Missing;
    }
    const io = init.io;
    const ran = std.process.run(arena, io, .{
        .argv = &.{ args[1], "--help" },
        .exe = .{ .path = std.Io.Dir.cwd() },
    }) catch |err| {
        std.debug.print("could not run the command: {s}\n", .{@errorName(err)});
        return err;
    };
    if (!ran.term.success()) {
        std.debug.print("the command did not exit 0\n", .{});
        return error.Mismatch;
    }
    if (ran.stderr.len != 0) {
        std.debug.print("the command wrote to stderr\n", .{});
        return error.Mismatch;
    }
    const cwd = std.Io.Dir.cwd();
    const limit = std.Io.Limit.limited(1 << 20);
    const page = try cwd.readFileAlloc(io, args[2], arena, limit);
    const sheet = try cwd.readFileAlloc(io, args[3], arena, limit);
    const helper = try cwd.readFileAlloc(io, args[4], arena, limit);
    const quoted = markedExample(page, "=eessi-arch-guard --help= prints:\n") orelse {
        std.debug.print("the help page has no command example\n", .{});
        return error.Missing;
    };
    try expectSame("the help page does not quote the command text", ran.stdout, quoted);
    const help = commandStdout(goldenStdout(sheet, "=== help\n")) orelse {
        std.debug.print("the golden file has no help text\n", .{});
        return error.Missing;
    };
    try expectSame("the golden help text does not quote the command text", ran.stdout, help);
    const short = commandStdout(goldenStdout(sheet, "=== short help\n")) orelse {
        std.debug.print("the golden file has no short help text\n", .{});
        return error.Missing;
    };
    try expectSame("the golden short help text does not quote the command text", ran.stdout, short);
    const doc = moduleDoc(helper) orelse {
        std.debug.print("the revision helper has no module docstring\n", .{});
        return error.Missing;
    };
    const sentence = "\n``--json`` prints one line instead of ``revision N``.\n";
    if (std.mem.indexOf(u8, doc, sentence) == null) {
        std.debug.print("the json sentence is not on its own line\n", .{});
        return error.Mismatch;
    }
    if (!sentencesAlone(doc)) {
        std.debug.print("a docstring sentence shares its line\n", .{});
        return error.Mismatch;
    }
}

fn expectSame(label: []const u8, command: []const u8, quoted: []const u8) !void {
    if (std.mem.eql(u8, command, quoted)) return;
    const n = @min(command.len, quoted.len);
    var at: usize = 0;
    while (at < n and command[at] == quoted[at]) at += 1;
    std.debug.print("{s}: command {d} bytes, quotation {d} bytes, first difference at {d}\n", .{
        label, command.len, quoted.len, at,
    });
    return error.Mismatch;
}

fn markedExample(doc: []const u8, lead: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, doc, lead) orelse return null;
    const rest = doc[at + lead.len ..];
    const fence = "#+begin_example\n";
    const begin = std.mem.indexOf(u8, rest, fence) orelse return null;
    const body = rest[begin + fence.len ..];
    const end = std.mem.indexOf(u8, body, "#+end_example") orelse return null;
    return body[0..end];
}

fn goldenStdout(sheet: []const u8, title: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, sheet, title) orelse return null;
    const rest = sheet[at + title.len ..];
    const mark = "--- stdout\n";
    const begin = std.mem.indexOf(u8, rest, mark) orelse return null;
    const body = rest[begin + mark.len ..];
    const end = std.mem.indexOf(u8, body, "--- stderr\n") orelse return null;
    return body[0..end];
}

fn commandStdout(section: ?[]const u8) ?[]const u8 {
    const body = section orelse return null;
    if (body.len == 0 or body[body.len - 1] != '\n') return null;
    return body[0 .. body.len - 1];
}

fn moduleDoc(source: []const u8) ?[]const u8 {
    const open = std.mem.indexOf(u8, source, "\"\"\"") orelse return null;
    const rest = source[open + 3 ..];
    const close = std.mem.indexOf(u8, rest, "\"\"\"") orelse return null;
    return rest[0..close];
}

fn sentencesAlone(doc: []const u8) bool {
    var i: usize = 0;
    while (i < doc.len) : (i += 1) {
        const c = doc[i];
        if (c != '.' and c != '?' and c != '!') continue;
        if (i + 1 < doc.len and doc[i + 1] != ' ' and doc[i + 1] != '\n') continue;
        var j = i + 1;
        while (j < doc.len and (doc[j] == ' ' or doc[j] == '\t')) j += 1;
        if (j < doc.len and doc[j] != '\n') return false;
    }
    return true;
}
