"""
AegisLock — platform/windows/service/__main__.py
Point d'entree CLI du service. Windows-only.

Usage :
    python -m src.platform.windows.service install
    python -m src.platform.windows.service update
    python -m src.platform.windows.service start
    python -m src.platform.windows.service stop
    python -m src.platform.windows.service remove
    python -m src.platform.windows.service debug   # console, hors SCM
"""
from __future__ import annotations

import sys

import win32serviceutil  # type: ignore[import-not-found]

from .winservice import AegisLockService


def main() -> None:
    if sys.platform != "win32":
        print("[WIN32-SVC] Ce module ne peut tourner que sous Windows.")
        sys.exit(1)
    win32serviceutil.HandleCommandLine(AegisLockService)


if __name__ == "__main__":
    main()
