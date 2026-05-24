"""
AegisLock — platform/windows/
Package d'implementation Windows des operations systeme.

Structure prevue (modules independants pour eviter un fichier mammouth) :
- lock.py     : lock_computer() via Win32 LockWorkStation (trivial).
- unlock.py   : unlock_computer() — interface vers Credential Provider /
                service Windows. STUB pour l'instant, voir le module.
- session.py  : current_session_id() via WTSGetActiveConsoleSessionId.

Modules a venir (probables, selon spec crypto Windows) :
- credential_provider/  : DLL C++/COM enregistree dans le registre, tourne
                          dans la session Winlogon securisee.
- service/              : service Windows qui ecoute le BLE et discute avec
                          le Credential Provider via named pipe / RPC.
- ipc.py                : protocole IPC entre le service et le CP.

Voir CLAUDE.md section "Portage Windows" pour le contexte et les
contraintes.
"""
from __future__ import annotations

from .lock import lock_computer
from .session import current_session_id
from .unlock import unlock_computer

__all__ = ["lock_computer", "unlock_computer", "current_session_id"]
