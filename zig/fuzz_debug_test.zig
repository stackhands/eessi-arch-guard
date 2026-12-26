//! The Debug unit-test lane: error return traces and allocation traces
//! are kept.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

fn innerProbe() error{Probe}!void {
    return error.Probe;
}

fn outerProbe() error{Probe}!void {
    try innerProbe();
}

test "the Debug lane keeps error return traces" {
    if (builtin.optimize != .debug or builtin.strip_debug_info) return error.SkipZigTest;
    try testing.expect(builtin.have_error_return_tracing);
    outerProbe() catch {
        const trace = @errorReturnTrace() orelse return error.TestUnexpectedResult;
        try testing.expect(trace.index > 0);
        return;
    };
    return error.TestUnexpectedResult;
}

test "the Debug lane keeps allocation traces" {
    if (builtin.optimize != .debug or builtin.strip_debug_info) return error.SkipZigTest;
    if (!std.debug.sys_can_stack_trace) return error.SkipZigTest;
    try testing.expect(testing.allocator_instance.stack_trace_size > 0);
    const block = try testing.allocator.alloc(u8, 64);
    defer testing.allocator.free(block);
    @memset(block, 0);
}
