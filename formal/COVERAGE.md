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
