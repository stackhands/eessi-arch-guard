"""Thin Python launcher for the ``eessi-arch-guard`` static Zig binary.

The platform wheel bundles the static binary under ``eessi_arch_guard/bin``.
:func:`main` replaces the Python process via ``_launch.execv`` so Slurm
executes the static binary directly with no Python runtime overhead.
"""

from __future__ import annotations

import sys
from typing import Optional, Sequence

from . import _launch
from ._locate import NAME, bundled, locate, on_path

__version__ = "0.4.1"
__all__ = ["NAME", "__version__", "bundled", "locate", "main", "on_path"]


def main(argv: Optional[Sequence[str]] = None) -> int:
    """Replace the current process with ``eessi-arch-guard`` via ``execv(2)``.

    Parameters
    ----------
    argv : sequence of str, optional
        Command-line arguments excluding ``argv[0]``. Defaults to
        ``sys.argv[1:]``.

    Returns
    -------
    int
        Never returns on success. Returns 127 if no binary is located or 126
        if ``execv`` fails with an :exc:`OSError`.
    """
    args = list(sys.argv[1:] if argv is None else argv)
    binary = locate()
    if binary is None:
        sys.stderr.write(
            "eessi-arch-guard: no binary found. The wheel for this platform bundles one; "
            "otherwise put a release binary named eessi-arch-guard on PATH.\n"
        )
        return 127
    try:
        _launch.execv(binary, [binary, *args])
    except OSError as exc:
        sys.stderr.write("eessi-arch-guard: cannot run %s: %s\n" % (binary, exc.strerror))
        return 126
    return 0
