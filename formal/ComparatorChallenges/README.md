# Comparator challenges

`formal/ComparatorChallenges/Model.lean` is the shared vocabulary.
Each challenge module imports its vocabulary and establishes the statements that the comparator checks against the solution module.
`formal/FuzzInputs.lean` and `formal/SyslogHost.lean` import the same vocabulary and establish those statements.
`EnvRuleLine`, `Explain`, `GuardLaunch`, `CheckConfig`, `ShellBook`, `CpuFlagsTail`, `BashNumber`, `CompareConfig`, `SiteCheck`, `FuzzSeeds`, `StatxWait` and `ChallengeDiscovery` each have a model of their own in `NAMEModel.lean`.
`formal/NAME.lean` and the challenge `NAME.lean` both import that model.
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
| `EnvRuleLine.lean` | `exact_export_kept`, `over_export_skipped`, `exact_unset_kept`, `over_unset_skipped`, `earlier_and_exact_stay` |
| `Explain.lean` | `explained_decision_is_guard_decision`, `explained_decision_is_guard_decision_any`, `explain_strict_failed_exits_78`, `explain_strict_status_any`, `empty_recorded_field_is_environment`, `present_recorded_field_is_decision`, `recorded_field_any` |
| `GuardLaunch.lean` | `executable_archdetect_is_direct`, `plain_archdetect_goes_to_bash`, `lmod_is_python`, `later_set_wins`, `unset_removes`, `untouched_stays` |
| `CheckConfig.lean` | `findings_name_real_lines`, `clean_file_has_no_findings`, `site_package_keys_accepted`, `exit_status_follows_findings`, `bad_lines_are_reported` |
| `ShellBook.lean` | `untouched_level_returns`, `high_level_resets`, `sourced_level_drops`, `cleared_level_is_zero`, `fragment_level_1001_ends_at_one`, `fragment_level_2147483648_ends_at_one`, `fragment_level_2147483649_ends_at_zero`, `untouched_pwd_is_cwd`, `logical_pwd_stays`, `set_pwd_stays`, `cleared_pwd_is_absent` |
| `CpuFlagsTail.lean` | `cpuinfo_read_max_is_16_mib`, `tail_dropped`, `complete_kept`, `exact_kept`, `newline_at_cap_kept`, `cut_without_newline_is_empty`, `short_file_kept` |
| `BashNumber.lean` | `bash52_rejects_trailing_newline`, `bash53_skips_trailing_space`, `trailing_word_is_unreadable`, `release_follows_version`, `unknown_host_is_bash52`, `host_read_only_on_difference` |
| `CompareConfig.lean` | `identical_configs_no_diff`, `identical_fields_no_diff`, `symlink_refused`, `nonregular_refused`, `missing_file_usage`, `compare_needs_file`, `unset_value_differs_from_removal`, `removal_differs_from_unset_value`, `unset_value_agrees`, `removal_agrees`, `removal_renders_unset`, `terminated_is_usage`, `terminated_no_diff` |
| `SiteCheck.lean` | `countFits_absent`, `countFits_iff`, `countFits_bound`, `countFits_past`, `missing_revision_is_invalid`, `older_revision_is_behind`, `current_revision_is_ok`, `found_without_minimum_is_ok`, `exit_codes` |
| `FuzzSeeds.lean` | `moved_seed_keeps_bytes`, `moved_seed_is_in_source`, `draws_frame_as_smith_reads`, `seed_is_read_whole`, `binary_name_refused`, `binary_content_refused`, `plain_or_absent_corpus_accepted`, `every_step_waits_for_corpus` |
| `StatxWait.lean` | `recv_blocks_when_idle`, `hung_listener_drops`, `ready_receives`, `wait_stays_in_bound`, `handoff_ends_without_fd`, `reap_ends_after_kill`, `watched_stat_signals`, `compare_match_exits_two`, `plain_other_dies_by_term`, `compare_other_stays_quiet`, `watched_closes_listener`, `missing_listener_is_already_killed` |
| `ChallengeDiscovery.lean` | `every_json_found`, `other_entries_skipped`, `found_in_name_order`, `empty_set_refused`, `unnamed_challenge_refused`, `checked_equals_found`, `build_before_check` |

Each `.json` file names the challenge module, the solution module, the theorem names and the permitted axioms.
`formal/comparator_check.zig` discovers its challenges from the JSON files in `formal/ComparatorChallenges/`.
It takes every `*.json` file directly in `formal/ComparatorChallenges/`, in the byte order of the file names, and skips names that start with a dot.
It fails when that directory is missing or has no such file.
The check also fails when no JSON file names one of the challenge modules as its `challenge_module`.
Every `*.lean` file directly in that directory is a challenge module, except vocabulary files, whose names end in `Model.lean`.
A new challenge therefore needs no edit to `formal/comparator_check.zig`.

## Run the check

```sh
zig build comparator
```

`zig build formal` runs the same check in the same step as the existing Lean 4 and Temporal Logic of Actions checks.
In both modes, the check builds the challenge module and the solution module of each challenge with `lake build` before it checks that challenge.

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
The fallback exports each challenged theorem from the challenge module and from the solution module with `formal/ExportStatement.lean`.
The export records the theorem's type, the declarations that type uses, and the axioms its derivation uses.
The fallback compares the two statements line by line and refuses any axiom outside the permitted list.
The exports are written to `.zig-cache/comparator-fallback/`.

`zig build comparator -Dcomparator-mode=fallback` forces the fallback.
`zig build comparator -Dcomparator-mode=comparator` requires `comparator` on `PATH`.

The fallback trusts the Lean kernel that built the solution.
Comparator is the stronger check and is used whenever it is installed.

## Shared checker

`formal/comparator_check.zig` is an unchanged copy of the canonical `formal/comparator_check.zig` in [zig-common](https://github.com/stackhands/zig-common/blob/develop/formal/comparator_check.zig).
`formal/comparator_check.sha256` records the SHA-256 of that file and the zig-common commit it was copied from.
Change the checker in zig-common first, then copy it here and update `formal/comparator_check.sha256`.
