# Releasing

The [release guide](https://github.com/stackhands/.github/blob/main/RELEASING.md) has the steps.
`main` takes changes from pull requests only, so a release gets a branch `chore/release-X.Y.Z`.
The release stays a draft until a person publishes it.

## Before the version moves

These lines name the release:

- `docs/orgmode/reference/cli.org`: the example of `--version`.
- The tutorial: the line "Checked with".

The tests on `main` have passed on both architectures.
Both runners install Lmod and Lua. Set `EESSI_GUARD_REQUIRE_NATIVE=1` to make
a missing native check fail the run. This includes a real module reload and
a root-owned configuration. Run the checks as an ordinary user on a clean
runner that can set ownership on its temporary configuration files.

```sh
EESSI_GUARD_REQUIRE_NATIVE=1 zig build native-cases -Drelease=true
```

## What the release has

- A static binary for each architecture, built with `-Dcommit` of the tagged commit and tested there with the Zig tests and the Python suite.
- Two wheels for each architecture, `cp39-abi3` and `cp314t`, built in the manylinux2014 image with the binary inside.
- An archive of the completions and the man page.

## Before the draft is published

A local build of the tag with Zig 0.17.1 has the same SHA-256 as the binary:

```sh
zig build -Drelease=true -Dtarget=ARCH-linux-musl -Dcommit=COMMIT
```

`COMMIT` is the first 7 characters of the tagged commit.

## After the release

The EasyBuild recipe gets the version and the checksums, and is installed once as a test.
