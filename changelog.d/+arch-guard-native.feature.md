The restore helper runs Lmod through `zig_common.lmod` with `python` output and applies the environment changes in Zig.
The helper no longer writes an apply script.
The helper's SHLVL and PWD match the values Bash leaves after startup, the fragment, and the exec adjustment.
An untouched absolute `PWD` of the current directory stays.
Bash 5.2.21 with `POSIXLY_CORRECT` or `POSIX_PEDANTIC` set at startup binds the canonical `PWD`, and the helper keeps a trailing slash and `/./`.
A fragment `SHLVL` is read as the low 32 bits, and a sum of 1000 or more ends at 1.
A load of `EESSI-extend` publishes `EBROOTEESSIEXTEND`.
A close of `fragment.sh` or `apply.sh` does not fail restore, because the helper writes neither file.
An executable `eessi_archdetect.sh` is executed as itself.
A file this user may not execute is still handed to `bash --noprofile --norc --`.
The test stubs have Zig doubles in `tests/stubs/archdetect.zig` and `tests/stubs/nvidia_smi.zig`.
`tests/stubs/lmod.zig` is the Zig double of the Lmod stub.
`tests/build_version.zig` checks `--version`.
`tests/suite_launch.zig` starts the Python test suite.
`tests/native_cases.zig` covers the guard's archdetect and Lmod launches.
`tests/pwd_named.zig` checks a set `PWD` and a cleared `PWD` when the old `PWD` names the working directory.
`tests/claim_check.zig` checks that `LMOD_CMD` is asked for `python` output after `BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `BASH_XTRACEFD`, and `PS4` are removed, that Zig applies the environment changes, and that the helper writes neither `fragment.sh` nor `apply.sh`.
