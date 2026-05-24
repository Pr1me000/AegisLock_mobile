"""
AegisLock — gatt/ecies_server.py
Serveur GATT — Phase 1 uniquement : échange de clés ECIES.

Reçoit TOKEN(32) || PK_phone(65) via GATT Write,
répond avec PK_dev(65) via GATT Notify,
dérive aes_key disponible pour ble.py (Phase 2).

Référence protocole : voir /aegis/ECIES_PROTOCOL.txt
"""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import socket
import threading
from typing import Callable

from bless import (
    BlessServer,
    BlessGATTCharacteristic,
    GATTCharacteristicProperties,
    GATTAttributePermissions,
)
from gi.repository import GLib

from cryptography.hazmat.backends import default_backend
from cryptography.hazmat.primitives.asymmetric.ec import (
    ECDH,
    SECP256R1,
    EllipticCurvePublicNumbers,
    generate_private_key,
)
from cryptography.hazmat.primitives.hashes import SHA256
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

from ..persistence import load_paired_device

UUID_ECIES_SERVICE = "bf27730d-860a-4e09-889c-2d8b6a9e0fe8"
UUID_ECIES_CHAR    = "bf27730d-860a-4e09-889c-2d8b6a9e0fe1"

# ── État serveur ───────────────────────────────────────────────────────
_server_thread: threading.Thread | None = None
_stop_event = threading.Event()
_loop: asyncio.AbstractEventLoop | None = None
_server: BlessServer | None = None

# ── Session ECIES — partagée avec ble.py (Phase 2) ────────────────────
# Jamais persistées sur disque, détruites après usage.
_session_lock = threading.Lock()
_ecies_aes_key: bytearray | None = None   # Clé AES-256 dérivée en Phase 1
_ecies_token: bytes | None = None         # TOKEN validé en Phase 1
_ecies_rx_counter: int = -1               # Dernier compteur accepté (anti-replay)


def _log(msg: str) -> None:
    print(f"[ECIES] {msg}")


def _zeroize(buf: bytearray) -> None:
    """Écrase chaque octet à zéro — protection mémoire post-usage."""
    for i in range(len(buf)):
        buf[i] = 0


def _get_stored_token() -> bytes | None:
    """TOKEN = SHA-256(identifiant mobile persisté lors du parrainage)."""
    data = load_paired_device()
    if not data:
        return None
    token_str = data.get("token", "")
    if not token_str:
        return None
    return hashlib.sha256(token_str.encode("utf-8")).digest()


def _load_uncompressed_pubkey(raw: bytes):
    """Charge PK P-256 depuis format non compressé : 0x04 || X(32) || Y(32)."""
    if len(raw) != 65 or raw[0] != 0x04:
        raise ValueError(f"PK invalide : {len(raw)} octets, premier octet=0x{raw[0]:02x}")
    x = int.from_bytes(raw[1:33], "big")
    y = int.from_bytes(raw[33:65], "big")
    return EllipticCurvePublicNumbers(x, y, SECP256R1()).public_key(default_backend())


# ── API session (utilisée par ble.py pour Phase 2) ────────────────────

def get_ecies_session() -> tuple[bytearray, bytes] | None:
    """Retourne (aes_key_copie, token_copie) si une session est active, None sinon."""
    with _session_lock:
        if _ecies_aes_key is None or _ecies_token is None:
            return None
        # Copies pour éviter tout accès concurrent à la mémoire interne
        return bytearray(_ecies_aes_key), bytes(_ecies_token)


def verify_and_update_counter(received: int) -> bool:
    """
    Anti-replay : accepte uniquement les compteurs strictement croissants.
    Retourne True et met à jour si valide, False sinon (rejeter silencieusement).
    """
    global _ecies_rx_counter
    with _session_lock:
        if received <= _ecies_rx_counter:
            return False
        _ecies_rx_counter = received
        return True


# ── Worker GATT ───────────────────────────────────────────────────────

