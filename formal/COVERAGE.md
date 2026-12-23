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
