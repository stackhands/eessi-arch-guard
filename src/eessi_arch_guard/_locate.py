"""Find the eessi-arch-guard binary. An empty PATH entry (the current directory) is skipped."""

from __future__ import annotations

import os
import stat
from pathlib import Path
from typing import Optional

NAME = "eessi-arch-guard"
_ELF = b"\x7fELF"


def _is_binary(path: Optional[str]) -> bool:
    """True for an executable file that starts with the ELF magic.

    A script of the same name, such as the console script pip generates, is
    not the binary, and running it from here would start this module again.
    """
    if not path:
        return False
    flags = os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError:
        return False
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or (info.st_mode & 0o111) == 0:
            return False
        return os.read(fd, len(_ELF)) == _ELF
    except OSError:
        return False
    finally:
        os.close(fd)


def bundled() -> Optional[str]:
    """The binary inside the installed package, if the wheel carries one."""
    path = Path(__file__).resolve().parent / "bin" / NAME
    return str(path) if _is_binary(str(path)) else None


def on_path() -> Optional[str]:
    """The first binary named eessi-arch-guard on PATH."""
    for directory in os.environ.get("PATH", "").split(os.pathsep):
        if not directory:
            continue
        candidate = os.path.join(directory, NAME)
        if _is_binary(candidate):
            return candidate
    return None


def locate() -> Optional[str]:
    """The bundled binary, else one on PATH, else None."""
    return bundled() or on_path()


__all__ = ["NAME", "bundled", "locate", "on_path"]
