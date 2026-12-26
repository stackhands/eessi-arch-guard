# Comparator challenges

`formal/ComparatorChallenges/Model.lean` is the shared vocabulary.
Each challenge module imports it and states its theorems with `sorry`.
`formal/FuzzInputs.lean` and `formal/SyslogHost.lean` import the same vocabulary and prove those statements.
[Comparator](https://github.com/leanprover/comparator) checks that both modules state the same theorems.
It also checks that the solution uses only `propext`, `Quot.sound` and `Classical.choice`.

| Challenge | Theorems |
|---|---|
| `FuzzStep.lean` | `fuzz_step_is_safe`, `fuzz_step_is_bounded`, `debug_lane_keeps_traces` |
| `Cgroup.lean` | `cgroup_escape_refused`, `cgroup_inside_climb_kept`, `cpu_ids_below_max` |
| `Config.lean` | `timeout_in_range`, `args_last_value_wins`, `config_stops_at_section` |
| `Syslog.lean` | `syslog_round_trip`, `pen_is_canonical` |
| `Text.lean` | `compact_idempotent`, `commas_then_compact`, `env_first_wins`, `lines_have_no_end`, `lower_idempotent` |
| `SyslogHost.lean` | `reversible_host` |

Each `.json` file names the challenge module, the solution module, the theorem names and the permitted axioms.

## Run the check

```sh
zig build comparator
```

`zig build formal` runs the same check in the same step as the existing Lean 4 and Temporal Logic of Actions checks.

Install `comparator`, `landrun` and `lean4export` on `PATH` to use Comparator.
Lean 4.34.1 is the pinned toolchain, so use the standalone Comparator.
`COMPARATOR` names another Comparator binary.

The same check by hand, from `formal/`:

```sh
lake build
lake env comparator ComparatorChallenges/Cgroup.json
```

## Fallback

`formal/comparator_check.zig` uses its fallback when `comparator` is absent from `PATH`.
The fallback builds both modules with `lake build`.
It then exports each challenged theorem from the challenge module and from the solution module with `formal/ExportStatement.lean`.
The export holds the theorem's type, the declarations that type uses, and the axioms its proof uses.
The fallback compares the two statements line by line and refuses any axiom outside the permitted list.
The exports are written to `.zig-cache/comparator-fallback/`.

`zig build comparator -Dcomparator-mode=fallback` forces the fallback.
`zig build comparator -Dcomparator-mode=comparator` requires `comparator` on `PATH`.

The fallback trusts the Lean kernel that built the solution.
Comparator is the stronger check and is used whenever it is installed.
