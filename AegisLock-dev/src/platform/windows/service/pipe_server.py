r"""
AegisLock — platform/windows/service/pipe_server.py
Serveur named pipe \\.\pipe\AegisLockUnlock.

Module **Windows-only** : importe pywin32. Sur Linux, l'import echouera —
c'est intentionnel, ce code ne tourne que dans le service Windows.

Jalon P1 :
- Cree le pipe avec la SDDL stricte (Allow SY, Deny WD, Deny AU).
- Boucle accept : pour chaque client, impersonate + verifie SID = S-1-5-18,
  refuse sinon (RevertToSelf + DisconnectNamedPipe + log).
- Lit la trame TLV (header 5 octets puis payload).
- Sur HELLO -> repond HELLO_ACK(status=READY).
- Sur tout autre type, repond ERROR puis ferme.

Les fonctions BLE / crypto sont *non* branchees en P1. Le service est juste
un echo TLV qui prouve que LogonUI peut se connecter.

Reference : docs/crypto/communication-windows-unlock.md §4-5-9.
"""
from __future__ import annotations

import threading
from typing import Callable

# Imports pywin32 — module Windows-only. ImportError sur Linux : voulu.
import pywintypes  # type: ignore[import-not-found]
import win32api  # type: ignore[import-not-found]
import win32event  # type: ignore[import-not-found]
import win32file  # type: ignore[import-not-found]
import win32pipe  # type: ignore[import-not-found]
import win32security  # type: ignore[import-not-found]
import winerror  # type: ignore[import-not-found]
import ntsecuritycon  # type: ignore[import-not-found]

from . import protocol, tlv


def _log(msg: str) -> None:
    print(f"[WIN32-PIPE] {msg}")


def _build_security_attributes() -> "win32security.SECURITY_ATTRIBUTES":
    """Construit SECURITY_ATTRIBUTES depuis la SDDL stricte du pipe."""
    sd = win32security.ConvertStringSecurityDescriptorToSecurityDescriptor(
        protocol.PIPE_SDDL, win32security.SDDL_REVISION_1
    )
    sa = win32security.SECURITY_ATTRIBUTES()
    sa.SECURITY_DESCRIPTOR = sd
    sa.bInheritHandle = False
    return sa


def _create_pipe_instance() -> int:
    """Cree une instance du pipe nomme. Retourne le handle Win32."""
    sa = _build_security_attributes()
    open_mode = (
        win32pipe.PIPE_ACCESS_DUPLEX
        # Pas de FILE_FLAG_OVERLAPPED en P1 : I/O bloquante suffit.
    )
    pipe_mode = (
        win32pipe.PIPE_TYPE_MESSAGE
        | win32pipe.PIPE_READMODE_MESSAGE
        | win32pipe.PIPE_WAIT
        | win32pipe.PIPE_REJECT_REMOTE_CLIENTS
    )
    handle = win32pipe.CreateNamedPipe(
        protocol.PIPE_NAME,
        open_mode,
        pipe_mode,
        1,  # max_instances (MVP : 1)
        protocol.MAX_FRAME,  # out buffer
        protocol.MAX_FRAME,  # in buffer
        0,  # default timeout
        sa,
    )
    if handle == win32file.INVALID_HANDLE_VALUE:
        raise OSError("CreateNamedPipe a echoue")
    _log(f"Pipe cree : {protocol.PIPE_NAME}")
    return handle


def _verify_client_is_system(pipe_handle: int) -> bool:
    """ImpersonateNamedPipeClient + verifie SID = S-1-5-18.

    Retourne True si le client est LocalSystem, False sinon. RevertToSelf
    appele systematiquement avant de revenir.
    """
    win32pipe.ImpersonateNamedPipeClient(pipe_handle)
    try:
        token = win32security.OpenThreadToken(
            win32api.GetCurrentThread(),
            ntsecuritycon.TOKEN_QUERY,
            True,
        )
        sid, _attribs = win32security.GetTokenInformation(
            token, win32security.TokenUser
        )
        sid_str = win32security.ConvertSidToStringSid(sid)
        is_system = sid_str == protocol.EXPECTED_CLIENT_SID
        if not is_system:
            _log(f"Refus client : SID {sid_str} != attendu {protocol.EXPECTED_CLIENT_SID}")
        return is_system
    finally:
        win32security.RevertToSelf()


