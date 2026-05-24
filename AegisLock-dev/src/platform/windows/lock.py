"""
AegisLock — platform/windows/lock.py
Verrouillage de session sous Windows : Win32 LockWorkStation.

Trivial cote API : un appel ctypes vers user32.dll. Pas de privilege
particulier requis, le process user courant peut verrouiller sa propre
session.
"""
from __future__ import annotations

import ctypes


def _log(msg: str) -> None:
    print(f"[PLATFORM-WIN32-LOCK] {msg}")


def lock_computer() -> bool:
    try:
        ok = ctypes.windll.user32.LockWorkStation()  # type: ignore[attr-defined]
        _log(f"LockWorkStation() retour={ok}")
        return bool(ok)
    except Exception as exc:
        _log(f"Echec LockWorkStation : {exc}")
        return False