def _ecies_worker(
    on_status: Callable[[str], None],
    on_error: Callable[[str], None],
) -> None:
    global _loop, _server, _ecies_aes_key, _ecies_token, _ecies_rx_counter

    _loop = asyncio.new_event_loop()
    asyncio.set_event_loop(_loop)

    def on_read(characteristic: BlessGATTCharacteristic, **kwargs) -> bytearray:
        return characteristic.value

    def on_write(characteristic: BlessGATTCharacteristic, value, **kwargs) -> None:
        """Phase 1 : reçoit TOKEN(32) || PK_phone(65) = 97 octets."""
        global _ecies_aes_key, _ecies_token, _ecies_rx_counter

        payload = bytes(value)

        if len(payload) != 97:
            _log(f"Phase 1 ignorée : {len(payload)} octets ≠ 97")
            return

        received_token: bytes = payload[:32]
        pk_phone_bytes: bytes = payload[32:97]

        stored_token = _get_stored_token()
        if stored_token is None:
            return  # Pas d'appareil parrainé — fail-silent

        # Comparaison en temps constant — anti-timing attack
        if not hmac.compare_digest(received_token, stored_token):
            _log("Phase 1 ignorée : TOKEN invalide")
            return  # Fail-silent

        # TOKEN valide — générer paire éphémère P-256
        sk_dev = generate_private_key(SECP256R1(), default_backend())
        pk_dev_bytes = sk_dev.public_key().public_bytes(
            Encoding.X962, PublicFormat.UncompressedPoint
        )  # 65 octets

        try:
            pk_phone = _load_uncompressed_pubkey(pk_phone_bytes)
        except ValueError as exc:
            _log(f"Phase 1 ignorée : {exc}")
            del sk_dev
            return  # Fail-silent

        # ECDH → shared_secret
        shared_secret_buf = bytearray(sk_dev.exchange(ECDH(), pk_phone))
        del sk_dev  # Destruction immédiate — jamais persisté

        # HKDF-SHA256 : ikm=shared_secret, salt=TOKEN, info=PK_phone||PK_dev
        raw_key = HKDF(
            algorithm=SHA256(),
            length=32,
            salt=received_token,
            info=pk_phone_bytes + pk_dev_bytes,
            backend=default_backend(),
        ).derive(bytes(shared_secret_buf))

        _zeroize(shared_secret_buf)
        del shared_secret_buf

        # Stocker la session pour Phase 2 (ble.py) — sous lock pour thread-safety
        with _session_lock:
            if _ecies_aes_key is not None:
                _zeroize(_ecies_aes_key)
            _ecies_aes_key = bytearray(raw_key)
            _ecies_token = received_token
            _ecies_rx_counter = -1  # Réinitialiser le compteur anti-replay
        del raw_key

        # GATT Notify → PK_dev (65 octets) — le mobile dérive la même aes_key.
        # Planifié via call_soon_threadsafe pour garantir l'exécution dans le bon thread.
        characteristic.value = bytearray(pk_dev_bytes)
        if _server and _loop:
            def _do_notify():
                try:
                    _server.update_value(UUID_ECIES_SERVICE, UUID_ECIES_CHAR)
                except Exception as exc:
                    _log(f"Erreur notification PK_dev : {exc}")
            _loop.call_soon_threadsafe(_do_notify)

        _log("Phase 1 OK — session ECIES établie, Phase 2 active sur BLE")
        GLib.idle_add(on_status, "ECIES : échange de clés réussi — canal chiffré actif")

    async def _run_server() -> None:
        global _server
        try:
            _server = BlessServer(name=f"AegisLock-{socket.gethostname()}")
            _server.write_request_func = on_write
            _server.read_request_func = on_read

            await _server.add_new_service(UUID_ECIES_SERVICE)
            await _server.add_new_characteristic(
                UUID_ECIES_SERVICE,
                UUID_ECIES_CHAR,
                properties=(
                    GATTCharacteristicProperties.write
                    | GATTCharacteristicProperties.read
                    | GATTCharacteristicProperties.notify
                ),
                permissions=(
                    GATTAttributePermissions.readable
                    | GATTAttributePermissions.writeable
                ),
                value=bytearray(b"ECIES"),
            )

            await _server.start()
            _log(f"Serveur ECIES Phase 1 démarré : {_server.name}")
            GLib.idle_add(on_status, "Canal ECIES actif — en attente du téléphone")

            while not _stop_event.is_set():
                await asyncio.sleep(0.5)

        except Exception as exc:
            _log(f"Erreur : {exc}")
            GLib.idle_add(on_error, str(exc))
        finally:
            try:
                if _server:
                    await _server.stop()
            except Exception:
                pass

    try:
        _loop.run_until_complete(_run_server())
    finally:
        _loop.close()
        _loop = None


# ── API publique ───────────────────────────────────────────────────────

def ecies_start(
    on_status: Callable[[str], None],
    on_error: Callable[[str], None],
) -> None:
    """Démarre le serveur GATT ECIES (Phase 1 uniquement)."""
    global _server_thread

    _stop_event.clear()
    _server_thread = threading.Thread(
        target=_ecies_worker,
        args=(on_status, on_error),
        daemon=True,
    )
    _server_thread.start()


def ecies_stop() -> None:
    """Arrête le serveur et zeroize les secrets de session."""
    global _ecies_aes_key, _ecies_token, _ecies_rx_counter, _server_thread

    _stop_event.set()
    with _session_lock:
        if _ecies_aes_key is not None:
            _zeroize(_ecies_aes_key)
            _ecies_aes_key = None
        _ecies_token = None
        _ecies_rx_counter = -1  # BUG FIX : réinitialisation du compteur anti-replay

    if _server_thread and _server_thread.is_alive():
        _server_thread.join(timeout=3)
    _server_thread = None  # BUG FIX : réinitialisation de la référence au thread
