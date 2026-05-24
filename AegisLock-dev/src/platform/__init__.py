"""
AegisLock — platform/
Couche d'abstraction OS pour les operations systeme (lock/unlock/session).

Le reste du code (src/ble, src/gatt, src/ui) appelle uniquement les fonctions
exposees ici. La selection de l'implementation se fait au runtime via
sys.platform :
- Linux  -> .linux
- Windows -> .windows

API commune :
- lock_computer()      -> bool
- unlock_computer()    -> bool
- current_session_id() -> str | None
"""
from __future__ import annotations

import sys

if sys.platform.startswith("linux"):
    from .linux import lock_computer, unlock_computer, current_session_id
elif sys.platform == "win32":
    from .windows import lock_computer, unlock_computer, current_session_id
else:
    raise RuntimeError(f"Plateforme non supportee : {sys.platform}")

__all__ = ["lock_computer", "unlock_computer", "current_session_id"]
