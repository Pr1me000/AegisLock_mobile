r"""
AegisLock — platform/windows/unlock.py
Client du service AegisLockSvc cote app user (pont Python).

Architecture
------------
Le deverrouillage reel se fait via un Credential Provider (DLL C++/COM)
charge par LogonUI dans la session Winlogon — voir
docs/crypto/communication-windows-unlock.md. Le CP discute directement
avec le service AegisLockSvc via le named pipe \\.\pipe\AegisLockUnlock.

Ce module Python n'intervient que dans le cas marginal ou l'app desktop
AegisLock (session deja ouverte) declenche un unlock. Il agit alors comme
client TLV du pipe : envoie HELLO, attend HELLO_ACK(READY), envoie
NONCE_REQUEST, attend AUTH_OK/AUTH_FAIL.

En P1, le service repond seulement HELLO_ACK + ERROR sur tout autre type.
NONCE_REQUEST recevra donc un ERROR (le pipeline crypto/BLE arrive en P3+).
La fonction renvoie quand meme True si HELLO_ACK(READY) est recu — ca
permet de valider le bout-a-bout pipe sans dependance crypto.

Sur Linux, la fonction logue « non implementee » et retourne False.
"""
from __future__ import annotations

import sys


def _log(msg: str) -> None:
    print(f"[PLATFORM-WIN32-UNLOCK] {msg}")


def _unlock_via_pipe() -> bool:
    """Client TLV du pipe AegisLockUnlock. Windows-only.

    Imports pywin32 paresseux : ce module reste importable sur Linux pour
    compileall / inspection statique. Les imports n'ont lieu que si la
    fonction est *appelee* sous Windows.
    """
    import pywintypes  # type: ignore[import-not-found]
    import win32file  # type: ignore[import-not-found]
    import winerror  # type: ignore[import-not-found]

    from .service import protocol, tlv

    try:
        handle = win32file.CreateFile(
            protocol.PIPE_NAME,
            win32file.GENERIC_READ | win32file.GENERIC_WRITE,
            0,
            None,
            win32file.OPEN_EXISTING,
            0,
            None,
        )
    except pywintypes.error as exc:
        if exc.winerror == winerror.ERROR_FILE_NOT_FOUND:
            _log("Pipe absent — le service AegisLockSvc tourne-t-il ?")
        else:
            _log(f"CreateFile : {exc}")
        return False

    try:
        # Passe le pipe en mode message cote client (par defaut byte).
        try:
            import win32pipe  # type: ignore[import-not-found]
            win32pipe.SetNamedPipeHandleState(
                handle, win32pipe.PIPE_READMODE_MESSAGE, None, None
            )
        except pywintypes.error as exc:
            _log(f"SetNamedPipeHandleState (non bloquant) : {exc}")

        win32file.WriteFile(handle, tlv.build_hello())
        hr, header = win32file.ReadFile(handle, protocol.HEADER_SIZE)
        if hr != 0 or len(header) != protocol.HEADER_SIZE:
            _log(f"Lecture header echouee (hr={hr}, len={len(header)})")
            return False
        msg_type, length = tlv.parse_header(bytes(header))
        payload = b""
        if length > 0:
            pr, payload = win32file.ReadFile(handle, length)
            payload = bytes(payload) if pr == 0 else b""
        frame = tlv.decode_frame(bytes(header) + payload)
        if frame.msg_type != protocol.MSG_HELLO_ACK:
            _log(f"Reponse inattendue type=0x{frame.msg_type:02X}")
            return False
        if len(frame.payload) < 2:
            _log("HELLO_ACK tronque")
            return False
        status = frame.payload[1]
        if status != protocol.HELLO_STATUS_READY:
            _log(f"HELLO_ACK status=0x{status:02X} != READY")
            return False
        _log("HELLO_ACK(READY) recu — pipe operationnel")
        # En P1 on s'arrete ici (NONCE_REQUEST repondrait ERROR).
        # P3+ : envoyer NONCE_REQUEST puis attendre AUTH_OK/AUTH_FAIL.
        return True
    finally:
        try:
            win32file.CloseHandle(handle)
        except pywintypes.error:
            pass


def unlock_computer() -> bool:
    if sys.platform != "win32":
        _log(
            "unlock_computer non implemente hors Windows : "
            "ce stub ne fait quelque chose que sous Windows (cf. docstring)"
        )
        return False
    try:
        return _unlock_via_pipe()
    except Exception as exc:
        _log(f"Echec unlock via pipe : {exc}")
        return False
