const std = @import("std");
const zon = @import("build.zig.zon");

/// The static binary, stripped unless built for debugging, with the
/// commit -Dcommit names; and the steps docs, test and suite.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{ .abi = .musl, .cpu_model = .baseline } });
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    // Debug info carries absolute build paths; a release binary leaves it
    // out so two builds of one commit are byte-identical.
    const strip = b.option(bool, "strip", "Leave out debug info (default: on for release builds)") orelse (optimize != .debug);
    const commit = b.option([]const u8, "commit", "Commit the binary is built from") orelse "unknown";

    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);
    options.addOption([]const u8, "commit", commit);

    const common = b.dependency("zig_common", .{ .target = target, .optimize = optimize });
    const mod = b.createModule(.{
        .root_source_file = b.path("zig/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
        .imports = &.{
            .{ .name = "zig_common", .module = common.module("zig_common") },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    const exe = b.addExecutable(.{ .name = "eessi-arch-guard", .root_module = mod, .linkage = .static });
    b.installArtifact(exe);

    // The Zig autodoc site, into <prefix>/docs (pixi task autodoc). A compile
    // of its own: asking the installed one for docs would add -femit-docs to
    // every build of the binary.
    const doc_exe = b.addExecutable(.{ .name = "eessi-arch-guard", .root_module = mod });
    const docs = b.addInstallDirectory(.{
        .source_dir = doc_exe.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });
    b.step("docs", "Generate the API reference").dependOn(&docs.step);

    const unit = b.addTest(.{ .root_module = mod });
    const test_step = b.step("test", "Run the Zig unit tests");
    test_step.dependOn(&b.addRunArtifact(unit).step);

    // The Python test suite against this binary, run in the build root:
    // -s tests is relative, and zig build may be started in a subdirectory.
    const suite = b.addSystemCommand(&.{ "bash", "-c", "TOOL_BIN=\"$0\" exec python3 -m unittest discover -s tests" });
    suite.addArtifactArg(exe);
    suite.setCwd(b.path("."));
    suite.expectExitCode(0);
    // The cache hashes the binary, not the Python files the suite reads.
    suite.has_side_effects = true;
    b.step("suite", "Run the Python test suite against the binary").dependOn(&suite.step);
}
