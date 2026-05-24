import asyncio
import hmac
import socket
import threading
import time
from typing import Any, Callable

from bless import (
    BlessServer,
    BlessGATTCharacteristic,
    GATTCharacteristicProperties,
    GATTAttributePermissions,
)
from gi.repository import GLib

from ..persistence import is_token_known, save_paired_device

UUID_service = "bf27730d-860a-4e09-889c-2d8b6a9e0fe7"
UUID_auth = "bf27730d-860a-4e09-889c-2d8b6a9e0fe0"

# Rate-limit : 5 echecs PIN consecutifs -> lockout 60s
MAX_PIN_FAILURES = 5
LOCKOUT_SECONDS = 60.0

_auth_thread: threading.Thread | None = None
_stop_event = threading.Event()
_loop: asyncio.AbstractEventLoop | None = None
_server: BlessServer | None = None
_is_authenticated = False
_failed_attempts = 0
_lockout_until = 0.0  # time.monotonic()


def _log(msg: str):
    print(f"[GATT] {msg}")


def pc_name() -> str:
    return socket.gethostname()


def _auth_worker(
    get_current_key: Callable[[], str],
    on_status: Callable[[str], None],
    on_paired: Callable[[dict], None],
    on_error: Callable[[str], None],
):
    global _loop, _server, _is_authenticated

    _loop = asyncio.new_event_loop()
    asyncio.set_event_loop(_loop)

    def on_read(characteristic: BlessGATTCharacteristic, **kwargs):
        _log(f"READ recu sur {characteristic.uuid} (taille={len(characteristic.value)} octets)")
        return characteristic.value

    def on_write(characteristic: BlessGATTCharacteristic, value: Any, **kwargs):
        global _is_authenticated, _failed_attempts, _lockout_until

        try:
            now = time.monotonic()
            if now < _lockout_until:
                remaining = _lockout_until - now
                _log(f"Lockout actif, rejet (encore {remaining:.1f}s)")
                GLib.idle_add(on_status, f"Trop d'essais. Reessayez dans {int(remaining)+1}s.")
                return

            raw_len = len(value) if value is not None else 0
            _log(f"WRITE recu sur {characteristic.uuid} ({raw_len} octets bruts)")

            try:
                data = value.decode("utf-8").strip()
            except UnicodeDecodeError as exc:
                _log(f"Payload non-UTF8 ignore : {exc} | bytes={bytes(value).hex()}")
                return

            _log(f"Payload UTF-8 decode : '{data}'")

            # La cle attendue est uniquement le PIN: on lit le dernier segment.
            # Exemples acceptes:
            #   - "123456"
            #   - "token:123456"
            #   - "AegisLock-host:123456"
            parts = data.split(":")
            received_pin = parts[-1] if parts else ""

            # Partie à modifier une fois que la gestion du token est supporté
            token = parts[0] if len(parts) >= 2 else "telephone"

            _log(f"Parsing -> token='{token}' | segments={len(parts)}")

            if not received_pin:
                _log("PIN vide apres parsing, abandon")
                return

            current_key = get_current_key()

            # Comparaison en temps constant — pas de leak via timing.
            authenticated = hmac.compare_digest(
                received_pin.encode("utf-8"),
                current_key.encode("utf-8"),
            )

            if not authenticated:
                _failed_attempts += 1
                _log(f"Echec PIN ({_failed_attempts}/{MAX_PIN_FAILURES})")
                if _failed_attempts >= MAX_PIN_FAILURES:
                    _lockout_until = now + LOCKOUT_SECONDS
                    _failed_attempts = 0
                    _log(f"Lockout active pour {LOCKOUT_SECONDS:.0f}s")
                    GLib.idle_add(on_status, f"Trop d'erreurs. Verrouille {int(LOCKOUT_SECONDS)}s.")
                else:
                    GLib.idle_add(on_status, "Code incorrect. Reessayez.")
                return

            _failed_attempts = 0
            _lockout_until = 0.0

            _log(f"PIN valide pour token='{token}'")
            if not is_token_known(token):
                save_paired_device(token=token, name=token)
                _log(f"Nouvel appareil parraine et persiste : '{token}'")
            else:
                _log(f"Appareil deja connu re-authentifie : '{token}'")

            _is_authenticated = True
            characteristic.value = b"Authenticated"
            try:
                if _server:
                    _server.update_value(UUID_service, UUID_auth)
                    _log("Notification 'Authenticated' envoyee au telephone")
            except Exception as exc:
                _log(f"Echec notification post-auth (non bloquant) : {exc}")

            GLib.idle_add(on_status, "Appareil authentifie via GATT")
            GLib.idle_add(on_paired, {"name": token})
            _log("Appairage termine, arret du serveur GATT auth programme")
            _stop_event.set()

        except Exception as e:
            _log(f"Exception inattendue dans on_write : {e}")
            GLib.idle_add(on_error, f"Erreur GATT: {e}")

    async def _run_server():
        global _server

        try:
            _server = BlessServer(name=f"AegisLock-{pc_name()}")
            _server.write_request_func = on_write
            _server.read_request_func = on_read

            await _server.add_new_service(UUID_service)
            await _server.add_new_characteristic(
                UUID_service,
                UUID_auth,
                properties=(
                    GATTCharacteristicProperties.write
                    | GATTCharacteristicProperties.read
                    | GATTCharacteristicProperties.notify
                ),
                permissions=(
                    GATTAttributePermissions.readable
                    | GATTAttributePermissions.writeable
                ),
                value=b"AegisLock",
            )

            await _server.start()
            _log(f"Serveur d'appairage demarre : nom='{_server.name}' service={UUID_service} char={UUID_auth}")
            GLib.idle_add(on_status, "Serveur GATT actif - en attente du telephone...")

            while not _stop_event.is_set():
                await asyncio.sleep(0.5)

            _log("Boucle serveur sortie : stop_event recu")

        except Exception as exc:
            _log(f"Erreur serveur GATT : {exc}")
            GLib.idle_add(on_error, str(exc))
        finally:
            try:
                if _server:
                    await _server.stop()
                    _log("Serveur d'appairage arrete proprement")
            except Exception as exc:
                _log(f"Erreur arret serveur (ignoree) : {exc}")

    try:
        _loop.run_until_complete(_run_server())
    finally:
        _loop.close()
        _loop = None