def _read_frame(pipe_handle: int) -> tlv.Frame | None:
    """Lit une trame TLV complete : header puis payload.

    Retourne None si le client a deconnecte proprement (ERROR_BROKEN_PIPE).
    Leve tlv.TLVDecodeError si la trame est malformee.
    """
    try:
        hr, header = win32file.ReadFile(pipe_handle, protocol.HEADER_SIZE)
    except pywintypes.error as exc:
        if exc.winerror in (winerror.ERROR_BROKEN_PIPE, winerror.ERROR_PIPE_NOT_CONNECTED):
            return None
        raise
    if hr != 0 or len(header) != protocol.HEADER_SIZE:
        raise tlv.TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"header tronque (ReadFile hr={hr}, len={len(header)})",
        )
    msg_type, length = tlv.parse_header(bytes(header))
    if length == 0:
        return tlv.decode_frame(bytes(header))
    try:
        pr, payload = win32file.ReadFile(pipe_handle, length)
    except pywintypes.error as exc:
        if exc.winerror in (winerror.ERROR_BROKEN_PIPE, winerror.ERROR_PIPE_NOT_CONNECTED):
            return None
        raise
    if pr != 0 or len(payload) != length:
        raise tlv.TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"payload tronque (ReadFile pr={pr}, len={len(payload)}/{length})",
        )
    return tlv.decode_frame(bytes(header) + bytes(payload))


def _write_frame(pipe_handle: int, raw: bytes) -> None:
    win32file.WriteFile(pipe_handle, raw)


def _handle_frame(frame: tlv.Frame) -> bytes:
    """Dispatch P1 minimal. Retourne la trame de reponse a envoyer.

    En P1 on ne gere que HELLO -> HELLO_ACK(READY). Tout le reste retourne
    une trame ERROR(INVALID_STATE) : le pipeline crypto/BLE arrive en P3+.
    """
    if frame.msg_type == protocol.MSG_HELLO:
        if len(frame.payload) < 1 or frame.payload[0] != protocol.PROTOCOL_VERSION:
            return tlv.build_hello_ack(protocol.HELLO_STATUS_VERSION_MISMATCH)
        return tlv.build_hello_ack(protocol.HELLO_STATUS_READY)
    if frame.msg_type == protocol.MSG_HEARTBEAT:
        return tlv.build_heartbeat_ack()
    return tlv.build_error(
        protocol.ERR_INVALID_STATE,
        f"type 0x{frame.msg_type:02X} non gere en P1",
    )


def _serve_one_connection(pipe_handle: int) -> None:
    """Sequence accept -> impersonate -> dialogue -> deconnect pour un client."""
    _log("Attente d'un client...")
    try:
        win32pipe.ConnectNamedPipe(pipe_handle, None)
    except pywintypes.error as exc:
        if exc.winerror == winerror.ERROR_PIPE_CONNECTED:
            # Client deja connecte avant ConnectNamedPipe : OK.
            pass
        else:
            raise
    _log("Client connecte")

    try:
        if not _verify_client_is_system(pipe_handle):
            return
        _log("Client SID verifie (LocalSystem)")

        while True:
            try:
                frame = _read_frame(pipe_handle)
            except tlv.TLVDecodeError as exc:
                _log(f"Trame invalide : {exc} (code 0x{exc.code:04X})")
                try:
                    _write_frame(pipe_handle, tlv.build_error(exc.code, str(exc)))
                except pywintypes.error:
                    pass
                return
            if frame is None:
                _log("Client deconnecte")
                return
            _log(f"Recu type=0x{frame.msg_type:02X} len={len(frame.payload)}")
            response = _handle_frame(frame)
            _write_frame(pipe_handle, response)
            if frame.msg_type not in (protocol.MSG_HELLO, protocol.MSG_HEARTBEAT):
                # Toute autre trame entraine la fermeture (P1 minimal).
                return
    finally:
        try:
            win32pipe.DisconnectNamedPipe(pipe_handle)
        except pywintypes.error:
            pass


def serve_forever(stop_event: threading.Event) -> None:
    """Boucle principale du service. Cree une instance pipe par client.

    `stop_event` est signalee par winservice.SvcStop. La boucle teste
    l'event apres chaque deconnexion et entre deux accept.
    """
    _log("Demarrage de la boucle accept")
    while not stop_event.is_set():
        try:
            pipe_handle = _create_pipe_instance()
        except Exception as exc:
            _log(f"Echec creation pipe : {exc} — pause 2 s avant retry")
            if stop_event.wait(2.0):
                return
            continue

        try:
            _serve_one_connection(pipe_handle)
        except Exception as exc:
            _log(f"Erreur dans la session pipe : {exc}")
        finally:
            try:
                win32file.CloseHandle(pipe_handle)
            except pywintypes.error:
                pass
    _log("Stop_event recu, sortie de la boucle accept")


def stop_blocking_accept() -> None:
    """Debloque un ConnectNamedPipe en cours en se connectant nous-memes.

    Appele par winservice.SvcStop apres avoir signale stop_event, pour
    sortir la boucle serve_forever de son accept bloquant.
    """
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
        win32file.CloseHandle(handle)
        _log("Pipe debloque (connect/close)")
    except pywintypes.error as exc:
        _log(f"stop_blocking_accept : {exc} (probablement deja arrete)")


# Re-exporte un type alias pour usage par winservice.py.
HandlerFn = Callable[[tlv.Frame], bytes]
