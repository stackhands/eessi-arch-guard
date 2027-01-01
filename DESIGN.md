# Architecture guard design

The EESSI module picks a CPU target once, at load time, and an accelerator target the same way. Both are written into `MODULEPATH` and into every path later modules export. Slurm sends that environment to the job. A task scheduled on another CPU or GPU then runs the submitting machine's binaries: illegal instruction, a silent slow path, or a missing GPU tree. `module load EESSI/<version>` inside the job runs the EESSI module again (checked on Lmod 9.4.5) and moves `MODULEPATH` to the tree its own detection picks, but Lmod then marks the other loaded modules inactive. `module reload`, unload/load, and swap leave the other modules inactive too. The sequence that works is: list the loaded modules, `module --force purge`, `module load EESSI/<version>` by its full name, then load the others in that order.

This design aims to specify which program reloads the environment and record the rejected shapes.

## Decision

A Slurm **TaskProlog** is still the place that can fix the environment. It is the wrong place to re-derive a shell and print the whole result as `export` lines. The prolog stays. The mechanism of the prototype, under "What was rejected", is retired.

The program:

1. Decides, in the static binary, whether this node is the target the loaded modules were built for. CPU detection is `eessi_archdetect.sh -a cpupath` on the processors the task may run on (the intersection of its affinity, its cpuset and the Slurm bind list) and then the first candidate that has `<EESSI_PREFIX>/software/<EESSI_OS_TYPE>/<candidate>/software`. Accelerator detection is `eessi_archdetect.sh accelpath`, compared raw with `EESSI_ACCEL_SUBDIR`. The `ccNN` to `ccN0` fallback stays inside the EESSI module, so reloading selects the right accelerator tree.
2. On a mismatch, restores modules in a helper: the same binary, exec'd as `<binary> --restore` (with `--strict` added when the guard has it), with a process environment that contains only `PATH`, `LANG`, `LC_ALL`, `HOME`, `TMPDIR`, and `EESSI_ARCH_GUARD_WORKDIR`; the last three name one new private directory in the restore workspace.
   The task environment passes as data on stdin rather than through the helper's process environment.
   Module names are argv to `LMOD_CMD`, after a whitelist check.
   The helper asks `LMOD_CMD` for `python` output after `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `BASH_XTRACEFD`, and `PS4` are removed, and Zig applies the environment changes.
   No apply script is written.
3. Emits the **delta** of that restore, and only lines Slurm can apply safely. Names match `^[A-Za-z_][A-Za-z0-9_]*$`. In the default (prolog) mode, values must omit CR, LF, and `NUL` bytes, and no line, newline included, may exceed the 4094 bytes Slurm 17.11 reads. Any value outside those bounds aborts the whole restore: the task keeps the environment it arrived with, and the prolog sets `EESSI_ARCH_GUARD_FAILED`. Prompt variables (`PS1`, `PS2`, `PS3`, `PROMPT_COMMAND`) are the exception: an unsafe new value is left unchanged instead of failing the restore. `SLURM_*`, `BASH_FUNC_*`, `TMPDIR`, `BASH_ENV`, and shell bookkeeping (`_`, `SHLVL`, `PWD`, `OLDPWD`, `SHELLOPTS`, `BASHOPTS`) are never emitted.
4. Refuses module names that fail `^[A-Za-z0-9_][A-Za-z0-9._+-]*(/[A-Za-z0-9_][A-Za-z0-9._+-]*)+$` (length at most 256), except a four-digit year such as `2026`, which matches `^[0-9]{4}$`. The EESSI entry must be exactly one `EESSI/<version>` name. A bad name triggers a failed restore instead of shell interpolation.
5. Fails loud, and still exits 0. The guard sets `EESSI_ARCH_GUARD_FAILED` and prints one line on a missing software directory, a broken archdetect, an unusable `LMOD_CMD`, an unsafe name, or a module that fails to load. `EESSI_ARCH_GUARD=0` is the opt-out (silent). `EESSI_ARCH_GUARD_MISSING=ignore` is the narrower opt-out for a node that has no EESSI software directory. Exit 0 is required: on current Slurm master, a non-zero TaskProlog status is `_exit(status)` and the task never runs. Loud failure notifies the user and environment while letting the task run. `--strict` is for a user's job wrapper that wants a status: a failed decision or an unexpected exception exits 78 instead. Slurm starts a TaskProlog with no arguments, so a site prolog keeps exit 0.
6. `--shell` prints `export`/`unset` with `shlex.quote` on stdout, for `eval "$(eessi-arch-guard --shell)"`. The human message goes to stderr, keeping it out of command substitution and avoiding an `echo` inside the eval. Prolog mode uses Slurm's `print` line, which master writes to the task's stdout, and only local task 0 (`SLURM_LOCALID` unset or `0`) writes it, so a step with many tasks on a node shows it once. Those channels differ because Slurm has no stderr form of `print`.
7. One deadline covers the chained prolog, the lock wait, both archdetect runs, and the restore helper. It counts from the start of the program. The default is 60 seconds (`DEFAULT_TIMEOUT`), Slurm's `DEFAULT_UNKILLABLE_TIMEOUT`. `--timeout SEC` overrides a `timeout = SEC` line in the root-owned config. `SEC` is a positive number of seconds at most `TIMEOUT_MAX`, 2147483.647, the longest wait for a command that Python's `subprocess` can make (`poll()` takes a C `int` of milliseconds); anything else keeps the default and warns. The children run in their own sessions. `SIGTERM` is held until the child process group is known, then released. At the deadline or on `SIGTERM` the guard SIGKILLs that group, sets `EESSI_ARCH_GUARD_FAILED` to `->timeout` or `->terminated`, exits 0 (78 with `--strict`), and leaves that failure uncached. After the kill the guard still waits up to `POST_KILL_WAIT_SECONDS` for the pipe to close. A result already in the cache is returned unchanged. A decision that has finished is still the result if the signal arrives while it is published.

The helper is the binary with `--restore`. Each name and value crosses as one Latin-1 character per environment byte, and the helper turns that text back into those bytes for Lmod.

One decision is cached per uid, node, job, step, and output mode (prolog or `--shell`), under the first of: `TMPDIR` if it is private (owned by the caller, no group or other bits), `XDG_RUNTIME_DIR` if it is private, `TMPDIR` if it is a safe absolute directory, `/tmp`. Cache files stay in place because any task in the step may still need to read the decision, so a directory that ends with the job or the session comes first, and a site epilog clears `/tmp`. Under `--strict`, the cache sits in the private restore workspace instead (`EESSI_ARCH_GUARD_WORKDIR`, a private `TMPDIR`, or `eessi-arch-guard` under `XDG_STATE_HOME` or `~/.local/state`), and without one caching stays disabled. Cache keys combine `EESSI_SOFTWARE_SUBDIR`, `EESSI_ACCEL_SUBDIR`, `LOADEDMODULES`, `MODULEPATH`, `EESSI_INIT_PREFIX`, `EESSI_PROC_CPUINFO`, `PATH`, the processors the task may run on, and the GPU variables `CUDA_VISIBLE_DEVICES`, `ROCR_VISIBLE_DEVICES`, `GPU_DEVICE_ORDINAL`, `SLURM_STEP_GPUS`, and `SLURM_GPUS_ON_NODE`, so two tasks of one step on different processors or GPUs keep separate results. Omitting `EESSI_ARCH_GUARD` from the key preserves the contract that two tasks in one step differing only by that variable share a result. Each cache file uses mode `0600`, is created with `O_NOFOLLOW` and `O_EXCL`, and is published with `rename`. Lock files open the same way, rejecting symlinks. A cache or lock file is trusted only when the open file is a regular file owned by the caller, with one link and no group or other permission bits. When the cache fails those safety checks, the task computes its own result directly and skips writing through the link.

Chaining ignores the job environment. Slurm execs a TaskProlog with no arguments, preventing any user-supplied `--chain` flag. A site either wraps the existing prolog, or writes `chain = /absolute/path` in `/etc/eessi-arch-guard.conf` (or a file of that name beside the program). The file is used only when it is a regular file, owned by root, and not writable by group or others. Symlinks are ignored. Each key is decoded on its own. A value that is not UTF-8 is kept with surrogateescape, and the other keys still apply. `--chain PATH` exists for a root-owned wrapper and for tests.

## Why a TaskProlog at all

The bug appears when the process image is already chosen. A batch script can purge and reload. `srun ./a.out` never runs a shell. The prolog runs on the compute node, as the user, with the task environment, before `execve`, including the batch step. Nothing earlier in the job has both the executing node's CPU and the task's cgroup view of the GPU.

Checked on Slurm `master` `src/slurmd/slurmstepd/task.c` (public upstream source):

- `exec_task` calls the configured TaskProlog with no `!step->batch` guard. The batch step is included. The `!step->batch` checks in that function are for the switch plugin and Message Passing Interface (MPI) setup, separate from the prolog.
- `_run_script_and_set_env` sets `SLURM_SCRIPT_CONTEXT=prolog_task`.
- `_proc_stdout` splits on `\n` and handles `export`, `unset`, and `print`. The value after `=` is passed to `setenv` as literal text. `$` and backticks are not shell syntax there. A newline is a new command, which is the injection.
- A non-zero wait status is returned after that parse, and `exec_task` then `_exit`s. Exports from a failing prolog are applied, and the task still dies.
- `_make_tmpdir` runs after the prologs, and only for local task 0. A per-job `TMPDIR` may not exist yet. Falling back to `/tmp` is the right cache location. The prolog must not itself export `TMPDIR`: that would change the directory Slurm creates.

`srun --export=ALL,X=y` leaves an existing `X` untouched: on Slurm 23.11.4, with `EESSI_ARCH_GUARD=1` set, `--export=ALL,EESSI_ARCH_GUARD=0` gave the task `1`. Opt-out must come from the submitting environment; `--export=ALL,EESSI_ARCH_GUARD=0` leaves an already-set variable untouched.

The deployed site Slurm version stays out of scope; see the final section. Upstream master behaviour gives no guarantee about the installed daemon.

## What was rejected

### Re-emitting the child shell's environment (the prototype)

Rejected as the mechanism, while keeping the prolog model. The reviewed bugs stemmed from that prototype:

- `bash --noprofile --norc` still sources `BASH_ENV`. Bash 5.2.21 confirms that a `BASH_ENV` file runs before `-c` and before any script file, prefixing its stdout to the script. Stripping the variable stays necessary, yet insufficient while the next step trusts a `NUL`-delimited dump as prolog text.
- `module load $loaded` without quotes, and `export NAME=value` with an unchecked name, turn a newline in a module name into another directive. Slurm will apply that directive.
- A node with no software directory returned an empty result and printed nothing. The job kept the foreign binaries.
- Values that contain a newline were omitted while other keys were still exported, so `MODULEPATH` could move and `_ModuleTable*` or `PS1` could stay behind.
- The `try` covered the decision and not the printer, so a write error could exit non-zero and kill the task.
- The cache was created with the process umask, and `open(path + ".lock")` follows a symlink.

A helper plus a whitelist removes those classes. Patching each one inside the dump-and-print loop would leave the next parser bug somewhere in the same path.

### "Emit a flag and let the job reload"

Rejected as the sole mechanism because a bare `srun` bypasses shells. The helper runs inside the prolog so the corrected variables are in the task before `execve`. `--shell` is the fallback for a user whose site has not installed the prolog, and it has the same hole as any shell wrapper. The README says so.

### Minimal set meaning "only PATH and MODULEPATH"

Rejected. Modules publish `EBROOT*`, `EBVERSION*`, and names they invent. Rewriting known paths while leaving remaining variables pinned to the submitting node yields a partial environment, reproducing the newline-filter failure mode. The emitted set is the restore delta, after the denylist above, rather than a hand-picked subset. "Minimal" means omitting the helper's process environment, shell noise, and values outside the prolog protocol.

### Alternatives already rejected, with what is new

These were rejected before this repo existed. The new findings leave those rejections standing.

| Alternative | Still rejected? | What changed |
|---|---|---|
| CernVM-FS (`CVMFS`) variant symlink per node | Yes | EESSI module roots and `DT_RPATH` are absolute per target. Confirmed by reading `init/modules/EESSI/2023.06.lua` at software-layer-scripts `26441ca` (later versions are pointers at that file). |
| Re-check inside the EESSI module file | Yes | The lua file selects the target when a `module` command loads it, and nothing loads it in a task before `execve`. Loading it again does re-run it, but the other loaded modules go inactive. |
| Lmod hook on every `module` command | Yes | A hook misses bare execs. It would also run on every load for a case that happens once per task. |
| `BASH_ENV` as the fix | Yes, more strongly | It misses `srun` of a binary, it runs for every bash, and Lmod already uses `BASH_ENV`. New: the prototype's own reload shell sources it. The guard strips it and avoids using it as a carrier. |
| `--export=NONE` as a site default | Yes | It drops the inherited environment scripts depend on. It remains user advice. New, taken from the existing Slurm note and unverified here: `--export=ALL,X=y` preserves an already-set `X`, ruling out a one-variable override. |
| Job prolog (the root, once-per-job script) | Yes | A job prolog runs outside the task environment and misses the task cgroup. A GPU hidden by the cgroup is "no accelerator" only from the task's point of view. |
| Slurm Plug-in Architecture for Node and job Kontrol (SPANK) or a site C plugin | Yes | Requires compiling and deploying a shared plugin rather than chaining one file from an existing prolog. |
| Rewriting `LOADEDMODULES` / `MODULEPATH` in place without `module load` | Yes | The inactive-module behavior is why the purge-and-load sequence exists. A path edit does not re-run modulefiles. |

## Failure policy

Each error condition below records its diagnostic output and keeps the task running unless `--strict` is active.

| Situation | Outcome |
|---|---|
| `EESSI_SOFTWARE_SUBDIR` unset | Silent. EESSI is not loaded. |
| `EESSI_ARCH_GUARD=0` | Silent opt-out. |
| `EESSI_SOFTWARE_SUBDIR_OVERRIDE` or `EESSI_ARCHDETECT_OPTIONS_OVERRIDE` set | Silent. The user pinned detection. |
| `EESSI_ACCELERATOR_TARGET_OVERRIDE` set | Accelerator is not compared. CPU still is. |
| Same CPU and accelerator | Silent success. No exports. |
| No software directory for any candidate | `EESSI_ARCH_GUARD_FAILED`, one `print` line, environment otherwise unchanged. `EESSI_ARCH_GUARD_MISSING=ignore` restores the old silence. |
| archdetect missing, non-zero, empty, or unsafe output | Same loud failure. Empty or non-zero **accelpath** is "no accelerator" (the EESSI wrapper exports that as an empty `EESSI_ACCEL_SUBDIR`; exit 2 and 3 are the script's no-GPU paths). Unsafe accel stdout is a failure, not "no GPU". |
| `waitpkg` missing on a march that includes it | That candidate is skipped. The next installed candidate is loaded. `EESSI_SOFTWARE_SUBDIR_OVERRIDE` is set to it. |
| Module name fails the grammar | Loud failure. Restore is not started. |
| A module has no build for this target | Loud failure. Nothing from the restore is applied. When one load of all the modules fails, they are loaded again one call each, in order, so a module from a tree an earlier module adds (EESSI-extend and the user's installations) still loads, and the message names every module that fails rather than the first Lmod error. The list stops after 32. |
| A changed variable violates prolog line grammar | Loud failure. No partial delta. |
| Any unexpected exception | One skip line, exit 0 (78 with `--strict`). |
| A system call of the program's own, such as a stat on a stalled mount, has not returned 5 seconds after the deadline | A watchdog thread SIGKILLs the waited-on process group, writes one skip line with `write`, and ends the process with `exit_group`: exit 0 (78 with `--strict`), nothing cached, no syslog event. |
| The decision is still running at the deadline | `->timeout`, the waited-on process group is SIGKILLed, exit 0 (78 with `--strict`), nothing cached. |
| `SIGTERM` during the decision | `->terminated`, the same kill, exit 0 (78 with `--strict`), nothing cached. |
| Chained prolog is still running at the deadline | It gets SIGTERM, a second later SIGKILL, and its output is dropped. One skip line, exit 0 (78 with `--strict`): the task starts without the site prolog's lines. |
| Chained prolog exits non-zero | The guard returns that status directly without restoring, letting Slurm kill the task as that prolog requested. |

`EESSI_ARCH_GUARD_RELOADED` is `was->now`. When the accelerator differs, each side is `<cpu> <accel>` or `<cpu> no accel`. `EESSI_ARCH_GUARD_FAILED` uses the same shape, with a fixed token (`no-software-dir`, `archdetect-failed`, `unsafe-module-name`, `unsafe-environment`, `lmod-unavailable`, `restore-failed`, `timeout`, `terminated`) when there is no selected target.

## Install shape

The TaskProlog target is the static binary: no interpreter and no library on the node. The Python package under `src/eessi_arch_guard` is a thin launcher: `main` finds the bundled binary (`eessi_arch_guard/bin/eessi-arch-guard` in a platform wheel), else an Executable and Linkable Format (ELF) file of that name on `PATH` (an empty `PATH` entry is skipped, and a script of that name is ignored so the generated console script never invokes itself), and replaces the Python process with it by `execv(2)`, with the same arguments, through the `eessi_arch_guard._launch` C extension (`src/eessi_arch_guard/_launch.c`). The extension stores no state and declares `Py_mod_gil` as unused, so importing it keeps the GIL off on a free-threaded CPython. A GIL CPython gets it built against the limited API (`Py_LIMITED_API` 3.9), one wheel tagged `cp39-abi3` for CPython 3.9 and later. A free-threaded CPython installs no abi3 wheel and has no limited API before 3.15, so cp314t gets a plain build tagged `cp314-cp314t`. `python3 -m eessi_arch_guard` does the same. `share/sitepath.py` and `share/cvmfsrev.py` are launchers for `--check-mount` and `--check-revision`. The extension links libc, so cibuildwheel builds the wheels in the manylinux2014 images (x86_64 and aarch64) and `auditwheel repair` writes the manylinux tag; the static binary rides along as package data. A wheel built without the binary carries the extension only and relies on `PATH`. `tools/check_wheel.py` checks each wheel's tag, its single `_launch` extension, the bundled binary and the Free Threading classifier. COMPAT.md records where the binary differs from the Python guard of releases before 0.4.

## CPU subdirectory for `Intel A100` nodes

Resolved without hardcoding any directory in the program. The question was which CPU subdirectory an Intel node with A100 GPUs gets. Two names were in play, `x86_64/intel/icelake` and `x86_64/intel/skylake_avx512`, and either one baked into the guard would be wrong on the other node and on every Advanced Micro Devices (AMD) node. The guard omits both names. CPU selection stays the first `eessi_archdetect.sh -a cpupath` candidate for which `<EESSI_PREFIX>/software/<EESSI_OS_TYPE>/<candidate>/software` is a directory. The accelerator subdirectory stays the string `eessi_archdetect.sh accelpath` prints. An A100 is compute capability 8.0 only when that script prints `accel/nvidia/cc80`. A site that has one of those CPU trees and not the other follows the tree it mounted.

## CPU flags

archdetect's x86 spec (`eessi_arch_x86.spec`) requires only the flags that separate one EESSI target from the previous one. GCC `-march` for that same target enables a larger set. A flag in the march set and absent from the spec is unchecked: a CPU can miss it and still be given that directory. The table lists `/proc/cpuinfo` flags. Where the spelling differs, `pni` is `SSE3`, `abm` is `LZCNT`, `bmi1` is `BMI`, `pclmulqdq` is `PCLMUL`, `rdrand` is `RDRND`, `3dnowprefetch` is `PREFETCHW`, and `sha_ni` is `SHA`. `avx512vbmi` and `avx512ifma` join their tokens without a separator. `PTA_64BIT`, `PTA_NO_SAHF`, and `PTA_EVEX512` are compiler-internal and have no cpuinfo flag, so they are omitted. The table comes from GCC 15.2.0 `gcc/config/i386/i386.h`. Trunk's `graniterapids` also adds `PTA_AVX10_1` (`avx10_1`), omitted from both this table and archdetect.

The guard now requires `waitpkg` for every march whose mask includes `PTA_WAITPKG`: `alderlake`, `arrowlake`, `arrowlake-s`, `clearwaterforest`, `diamondrapids`, `grandridge`, `graniterapids`, `graniterapids-d`, `pantherlake`, `sapphirerapids`, `sierraforest`, `tremont`, and trunk's `novalake`. The other flags in this list stay unchecked.

`icelake` is compared with `-march=icelake-server`. `graniterapids` shares the Sapphire Rapids spec line: archdetect upgrades a Sapphire Rapids flag match when the CPU is family 6 model 173 or 174, keeping the Sapphire Rapids spec flags. `graniterapids-d` lacks an archdetect target; its extra flag over `graniterapids` is `amx_complex`. `alderlake`, `tremont`, `sierraforest`, `grandridge`, `arrowlake`, `arrowlake-s`, `clearwaterforest`, `pantherlake`, `diamondrapids`, and `novalake` have no spec line, so archdetect never selects them from flags; when one of those leaves appears as a candidate, the guard requires `waitpkg` alone.

| Target | GCC `-march` and spec | Unchecked `/proc/cpuinfo` flags |
|---|---|---|
| `haswell` | `-march=haswell`; spec `avx2 fma` | `abm`, `avx`, `bmi1`, `bmi2`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `hle`, `mmx`, `movbe`, `pclmulqdq`, `pni`, `popcnt`, `rdrand`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `ssse3`, `xsave`, `xsaveopt` |
| `skylake_avx512` | `-march=skylake-avx512`; spec `avx2 fma avx512f avx512bw avx512cd avx512dq avx512vl` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `hle`, `mmx`, `movbe`, `pclmulqdq`, `pku`, `pni`, `popcnt`, `rdrand`, `rdseed`, `sgx`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `ssse3`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `cascadelake` | `-march=cascadelake`; spec adds `avx512_vnni` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `hle`, `mmx`, `movbe`, `pclmulqdq`, `pku`, `pni`, `popcnt`, `rdrand`, `rdseed`, `sgx`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `ssse3`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `icelake` | `-march=icelake-server`; spec adds `avx512_vbmi2` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `avx512_bitalg`, `avx512_vpopcntdq`, `avx512ifma`, `avx512vbmi`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `gfni`, `hle`, `mmx`, `movbe`, `pclmulqdq`, `pconfig`, `pku`, `pni`, `popcnt`, `rdpid`, `rdrand`, `rdseed`, `sgx`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `ssse3`, `vaes`, `vpclmulqdq`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `sapphirerapids` | `-march=sapphirerapids`; spec `avx2 fma avx512f avx512bw avx512cd avx512dq avx512vl avx512_bf16 amx_tile` | `3dnowprefetch`, `abm`, `adx`, `aes`, `amx_bf16`, `amx_int8`, `avx`, `avx512_bitalg`, `avx512_fp16`, `avx512_vbmi2`, `avx512_vnni`, `avx512_vpopcntdq`, `avx512ifma`, `avx512vbmi`, `avx_vnni`, `bmi1`, `bmi2`, `cldemote`, `clflushopt`, `clwb`, `cx16`, `enqcmd`, `f16c`, `fsgsbase`, `fxsr`, `gfni`, `hle`, `mmx`, `movbe`, `movdir64b`, `movdiri`, `pclmulqdq`, `pconfig`, `pku`, `pni`, `popcnt`, `ptwrite`, `rdpid`, `rdrand`, `rdseed`, `serialize`, `sgx`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `ssse3`, `tsxldtrk`, `uintr`, `vaes`, `vpclmulqdq`, `waitpkg`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `graniterapids` | `-march=graniterapids`; same spec flags as `sapphirerapids` | `3dnowprefetch`, `abm`, `adx`, `aes`, `amx_bf16`, `amx_fp16`, `amx_int8`, `avx`, `avx512_bitalg`, `avx512_fp16`, `avx512_vbmi2`, `avx512_vnni`, `avx512_vpopcntdq`, `avx512ifma`, `avx512vbmi`, `avx_vnni`, `bmi1`, `bmi2`, `cldemote`, `clflushopt`, `clwb`, `cx16`, `enqcmd`, `f16c`, `fsgsbase`, `fxsr`, `gfni`, `hle`, `mmx`, `movbe`, `movdir64b`, `movdiri`, `pclmulqdq`, `pconfig`, `pku`, `pni`, `popcnt`, `prefetchi`, `ptwrite`, `rdpid`, `rdrand`, `rdseed`, `serialize`, `sgx`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `ssse3`, `tsxldtrk`, `uintr`, `vaes`, `vpclmulqdq`, `waitpkg`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `graniterapids-d` | `-march=graniterapids-d`; no spec line | the `graniterapids` list, plus `amx_complex` |
| `zen2` | `-march=znver2`; spec `avx2 fma` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `clzero`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `mmx`, `movbe`, `mwaitx`, `pclmulqdq`, `pni`, `popcnt`, `rdpid`, `rdrand`, `rdseed`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `sse4a`, `ssse3`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `zen3` | `-march=znver3`; spec adds `vaes` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `clzero`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `mmx`, `movbe`, `mwaitx`, `pclmulqdq`, `pku`, `pni`, `popcnt`, `rdpid`, `rdrand`, `rdseed`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `sse4a`, `ssse3`, `vpclmulqdq`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `zen4` | `-march=znver4`; spec adds `avx512f avx512ifma` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `avx512_bf16`, `avx512_bitalg`, `avx512_vbmi2`, `avx512_vnni`, `avx512_vpopcntdq`, `avx512bw`, `avx512cd`, `avx512dq`, `avx512vbmi`, `avx512vl`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `clzero`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `gfni`, `mmx`, `movbe`, `mwaitx`, `pclmulqdq`, `pku`, `pni`, `popcnt`, `rdpid`, `rdrand`, `rdseed`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `sse4a`, `ssse3`, `vpclmulqdq`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |
| `zen5` | `-march=znver5`; spec adds `avx512_vp2intersect avx_vnni movdiri` | `3dnowprefetch`, `abm`, `adx`, `aes`, `avx`, `avx512_bf16`, `avx512_bitalg`, `avx512_vbmi2`, `avx512_vnni`, `avx512_vpopcntdq`, `avx512bw`, `avx512cd`, `avx512dq`, `avx512vbmi`, `avx512vl`, `bmi1`, `bmi2`, `clflushopt`, `clwb`, `clzero`, `cx16`, `f16c`, `fsgsbase`, `fxsr`, `gfni`, `mmx`, `movbe`, `movdir64b`, `mwaitx`, `pclmulqdq`, `pku`, `pni`, `popcnt`, `prefetchi`, `rdpid`, `rdrand`, `rdseed`, `sha_ni`, `sse`, `sse2`, `sse4_1`, `sse4_2`, `sse4a`, `ssse3`, `vpclmulqdq`, `wbnoinvd`, `xsave`, `xsavec`, `xsaveopt`, `xsaves` |

## Out of scope

Unanswered here: whether a site already has a TaskProlog, which Slurm version it runs, the cost on a node that runs a task on every core with node-local `TMPDIR`, and a real cross-target job on production nodes. This repository omits unmeasured site numbers. Binaries built with `-march=native` on a login node, virtualenvs with compiled wheels, and modules absent for the target stay untouched: the guard refuses rather than loading half of a stack.
