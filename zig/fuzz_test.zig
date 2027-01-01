//! Root of the eessi-arch-guard fuzz tests.
//! `zig build test` replays the committed corpus.
//! `zig build fuzz` runs these tests in safe optimization under a bounded
//! --fuzz limit.
test {
    _ = @import("fuzz_corpus.zig");
    _ = @import("fuzz_corpus_test.zig");
    _ = @import("fuzz_scratch.zig");
    _ = @import("fuzz_main_test.zig");
    _ = @import("fuzz_checkconfig_test.zig");
    _ = @import("fuzz_shelllevel_test.zig");
    _ = @import("fuzz_guard_test.zig");
    _ = @import("fuzz_text_test.zig");
    _ = @import("fuzz_debug_test.zig");
    _ = @import("pydecode.zig");
}
