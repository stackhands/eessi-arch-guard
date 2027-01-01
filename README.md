<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/logo/logo-dark.svg">
    <img src="branding/logo/logo-light.svg" alt="eessi-arch-guard" width="460">
  </picture>
</p>

# The eessi-arch-guard prolog

eessi-arch-guard is a Slurm TaskProlog that reloads an EESSI module stack when the task runs on a CPU or GPU other than the target recorded at `module load`. The EESSI module chooses that target once. Lmod keeps the recorded `MODULEPATH` and the `EBROOT*` paths until the stack is purged and loaded again. The prolog does that purge and load on the compute node, before `execve`, and prints the environment delta for `slurmstepd` to apply.

## When to install the guard

Skip the guard when jobs load EESSI themselves: `sbatch --export=NONE`, or a batch script that loads the module, runs archdetect on the compute node.
You need it where a task inherits a stack loaded on another node type: `srun` from a login shell that loaded EESSI, and `sbatch --export=ALL`.
In a batch script, `module reload` at the top is enough for the batch step and the `srun` steps it starts: on a zen4 node, a job from a zen2 login node with `EESSI/2026.06` and `GSL/2.8-GCC-15.2.0` loaded went from `x86_64/amd/zen2` to `x86_64/amd/zen4` on `module reload`, because the EESSI module runs archdetect again.
The guard is for what no script covers: `srun ./a.out` from a login shell or an `salloc` shell that loaded EESSI, and batch scripts written without an explicit reload.

Measured on a Slurm 26.05.5 cluster with EESSI 2026.06 and `GSL/2.8-GCC-15.2.0` loaded on a zen2 login node, run on a zen4 node ([the how-to](docs/orgmode/howto/use-as-a-user-task-prolog.org) has all four cases):

| How the task started | `EESSI_SOFTWARE_SUBDIR` in the task |
|---|---|
| `srun` on a zen4 partition, no guard | `x86_64/amd/zen2` |
| `srun` on a zen4 partition, guard as task prolog | `x86_64/amd/zen4` |

The guard runs once per task, so its own cost is per rank.
`tests/measure_noop.py`, 50 runs on one x86_64 workstation with the test stub for `eessi_archdetect.sh`, the case where nothing needs reloading; wall time per process, not a production-node measurement:

| | cold, archdetect each run | warm, cached for the job step |
|---|---|---|
| Static binary, ReleaseSafe | 3.5 ms | 0.17 ms |

192 ranks on a node start the binary 192 times, about 0.03 s of process time per step.

Documentation: <https://stackhands.github.io/eessi-arch-guard/>, built from the Org pages in `docs/orgmode/`: a tutorial, how-to guides, explanation, and a reference, including the API generated from the Zig code.

```console
pixi run -e docs docbld
```

The HTML is written to `docs/build/html`. `docs/orgmode/contributing.org` says how to write a page.

Release archives include bash and zsh completion files in `share/completions` and a man page in `share/man`; `tests/test_cli_assets.py` checks that they name every option of `--help`. Fish completions are omitted.

## Install the prolog

