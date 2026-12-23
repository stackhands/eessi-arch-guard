# Formal coverage

`zig build formal -Dtla2tools=/path/to/tla2tools.jar` runs every check on this page.
It needs `lean` from elan and `java`.
`-Dtla2tools=/path/to/tla2tools.jar` names `tla2tools.jar`.
`formal/lean-toolchain` pins `leanprover/lean4:v4.34.1`.
elan reads that pin from `formal/`.
The first Lean run needs the network to install that toolchain.
The Lean 4 file `formal/SiteCheck.lean` covers `gate` and `countFits` in `zig/sitetools.zig`.
A missing revision is invalid.
An older revision is behind.
A revision that meets the minimum is ok.
A found revision with an absent minimum is ok.
An absent count fits.
A count past a signed 64-bit integer exceeds that bound.
`exitOf` is 0, 1, or 2 for ok, behind, and invalid.
The Temporal Logic of Actions model `formal/SiteCheck.tla` covers `runMountImpl` and `finishMount` in `zig/sitetools.zig`.
`OneJsonLine` requires the JSON report to be one line.
A missing site or software-stack input is a usage error under `MissingInputIsUsage`.
`TableNeedsInputs` allows the mount table to be read only after both inputs are present.
`formal/SiteCheck.cfg` assigns the values those functions use.
`formal/SiteCheck-broken.cfg` writes two JSON lines.
On that config the model checker must report a violation of `OneJsonLine`.
`formal/SiteCheck-broken-usage.cfg` reports a missing input as success.
That run must report a violation of `MissingInputIsUsage`.
`formal/SiteCheck-broken-table.cfg` reads the mount table with an input missing.
The checker must then report a violation of `TableNeedsInputs`.
Nine files in `formal/broken` each state one theorem from `formal/SiteCheck.lean` the wrong way.
`formal/broken/CountFitsIff.lean` refuses a count of `i64Max`, and `countFits_iff` fails.
`lean` must reject each of them.
Each Lean command runs in `formal/`.
One `lean --version` run in that directory finishes before the other Lean checks.
That run must report Lean 4.34.1.
Each broken Lean file must say that its claim is false.
Each broken Temporal Logic of Actions config must name the invariant it violates.

`formal/EnvRuleLine.lean` covers `applyEnvRules` in `zig/main.zig` and `render` in `zig/envmap.zig`.
A prolog export of 4094 bytes, newline included, is kept.
A prolog export of 4095 bytes is left out.
An unset line uses the same two bounds.
An earlier published length stays when a later length is left out.
The Temporal Logic of Actions model `formal/EnvRuleLine.tla` covers the same two functions.

Max stands for the Slurm 17.11 read of 4094 bytes.
`formal/EnvRuleLine.cfg` sets Max to 4.
The queue is the lengths 1, Max, and Max + 1.
Lean uses 4094 itself.
A length equal to the limit is kept.
`zig build formal` runs that config.
The same step runs Lean in `formal/`, so `formal/lean-toolchain` selects Lean 4.34.1.
One `lean --version` run finishes before any Lean file is checked.

`formal/EnvRuleLine-broken-exact.cfg` sets `RefuseAtLimit = TRUE`.
A length equal to Max is left out.
The model checker reports a violation of `ExactKept`.
`OverSkipped` and `EarlierStays` hold on that run.
The published queue is the length 1.

`formal/EnvRuleLine-broken-over.cfg` sets `AcceptOver = TRUE`.
The length Max + 1 is published.
The model checker reports a violation of `OverSkipped`.
`ExactKept` and `EarlierStays` hold on that run.
The published queue is 1, Max, and Max + 1.

`formal/EnvRuleLine-broken-earlier.cfg` sets `DropEarlier = TRUE`.
The length Max + 1 clears the earlier length 1 and is not itself published.
The model checker reports a violation of `EarlierStays`.
`ExactKept` and `OverSkipped` hold on that run.
The published queue is Max.

`formal/broken/ExactKept.lean` claims the 4094-byte export is refused.
Lean rejects that claim.
`formal/broken/OverSkipped.lean` claims the 4095-byte export fits.
Lean rejects that claim.
`formal/broken/EarlierStays.lean` claims the earlier length is dropped.
Lean rejects that claim.
`formal/broken/ExactUnset.lean` claims the 4094-byte unset is refused.
Lean rejects that claim.
`formal/broken/OverUnset.lean` claims the 4095-byte unset fits.
Lean rejects that claim.
The `formal` build step requires each broken variant to fail on its intended property.

`formal/CpuFlagsTail.lean` covers `readCpuFlags` in `zig/guard.zig`.
The read keeps at most 16777216 bytes, which is 16 MiB.
A file no longer than that cap keeps every flags line, including a last line with no newline.
A read that goes past the cap drops the bytes after the last newline.
A flags line that ends on a newline at the cap is kept.
Past the cap, a flags line cut before its newline is left out.
The Temporal Logic of Actions model `formal/CpuFlagsTail.tla` covers the same function.

Max stands for the 16 MiB cap.
`formal/CpuFlagsTail.cfg` sets Max to 4.
The cut file is one byte longer than Max, and its second flags line is the truncated tail.
The exact file is Max bytes and its last line has no newline.
The read step keeps at most Max bytes and records whether another byte follows the cap.
The safe config finds 5 distinct states.
Lean uses 16777216 itself for the cap, and the same trim on a four-byte sample.
`zig build formal` runs this config with the prolog-line config.
The same step runs Lean in `formal/`, so `formal/lean-toolchain` selects Lean 4.34.1.

`formal/CpuFlagsTail-broken-tail.cfg` sets `KeepCutTail = TRUE`.
The truncated tail is parsed.
The model checker reports a violation of `TailDropped`.
`CompleteKept` and `ExactKept` hold on that run.
The parsed lines are the complete line, the tail, and the exact file.

`formal/CpuFlagsTail-broken-complete.cfg` sets `DropComplete = TRUE`.
The complete line ahead of the cut is left out.
The model checker reports a violation of `CompleteKept`.
`TailDropped` and `ExactKept` hold on that run.
The parsed line is the exact file.

`formal/CpuFlagsTail-broken-exact.cfg` sets `TreatExactAsCut = TRUE`.
The file that ends at Max is treated as a cut tail.
The model checker reports a violation of `ExactKept`.
`TailDropped` and `CompleteKept` hold on that run.
The parsed line is the complete line.

`formal/broken/FlagTailDropped.lean` claims the cut tail byte is kept.
Lean rejects that claim.
`formal/broken/FlagCompleteKept.lean` claims the complete line is dropped.
Lean rejects that claim.
`formal/broken/FlagExactKept.lean` claims the file that ends at the cap loses its flags line.
Lean rejects that claim.
`formal/broken/CpuinfoReadMax.lean` claims the read keeps 16777215 bytes.
Lean rejects that claim.
`formal/broken/NewlineAtCap.lean` claims a flags line that ends on a newline at the cap is dropped.
Lean rejects that claim.
`formal/broken/CutWithoutNewline.lean` claims a cut read with no newline keeps its bytes.
Lean rejects that claim.
`formal/broken/ShortFile.lean` claims a short file is dropped.
Lean rejects that claim.
The `formal` build step requires each broken variant to fail on its intended property.
