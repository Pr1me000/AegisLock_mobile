"""
AegisLock — platform/windows/session.py
Identifiant de la session active Windows.

Wrap autour de WTSGetActiveConsoleSessionId (kernel32). Renvoie l'ID
numerique de la session console active, utile pour identifier dans quelle
session pousser une commande (utile au futur service Windows).

Equivalent fonctionnel de XDG_SESSION_ID cote Linux.
"""
from __future__ import annotations

import ctypes


def _log(msg: str) -> None:
    print(f"[PLATFORM-WIN32-SESSION] {msg}")


def current_session_id() -> str | None:
    try:
        sid = ctypes.windll.kernel32.WTSGetActiveConsoleSessionId()  # type: ignore[attr-defined]
        if sid == 0xFFFFFFFF:
            _log("Aucune session console active (WTSGetActiveConsoleSessionId = 0xFFFFFFFF)")
            return None
        return str(sid)
    except Exception as exc:
        _log(f"Echec WTSGetActiveConsoleSessionId : {exc}")
        return None