The static binary is the prolog. It runs once per task, takes about 3.5 ms cold, and needs no Python or library on the node. Take it from a [release](https://github.com/stackhands/eessi-arch-guard/releases) and install it as root:

```bash
v=0.7.2 arch=x86_64   # or aarch64
curl -LO "https://github.com/stackhands/eessi-arch-guard/releases/download/v${v}/eessi-arch-guard-${v}-${arch}-linux-musl"
curl -LO "https://github.com/stackhands/eessi-arch-guard/releases/download/v${v}/SHA256SUMS"
sha256sum --check --ignore-missing SHA256SUMS
sudo install -m 755 "eessi-arch-guard-${v}-${arch}-linux-musl" /usr/local/sbin/eessi-arch-guard
```

```
TaskProlog=/usr/local/sbin/eessi-arch-guard
```

To build it, run `zig build -Drelease=true` with Zig 0.17.1; the binary is `zig-out/bin/eessi-arch-guard`.

The release also has wheels for x86_64 and aarch64 Linux (glibc 2.17 or newer): `cp39-abi3` for every CPython from 3.9 with the GIL, and `cp314t` for the free-threaded build, which installs no abi3 wheel. `pip` picks the one that fits. `pip install eessi_arch_guard-*.whl` installs a package that carries the same binary: the `eessi-arch-guard` console script and `python3 -m eessi_arch_guard` start it with the arguments they were given, replacing the Python process through `eessi_arch_guard._launch`, a small C extension that calls `execv(2)`. The extension uses only the stable ABI on a GIL CPython and declares free-threading support on the others. The launcher looks for the bundled binary, then for an executable `eessi-arch-guard` on `PATH`, and otherwise exits 127 with a message. Point `TaskProlog` at the binary, not at the console script: the prolog then starts no interpreter. The worked install, the config file, and the failure messages are in `docs/`.

Optional site tools live in `share/`, each with a how-to:

- `SitePackage.lua` provides Lmod hooks that warn at module load, track module usage, and omit toolchain modules from default listings: [Warn at module load](docs/orgmode/howto/warn-at-module-load.org).
- `eessi-arch-guard --check-mount` checks that the site module tree precedes the EESSI tree and that the repository sits on a cvmfs mount: [Check the client mount](docs/orgmode/howto/check-the-client-mount.org).
  `share/sitepath.py` takes the same options and runs it.
  It reads `EESSI_CVMFS_REPO`, `EESSI_SITE_SOFTWARE_PATH`, `EESSI_SOFTWARE_PATH` and `MODULEPATH` when the matching option is absent.
  With `--json`, the same check prints one JSON line instead of the text report.
- `eessi-arch-guard --check-revision --stat FILE [--min N]` reads the CernVM-FS (`CVMFS`) client revision from `cvmfs_config stat` output, the `REVISION` column of the plain form or the `Revision` line of `stat -v`, and compares it with a minimum: [Check the client revision](docs/orgmode/howto/check-the-client-revision.org).
  `share/cvmfsrev.py` takes the same options and runs it.
  With `--json`, the same check prints one JSON line instead of `revision N`.
- `eessi-arch-guard --compare-config FILE` evaluates the guard decision under the configuration in use and under `FILE`.
  It prints each decision field whose value differs.
  The comparison writes no cache and no state.
  Exit 0 means the decisions agree, exit 1 means a field differs, and exit 2 means a usage or read error.
  A call that has not returned 5 seconds after the time limit writes nothing and exits 2.
  The comparison reads the stored change of an environment variable, so a rule that sets it to unset differs from a rule that removes it.
  A removal is still written as unset.
  A SIGTERM during the comparison writes nothing and exits 2.
  With `--json`, the comparison is one JSON line whose `schema_version` is 1.
- `eessi-arch-guard --check-config [FILE]` reports each line of `FILE` that the guard or the site package ignores or refuses.
  Each finding gives the line number and the reason.
  The site package keys `hide_toolchains`, `warn_accel_mismatch` and `usage_tracking` are accepted on any line.
  Without `FILE`, it reads `/etc/eessi-arch-guard.conf` or the `eessi-arch-guard.conf` beside the program.
  The file may be owned by any user.
  The check reads a regular file and refuses a symbolic link.
  The check runs no chain, writes no cache and sends no syslog event.
  Exit 0 means no line is reported, exit 1 means a line is reported, and exit 2 means a read error.
  A call still running 5 seconds after the time limit and a SIGTERM also exit 2.
  With `--json`, the findings are one JSON line whose `schema_version` is 1.

## Flags and environment

```
eessi-arch-guard [--shell] [--strict] [--dry-run] [--explain] [--json] [--chain PATH] [--timeout SEC] [--syslog TARGET] [--restore] [-h|--help] [--version]
eessi-arch-guard --check-submit --partition NAME [--constraint NAME] [--eb-stack PATH] [--json]
eessi-arch-guard --check-submit --target TARGET [--eb-stack PATH] [--json]
eessi-arch-guard --check-mount [--repo PATH] [--site PATH] [--eessi PATH] [--modulepath PATH] [--mountinfo FILE] [--require-input] [--json]
eessi-arch-guard --check-revision --stat FILE [--min N] [--json]
eessi-arch-guard --compare-config FILE [--json]
eessi-arch-guard --check-config [FILE] [--json]
```

`--shell` prints bash assignments.
`--strict` returns status 78 for a failed decision or unexpected exception; successful reloads, no-ops and intentional skips return zero.
The default TaskProlog failure policy is unchanged.
`--dry-run` loads the configuration, validates `--chain`, inspects the cache read-only, probes CPU and accelerator targets, and prints the decision it would make for the current node and job environment without executing `--chain`, writing cache or state, sending syslog events, or changing the environment.
`--explain` prints the recorded EESSI target, the target detected on this node, and whether the guard reloads the module stack or keeps it.
The explanation is read-only and writes no cache and no state.
`--explain` replaces `--shell`, `--dry-run` and `--check-submit` when they are given together.
`--explain --strict` exits 78 when the decision is `failed`, and exits 0 otherwise.
With `--json`, that explanation is one line with `kind` `explain` and `schema_version` 1.
`--check-submit` maps `--partition NAME` and optional `--constraint NAME` through the site configuration, or takes the CPU target itself from `--target TARGET` (for example `x86_64/amd/zen4`) with no site configuration, then uses `--eb-stack PATH` (or configured `eb_stack`) to check `LOADEDMODULES` against the target module tree without changing it.
The trees EESSI-extend installs into count too: `EESSI_USER_INSTALL`, `EESSI_PROJECT_INSTALL`, and `HOME/eessi` when neither of those is set, each at `versions/EESSI_VERSION/software/OS/TARGET/modules/all`.
With `--json`, that check prints one object with `schema_version` 1 instead of the text summary.
`--json` prints one line of JSON with the decision summary on stdout instead of prolog or shell lines on a normal run; with `--dry-run`, it emits the same decision fields plus the diagnostic keys; with `--explain`, it emits the explanation; with `--check-submit`, it emits the check document; with `--check-mount` and `--check-revision`, it emits that check's document instead of the text report.
Under `--compare-config`, that line reports the comparison document.
Under `--check-config`, it reports the findings document.
`--chain PATH` runs an existing task prolog first.
`--timeout SEC` bounds the decision.
`--syslog TARGET` emits structured Request for Comments (RFC) 5424 or native `systemd-journald` events (`journald`, `syslog`, `unix:///path`, `journal+unix:///path`, `udp://host:port`, `tcp://host:port`), falling back to config `syslog` and then `EESSI_ARCH_GUARD_SYSLOG` when the config names no target. Each event carries a stable `MSGID` (`EESSI_ARCH_RELOAD` on reload, `EESSI_ARCH_FAIL` on failure, and `EESSI_ARCH_SKIP` / `EESSI_ARCH_NOOP` when `EESSI_ARCH_GUARD_SYSLOG_ALL=1` or config `syslog_all = 1`).
RFC 5424 messages use `[archGuard@<PEN> ...]` structured data (`DEFAULT_SYSLOG_PEN` / `32473`, the Internet Assigned Numbers Authority (IANA) RFC 5398 and RFC 5424 section 6.3.2 documentation placeholder until `EESSI_ARCH_GUARD_SYSLOG_PEN` or config `syslog_pen` sets a site or project Private Enterprise Number (PEN)); native journald records emit `MESSAGE`, `PRIORITY`, `SYSLOG_IDENTIFIER`, `SYSLOG_FACILITY`, `MSGID`, `ARCH_GUARD_KIND`, `ARCH_GUARD_CACHED`, `ARCH_GUARD_STRICT`, `ARCH_GUARD_WAS`, `ARCH_GUARD_NOW`, `ARCH_GUARD_CAUSE`, `SLURM_JOB_ID`, `SLURM_STEP_ID`, and `SLURM_LOCALID`.
`--restore` is the helper the prolog execs.
`-h` and `--help` print the usage text.
`--version` prints the version.

The prolog compares `EESSI_SOFTWARE_SUBDIR` and `EESSI_ACCEL_SUBDIR` with `eessi_archdetect.sh`, walking `<EESSI_PREFIX>/software/<EESSI_OS_TYPE>/<candidate>/software`. It may set `EESSI_SOFTWARE_SUBDIR_OVERRIDE` and drop a stale `EESSI_ARCHDETECT_OPTIONS`. Opt-out and pins: `EESSI_ARCH_GUARD=0`, `EESSI_ARCHDETECT_OPTIONS_OVERRIDE`, `EESSI_ACCELERATOR_TARGET_OVERRIDE`. Loud results set `EESSI_ARCH_GUARD_FAILED`. `EESSI_ARCH_GUARD_MISSING=ignore` restores silence when no software directory exists. `EESSI_ARCH_GUARD_VERBOSE=1` writes skip reasons to stderr; Slurm discards a TaskProlog's stderr, so read them by running the guard by hand inside a task. `EESSI_ARCH_GUARD_RELOADED` is `was->now`. Cache files sit under `TMPDIR` if that directory exists, otherwise `/tmp`, and open with `O_NOFOLLOW`. Both the cache file and its `.lock` stay there after the job. Its lookup key includes `LOADEDMODULES`, `MODULEPATH`, `EESSI_INIT_PREFIX`, `EESSI_PROC_CPUINFO`, `PATH`, the task's allowed processors, and `CUDA_VISIBLE_DEVICES`, `ROCR_VISIBLE_DEVICES`, `GPU_DEVICE_ORDINAL`, `SLURM_STEP_GPUS`, and `SLURM_GPUS_ON_NODE` when those are set. `LMOD_CMD` is the module command the helper execs. `SLURM_CPU_BIND_LIST` and `SLURM_CPU_BIND` name the processors the task will run on, as a mask, a CPU list, or a `cpu[0-3]` hostlist; together with the cpuset and the affinity mask they limit the cpuinfo archdetect sees. `SLURM_JOB_ID`, `SLURM_STEP_ID`, and `SLURM_LOCALID` (local task 0) scope the cache and the `print` line. The helper process is the binary started again with `--restore`, with `PATH`, `HOME`, `LANG`, `LC_ALL`, `TMPDIR`, and `EESSI_ARCH_GUARD_WORKDIR` in its environment.

Without `--strict` the decision cache is in a private `TMPDIR`, else a private `XDG_RUNTIME_DIR`, else `TMPDIR` as it is, else `/tmp`; the guard never removes it. Strict restores and caches use an existing private directory owned by the caller: `EESSI_ARCH_GUARD_WORKDIR`, then `TMPDIR`, then `XDG_STATE_HOME/eessi-arch-guard` (or `HOME/.local/state/eessi-arch-guard`). The base must exist and is never created or widened by the guard. Strict mode has no shared temporary-directory fallback.

Outside strict mode the cache falls back to `/tmp`, which other users can write. The guard trusts a cache or lock file only when it is a regular file owned by the caller, with one link and no group or other permission bits, checked on the open descriptor; opening with non-blocking flags prevents a named pipe at that path from stalling the guard. A cached entry that changes `LD_*`, `SLURM_*`, `BASH_FUNC_*` or any other denylisted name is ignored and the decision is made again. During reload, `LD_LIBRARY_PATH` is updated for the new target while all other `LD_*` variables are dropped.

The helper never emits `SLURM_*`, `BASH_FUNC_*`, `TMPDIR`, `BASH_ENV`, or shell bookkeeping from the task environment. The full denylist is `_`, `SHLVL`, `PWD`, `OLDPWD`, `TMPDIR`, `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `BASH_XTRACEFD`, `PS4`, `BASH_ARGC`, `BASH_ARGV`, `BASH_LINENO`, `BASH_SOURCE`, `BASH_VERSINFO`, `BASH_VERSION`, `DIRSTACK`, `EPOCHREALTIME`, `EPOCHSECONDS`, `FUNCNAME`, `GROUPS`, `HOSTNAME`, `HOSTTYPE`, `IFS`, `MACHTYPE`, `OPTERR`, `OPTIND`, `OSTYPE`, `PIPESTATUS`, `PPID`, plus any `BASH_FUNC_*` or `SLURM_*` name. `PS1`, `PS2`, `PS3`, and `PROMPT_COMMAND` are the exception: an unsafe new value is left unchanged. The restore asks Lmod for `python` output with `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `BASH_XTRACEFD`, and `PS4` removed, and Zig applies the environment changes.

The worked install, the config file, and the failure messages are in `docs/`.

## Develop

Zig 0.17.1 builds and tests the binary; the suite under `tests/` is Python 3.9 or newer and runs the binary as a black box.

```console
zig fmt --check build.zig build.zig.zon zig tests formal/comparator_check.zig
zig build test
zig build unit-debug
zig build fuzz
zig build fuzz-corpus-check
zig build comparator
zig build -Drelease=true
python3 -m pip install ruff jsonschema
ruff check src tests share
zig build suite -Drelease=true
zig build formal -Dtla2tools=/path/to/tla2tools.jar
```

`zig build fuzz` runs the fuzz tests of the parsers in safe optimization, bounded by `-Dfuzz-limit`.
Zig 0.17.1 prints a fuzz crash and still exits 0, so that step fails when the output names a crash.
`zig build fuzz-corpus-check` fails when `zig/fuzz_corpus/` contains a binary file, a `.bin` or `.gz` name in any letter case, a directory or a symlink.
Every test run under `zig build test`, `zig build fuzz-tests`, `zig build fuzz` and `zig build suite` waits for that check.
The named steps under `zig build test`, such as `zig build unit-debug`, wait for it too.
`zig build unit-debug` runs the unit tests in an unstripped Debug build that keeps error and allocation traces.
`zig build comparator` checks the Lean 4 theorems named in `formal/ComparatorChallenges/README.md` against their challenges.
`zig build formal` checks the Lean 4 proofs in `formal/`.
It also checks the Temporal Logic of Actions models there.
Each broken variant must fail.
It needs `lean` from elan and `java`.
`-Dtla2tools=/path/to/tla2tools.jar` names `tla2tools.jar`.
`formal/lean-toolchain` pins `leanprover/lean4:v4.34.1`.
elan reads that pin from `formal/`.
The first Lean run needs the network to install that toolchain.
CI omits `zig build formal`.

A test that pins a whole output compares it with a file under `tests/golden/`; `RECORD=1` rewrites those files from the binary, and the diff is the review. Tests that put a root-owned configuration file beside the binary call `sudo` and need passwordless `sudo`. [COMPAT.md](COMPAT.md) records the differences from the Python guard of releases before 0.4, for sites that move off it.

Copyright eessi-arch-guard developers

## Lesson

The [stackhands lesson](https://supersurf.rgoswami.me/stackhands/) runs `eessi-arch-guard` on a production cluster. Each step shows the command, the output it printed, and the EasyBuild, EESSI and Slurm commands that do the same job by hand. Its [reference page](https://supersurf.rgoswami.me/stackhands/reference.html) maps every command to an episode.

- [Guarding heterogeneous jobs](https://supersurf.rgoswami.me/stackhands/03-guarding-heterogeneous-jobs.html)

<!-- stackhands:begin -->
## Part of stackhands

eessi-arch-guard is one of the [stackhands](https://github.com/stackhands) tools for building, installing and maintaining an HPC software stack with EasyBuild on top of EESSI. See [supersurf.rgoswami.me](https://supersurf.rgoswami.me/) for the full stack walkthrough and comparison with stock EasyBuild, EESSI and Slurm.

| Tool | Job | Docs |
|---|---|---|
| [eb-stack](https://github.com/stackhands/eb-stack) | Turn conda-forge, Spack, PyPI, `CRAN` and Cargo recipes into easyconfigs; solve, shard and plan an EasyBuild build list | [docs](https://eb-stack.rgoswami.me/) |
| [eb-staged-rebuild](https://github.com/stackhands/eb-staged-rebuild) | Rebuild an installation beside the live one and swap it in, for a stack outside CernVM-FS that jobs read during the rebuild | [docs](https://stackhands.github.io/eb-staged-rebuild/) |
| **eessi-arch-guard** | Reload EESSI and apply hardware-keyed [[env]] rules in a Slurm task that inherited a stack loaded for another CPU or GPU, as srun from a login shell does | [docs](https://stackhands.github.io/eessi-arch-guard/) |
| [eb-local](https://github.com/stackhands/eb-local) | Build on EESSI-extend inside a Slurm job's node-local disk, compile with run-path (RPATH), list/uninstall per CPU target, and export/promote/import signed relocatable module closures | [docs](https://stackhands.github.io/eb-local/) |
| [eb-keep-logs](https://github.com/stackhands/eb-keep-logs) | Keep a failed EasyBuild command's own output, which --tmp-logdir does not; rotate a pipeline's log tree | [docs](https://stackhands.github.io/eb-keep-logs/) |
| [eb-pipeline](https://github.com/stackhands/eb-pipeline) | Drive a site's EasyBuild builds and signed closure publication from one site file, through eb-stack, eb-local, eb-staged-rebuild and eb-keep-logs | [docs](https://stackhands.github.io/eb-pipeline/) |
| [rfc9162](https://github.com/stackhands/rfc9162) | Append-only Merkle logs hashed as RFC 9162, with tiled storage and signed checkpoints | [docs](https://stackhands.github.io/rfc9162/) |
| [zig-common](https://github.com/stackhands/zig-common) | The shared Zig library under the Zig tools: system calls, checked files, Executable and Linkable Format (ELF)/relocation/swap primitives, and child processes | [docs](https://stackhands.github.io/zig-common/) |
| [easybuild-workflow-template](https://github.com/stackhands/easybuild-workflow-template) | Content-addressed Snakemake workflow template for reproducible EasyBuild user prefixes and closure exports on EESSI | [docs](https://stackhands.github.io/easybuild-workflow-template/) |
<!-- stackhands:end -->
