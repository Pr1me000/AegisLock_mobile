"""
AegisLock — ble/ble.py
Module BLE post-authentification (Phase 2). OS-neutre.

Ce fichier ne gere plus le parrainage :
- Le parrainage/auth se fait via GATT (gatt.py)
- L'echange de cles ECIES se fait via ecies_server.py (Phase 1)
- Ici, on ecoute les commandes lock/unlock chiffrees AES-GCM du telephone

Les operations systeme (verrouillage/deverrouillage) sont deleguees a
src/platform/ qui dispatch selon sys.platform (Linux / Windows).

Format des paquets BLE manufacturer_data (Phase 2) :
    counter(4 octets big-endian) || AES-GCM(nonce=counter||00*8, plaintext=commande)
Le tag AES-GCM (16 octets) est inclus automatiquement dans le ciphertext.
Taille totale : 4 + len(cmd) + 16 octets (ex: "unlock" → 26 octets).
"""
from __future__ import annotations

import asyncio
import concurrent.futures
import threading
from typing import Callable

from bleak import BleakScanner
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from gi.repository import GLib

from ..platform import lock_computer, unlock_computer

UUID_SERVICE = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7"

_monitor_thread: threading.Thread | None = None
_stop_event = threading.Event()
# Executor dedie aux commandes systeme (lock/unlock) : evite de bloquer
# le scanner BLE pendant un subprocess.run lent (polkit, loginctl, etc.).
_cmd_executor: concurrent.futures.ThreadPoolExecutor | None = None


def _log(msg: str):
    print(f"[BLE] {msg}")


def _decrypt_ble_command(raw: bytes, aes_key: bytearray) -> tuple[str, int] | None:
    """
    Déchiffre un paquet BLE chiffré AES-GCM.

    Format  : counter(4 octets big-endian) || ciphertext+tag(16)
    Nonce   : counter(4) complété à 12 octets avec des zéros
    Retourne: (commande_utf8_lower, counter) ou None si invalide/altéré.
    """
    # Minimum : 4 (counter) + 1 (cmd) + 16 (tag AES-GCM) = 21 octets
    if len(raw) < 21:
        return None
    counter_bytes = raw[:4]
    encrypted = raw[4:]  # ciphertext || tag (tag intégré par AESGCM.encrypt)
    counter = int.from_bytes(counter_bytes, "big")
    nonce = counter_bytes + b'\x00' * 8  # 12 octets requis par AES-GCM
    try:
        aesgcm = AESGCM(bytes(aes_key))
        plaintext = aesgcm.decrypt(nonce, encrypted, None)
        return plaintext.decode("utf-8").strip().lower(), counter
    except Exception:
        # Déchiffrement échoué : clé invalide, tag altéré ou données corrompues
        return None


def _monitor_worker(
    on_status: Callable[[str], None],
    on_lock: Callable[[], None],
    on_unlock: Callable[[], None],
    on_error: Callable[[str], None],
):
    loop = asyncio.new_event_loop()
    asyncio.set_event_loop(loop)

    def detection(device, advertisement_data):
        uuids = [u.lower() for u in (advertisement_data.service_uuids or [])]
        if UUID_SERVICE not in uuids:
            return

        if not advertisement_data.manufacturer_data:
            return

        try:
            raw_data = bytes(list(advertisement_data.manufacturer_data.values())[0])
        except Exception:
            return

        # Import local pour éviter la dépendance circulaire au chargement du module
        from ..gatt.ecies_server import get_ecies_session, verify_and_update_counter

        session = get_ecies_session()
        if session is None:
            _log(f"Paquet BLE rejeté depuis {device.address} : aucune session ECIES active")
            return

        aes_key, _ = session
        result = _decrypt_ble_command(raw_data, aes_key)
        if result is None:
            _log(f"Déchiffrement échoué depuis {device.address} — paquet rejeté")
            return

        data, counter = result
        if not verify_and_update_counter(counter):
            _log(f"Anti-replay : compteur {counter} rejeté depuis {device.address}")
            return

        _log(f"Cmd déchiffrée depuis {device.address}: {data}")

        # data est deja en minuscules (cf. _decrypt_ble_command).
        # Tester "unlock" AVANT "lock" car "lock" in "unlock" matche.
        if "unlock" in data:
            if _cmd_executor:
                _cmd_executor.submit(unlock_computer)
            GLib.idle_add(on_status, "Commande UNLOCK reçue")
            GLib.idle_add(on_unlock)
        elif "lock" in data:
            if _cmd_executor:
                _cmd_executor.submit(lock_computer)
            GLib.idle_add(on_status, "Commande LOCK reçue")
            GLib.idle_add(on_lock)

    async def _run_monitor():
        try:
            scanner = BleakScanner(detection)
            await scanner.start()
            GLib.idle_add(on_status, "BLE post-auth actif")
            _log("BLE monitor started")

            while not _stop_event.is_set():
                await asyncio.sleep(0.5)

            await scanner.stop()
            _log("BLE monitor stopped")
        except Exception as exc:
            _log(f"BLE monitor error: {exc}")
            GLib.idle_add(on_error, str(exc))

    try:
        loop.run_until_complete(_run_monitor())
    finally:
        loop.close()


def ble_start_monitoring(
    on_status: Callable[[str], None],
    on_lock: Callable[[], None],
    on_unlock: Callable[[], None],
    on_error: Callable[[str], None],
):
    global _monitor_thread, _cmd_executor

    _stop_event.clear()
    if _cmd_executor is None:
        _cmd_executor = concurrent.futures.ThreadPoolExecutor(
            max_workers=2, thread_name_prefix="ble-cmd"
        )
    _monitor_thread = threading.Thread(
        target=_monitor_worker,
        args=(on_status, on_lock, on_unlock, on_error),
        daemon=True,
    )
    _monitor_thread.start()


def ble_stop_monitoring():
    _stop_event.set()
    if _monitor_thread and _monitor_thread.is_alive():
        _monitor_thread.join(timeout=3)


def ble_cleanup():
    global _cmd_executor
    ble_stop_monitoring()
    if _cmd_executor is not None:
        _cmd_executor.shutdown(wait=False, cancel_futures=True)
        _cmd_executor = None
