`formal/comparator_check.zig` is now an unchanged copy of the shared checker in zig-common, and `formal/comparator_check.sha256` records its SHA-256.
`zig build comparator` discovers its challenges from the JSON files in `formal/ComparatorChallenges/` and builds the two modules of each challenge before checking it.
`zig build comparator` checks the 7 theorems of `ChallengeDiscovery` against a challenge in `formal/ComparatorChallenges/`.
