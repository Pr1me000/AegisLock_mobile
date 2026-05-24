r"""
AegisLock — platform/windows/service/
Package du service Windows AegisLockSvc (jalon P1).

Modules :
- protocol.py     : constantes TLV (types, codes status, codes erreur).
- tlv.py          : encodage/decodage des trames TLV. Code pur, testable
                    sur Linux.
- pipe_server.py  : serveur named pipe \\.\pipe\AegisLockUnlock (Windows-only).
- winservice.py   : enveloppe win32serviceutil.ServiceFramework (Windows-only).
- __main__.py     : `python -m src.platform.windows.service install|start|stop|remove`.

Voir docs/crypto/communication-windows-unlock.md pour la spec complete du
protocole, et le plan d'implementation P1+P2 du jalon en cours.
"""
from __future__ import annotations

from . import protocol, tlv

__all__ = ["protocol", "tlv"]