def gatt_start_auth(
    get_current_key: Callable[[], str],
    on_status: Callable[[str], None],
    on_paired: Callable[[dict], None],
    on_error: Callable[[str], None],
):
    global _auth_thread, _is_authenticated, _failed_attempts, _lockout_until

    _log("Demarrage du flux d'appairage GATT")
    _stop_event.clear()
    _is_authenticated = False
    _failed_attempts = 0
    _lockout_until = 0.0
    _auth_thread = threading.Thread(
        target=_auth_worker,
        args=(get_current_key, on_status, on_paired, on_error),
        daemon=True,
    )
    _auth_thread.start()
    _log("Thread d'appairage demarre")


def gatt_stop_auth():
    _log("Demande d'arret du flux d'appairage GATT")
    _stop_event.set()
    if _auth_thread and _auth_thread.is_alive():
        _auth_thread.join(timeout=3)
        if _auth_thread.is_alive():
            _log("Avertissement : thread d'appairage encore vivant apres timeout 3s")
        else:
            _log("Thread d'appairage termine")


async def main():
    """Mode standalone de debug GATT auth (sans UI)."""
    current_key = {"value": "000000"}

    def get_key() -> str:
        return current_key["value"]

    def on_status(msg: str):
        _log(msg)

    def on_paired(info: dict):
        _log(f"Paired: {info}")

    def on_error(msg: str):
        _log(f"Error: {msg}")

    gatt_start_auth(get_key, on_status, on_paired, on_error)
    while True:
        await asyncio.sleep(1)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        gatt_stop_auth()
        print("Exit")
