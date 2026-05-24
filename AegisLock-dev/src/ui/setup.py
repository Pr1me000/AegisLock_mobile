"""
AegisLock — ui/setup.py
Assistant de configuration initiale (premier lancement ou après oubli d'appareil).

Flux :
 1. Bienvenue  — présentation de l'app
 2. Parrainage — QR code + authentification GATT
 3. Succès     — accès à l'interface principale
"""
import os

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import Gtk, GLib, GdkPixbuf

from .. import app
from ..app import Device, PairingState
from ..ble.qrcode import QRCode
from ..gatt.gatt import gatt_start_auth, gatt_stop_auth
from ..gatt.ecies_server import ecies_start, ecies_stop
from ..ble.ble import ble_start_monitoring, ble_stop_monitoring
from ..persistence import load_paired_device

_QR_IMG_PATH = os.path.join(os.getcwd(), "qr_code.png")
_STEP_CLASSES = ("pairing-step", "pairing-step-active", "pairing-step-done")

# ── Widgets ────────────────────────────────────────────────────────
_inner_stack: Gtk.Stack | None = None
_qr_image: Gtk.Image | None = None
_qr_key_label: Gtk.Label | None = None
_qr_timer_label: Gtk.Label | None = None
_status_label: Gtk.Label | None = None
_done_name_label: Gtk.Label | None = None
_step_labels: list[Gtk.Label] = []

# ── QR / timers ────────────────────────────────────────────────────
_qr: QRCode | None = None
_qr_refresh_timer_id: int | None = None
_countdown_timer_id: int | None = None
_countdown_remaining: int = 0


def _log(msg: str):
    print(f"[SETUP] {msg}")


# ── Step styles ────────────────────────────────────────────────────

def _update_step_styles():
    mapping = {
        PairingState.IDLE:         (0, 0, 0),
        PairingState.QR_DISPLAYED: (1, 0, 0),
        PairingState.SCANNING:     (2, 1, 0),
        PairingState.PAIRING:      (2, 2, 1),
        PairingState.DONE:         (2, 2, 2),
    }
    levels = mapping.get(app.pairing_state, (0, 0, 0))
    for i, lbl in enumerate(_step_labels):
        ctx = lbl.get_style_context()
        for c in _STEP_CLASSES:
            ctx.remove_class(c)
        ctx.add_class(_STEP_CLASSES[levels[i]])


# ── QR helpers ─────────────────────────────────────────────────────

def _load_qr_pixbuf(size: int = 260) -> GdkPixbuf.Pixbuf | None:
    if not os.path.isfile(_QR_IMG_PATH):
        return None
    try:
        pb = GdkPixbuf.Pixbuf.new_from_file(_QR_IMG_PATH)
        return pb.scale_simple(size, size, GdkPixbuf.InterpType.BILINEAR)
    except Exception as e:
        _log(f"Erreur chargement QR : {e}")
        return None


def _generate_and_display_qr():
    global _countdown_remaining
    if not _qr:
        return
    key = _qr.generate_qr_code()
    _log(f"QR généré — clé : {key}")
    pixbuf = _load_qr_pixbuf()
    if _qr_image and pixbuf:
        _qr_image.set_from_pixbuf(pixbuf)
    if _qr_key_label:
        _qr_key_label.set_text(f"Code : {key}")
    _countdown_remaining = _qr.intervalle
    _update_timer_label()


def _update_timer_label():
    if _qr_timer_label:
        _qr_timer_label.set_text(f"Nouveau code dans {_countdown_remaining}s")


def _on_qr_refresh_timer() -> bool:
    if app.pairing_state in (PairingState.DONE, PairingState.IDLE):
        return False
    _generate_and_display_qr()
    return True


def _on_countdown_tick() -> bool:
    global _countdown_remaining
    if app.pairing_state in (PairingState.DONE, PairingState.IDLE):
        return False
    if _countdown_remaining > 0:
        _countdown_remaining -= 1
    _update_timer_label()
    return True


# ── BLE callbacks (post-parrainage) ───────────────────────────────

def _on_ble_status(msg: str):
    _log(f"BLE: {msg}")
    return False


def _on_ble_lock():
    # Le verrouillage systeme est deja declenche par ble.py via src/platform/.
    # On ne fait ici que mettre a jour l'etat applicatif (UI).
    if app.paired_phone is not None:
        app.paired_phone.locked = True
    return False


def _on_ble_unlock():
    if app.paired_phone is not None:
        app.paired_phone.locked = False
    return False


def _on_ble_error(msg: str):
    _log(f"BLE erreur : {msg}")
    return False


# ── GATT callbacks ────────────────────────────────────────────────

def _on_gatt_status(msg: str):
    if _status_label:
        _status_label.set_text(msg)
    return False


def _on_gatt_error(msg: str):
    _log(f"GATT erreur : {msg}")
    if _status_label:
        _status_label.set_text(f"Erreur : {msg}")
    return False


def _on_gatt_paired(device_info: dict):
    global _qr_refresh_timer_id, _countdown_timer_id

    name = device_info.get("name", "Téléphone")
    _log(f"Parrainage réussi : {name}")

    if _qr_refresh_timer_id is not None:
        GLib.source_remove(_qr_refresh_timer_id)
        _qr_refresh_timer_id = None
    if _countdown_timer_id is not None:
        GLib.source_remove(_countdown_timer_id)
        _countdown_timer_id = None

    phone = Device(
        name=name,
        dev_type="Téléphone (parrainé)",
        address="",
        locked=False,
    )
    app.paired_phone = phone
    app.pairing_state = PairingState.DONE
    _update_step_styles()

    if _done_name_label:
        _done_name_label.set_text(name)
    if _inner_stack:
        _inner_stack.set_visible_child_name("done")

    return False


# ── Navigation interne ────────────────────────────────────────────

def _go_to_pairing(_btn=None):
    global _qr, _qr_refresh_timer_id, _countdown_timer_id

    if _inner_stack:
        _inner_stack.set_visible_child_name("pairing")

    app.pairing_state = PairingState.QR_DISPLAYED
    _update_step_styles()

    _qr = QRCode(taille=6, intervalle=15)
    _generate_and_display_qr()

    _qr_refresh_timer_id = GLib.timeout_add_seconds(_qr.intervalle, _on_qr_refresh_timer)
    _countdown_timer_id = GLib.timeout_add_seconds(1, _on_countdown_tick)

    if _status_label:
        _status_label.set_text(
            "Ouvrez l'application AegisLock sur votre téléphone\n"
            "et scannez le QR code ci-dessus."
        )

    app.pairing_state = PairingState.SCANNING
    _update_step_styles()

    gatt_start_auth(
        get_current_key=lambda: _qr.current_key if _qr else "",
        on_status=_on_gatt_status,
        on_paired=_on_gatt_paired,
        on_error=_on_gatt_error,
    )


def _finish_setup(_btn=None):
    """Lance le BLE monitoring + serveur ECIES et bascule vers l'interface principale."""
    ble_start_monitoring(
        on_status=_on_ble_status,
        on_lock=_on_ble_lock,
        on_unlock=_on_ble_unlock,
        on_error=_on_ble_error,
    )
    ecies_start(
        on_status=_on_ble_status,
        on_error=_on_ble_error,
    )

    if "nav_bar" in app.widgets:
        app.widgets["nav_bar"].show()

    if "set_active_nav" in app.widgets:
        app.widgets["set_active_nav"]("dashboard")

    switch = app.widgets.get("switch_page")
    if switch:
        switch("dashboard")

    # Import local pour éviter la dépendance circulaire
    from ..ui.sidebar import refresh_dashboard
    refresh_dashboard()


# ── API publique ──────────────────────────────────────────────────

def stop_setup():
    """Stoppe proprement le parrainage en cours (GATT + timers)."""
    global _qr, _qr_refresh_timer_id, _countdown_timer_id

    gatt_stop_auth()

    if _qr_refresh_timer_id is not None:
        GLib.source_remove(_qr_refresh_timer_id)
        _qr_refresh_timer_id = None
    if _countdown_timer_id is not None:
        GLib.source_remove(_countdown_timer_id)
        _countdown_timer_id = None

    _qr = None


def reset_setup():
    """Remet le wizard à l'étape Bienvenue (appelé après dé-parrainage).

    Libère explicitement l'adaptateur BLE : un seul BlessServer peut être actif
    a la fois sur BlueZ — sans cet arret, le futur gatt_start_auth entrerait
    en collision avec le serveur ECIES laisse en cours d'execution.
    """
    _log("reset_setup : liberation de l'adaptateur BLE (ECIES + scanner + GATT)")
    ble_stop_monitoring()
    ecies_stop()
    stop_setup()
    app.pairing_state = PairingState.IDLE
    _update_step_styles()

    if _inner_stack:
        _inner_stack.set_visible_child_name("welcome")
    if _status_label:
        _status_label.set_text("")
    if _qr_image:
        _qr_image.clear()
    if _qr_key_label:
        _qr_key_label.set_text("Code : ------")
    if _qr_timer_label:
        _qr_timer_label.set_text("")


def restore_paired_device() -> bool:
    """Charge l'appareil parrainé depuis la persistance et relance le BLE.

    Appelé au démarrage. Retourne True si un appareil a été restauré.
    """
    data = load_paired_device()
    if not data:
        return False

    phone = Device(
        name=data["name"],
        dev_type="Téléphone (parrainé)",
        address=data.get("address", ""),
        locked=False,
    )
    app.paired_phone = phone
    app.pairing_state = PairingState.DONE

    _log(f"Appareil restauré : {phone.name}")

    ble_start_monitoring(
        on_status=_on_ble_status,
        on_lock=_on_ble_lock,
        on_unlock=_on_ble_unlock,
        on_error=_on_ble_error,
    )
    ecies_start(
        on_status=_on_ble_status,
        on_error=_on_ble_error,
    )
    return True


# ── Construction ──────────────────────────────────────────────────

def _build_welcome_page() -> Gtk.Widget:
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=20)
    box.set_halign(Gtk.Align.CENTER)
    box.set_valign(Gtk.Align.CENTER)

    from ..assets import pixbuf_from_png
    pb = pixbuf_from_png(96, 96)
    if pb:
        logo = Gtk.Image.new_from_pixbuf(pb)
    else:
        logo = Gtk.Image.new_from_icon_name("security-high-symbolic", Gtk.IconSize.DIALOG)
        logo.set_pixel_size(96)
    logo.set_margin_bottom(8)
    box.pack_start(logo, False, False, 0)

    title = Gtk.Label(label="Bienvenue sur AegisLock")
    title.get_style_context().add_class("login-title")
    box.pack_start(title, False, False, 0)

    desc = Gtk.Label(
        label="Associez votre téléphone Android pour déverrouiller\n"
              "votre ordinateur par biométrie et proximité BLE.\n\n"
              "Cette configuration ne se fait qu'une seule fois."
    )
    desc.get_style_context().add_class("section-subtitle")
    desc.set_halign(Gtk.Align.CENTER)
    desc.set_justify(Gtk.Justification.CENTER)
    box.pack_start(desc, False, False, 0)

    btn = Gtk.Button(label="Commencer le parrainage")
    btn.get_style_context().add_class("btn-primary")
    btn.set_halign(Gtk.Align.CENTER)
    btn.set_size_request(260, -1)
    btn.set_margin_top(16)
    btn.connect("clicked", _go_to_pairing)
    box.pack_start(btn, False, False, 0)

    return box


def _build_pairing_page() -> Gtk.Widget:
    global _qr_image, _qr_key_label, _qr_timer_label, _status_label, _step_labels

    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14)
    box.set_halign(Gtk.Align.CENTER)
    box.set_valign(Gtk.Align.CENTER)
    box.set_margin_top(20)
    box.set_margin_bottom(20)

    steps_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
    _step_labels = []
    for text in ["① QR Code", "② Authentification", "③ Parrainé"]:
        lbl = Gtk.Label(label=text)
        lbl.get_style_context().add_class("pairing-step")
        steps_box.pack_start(lbl, True, True, 0)
        _step_labels.append(lbl)
    box.pack_start(steps_box, False, False, 0)

    box.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 4)

    qr_frame = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
    qr_frame.get_style_context().add_class("qr-frame")
    qr_frame.set_halign(Gtk.Align.CENTER)

    _qr_image = Gtk.Image()
    _qr_image.set_size_request(260, 260)
    qr_frame.pack_start(_qr_image, False, False, 0)
    box.pack_start(qr_frame, False, False, 0)

    _qr_key_label = Gtk.Label(label="Code : ------")
    _qr_key_label.get_style_context().add_class("qr-key-label")
    box.pack_start(_qr_key_label, False, False, 0)

    _qr_timer_label = Gtk.Label(label="")
    _qr_timer_label.get_style_context().add_class("qr-timer-label")
    box.pack_start(_qr_timer_label, False, False, 0)

    _status_label = Gtk.Label(label="")
    _status_label.get_style_context().add_class("section-subtitle")
    _status_label.set_halign(Gtk.Align.CENTER)
    _status_label.set_justify(Gtk.Justification.CENTER)
    _status_label.set_margin_top(8)
    box.pack_start(_status_label, False, False, 0)

    return box


def _build_done_page() -> Gtk.Widget:
    global _done_name_label

    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=18)
    box.set_halign(Gtk.Align.CENTER)
    box.set_valign(Gtk.Align.CENTER)

    icon = Gtk.Image.new_from_icon_name("emblem-ok-symbolic", Gtk.IconSize.DIALOG)
    icon.set_pixel_size(72)
    box.pack_start(icon, False, False, 0)

    title = Gtk.Label(label="Parrainage réussi !")
    title.get_style_context().add_class("section-title")
    box.pack_start(title, False, False, 0)

    _done_name_label = Gtk.Label(label="")
    _done_name_label.get_style_context().add_class("section-subtitle")
    box.pack_start(_done_name_label, False, False, 0)

    desc = Gtk.Label(
        label="Votre téléphone est maintenant associé à cet ordinateur.\n"
              "Vous pouvez déverrouiller votre session par biométrie et proximité BLE."
    )
    desc.get_style_context().add_class("section-subtitle")
    desc.set_halign(Gtk.Align.CENTER)
    desc.set_justify(Gtk.Justification.CENTER)
    box.pack_start(desc, False, False, 0)

    btn = Gtk.Button(label="Accéder à l'application")
    btn.get_style_context().add_class("btn-primary")
    btn.set_halign(Gtk.Align.CENTER)
    btn.set_size_request(260, -1)
    btn.set_margin_top(12)
    btn.connect("clicked", _finish_setup)
    box.pack_start(btn, False, False, 0)

    return box


def build_setup_page() -> Gtk.Widget:
    global _inner_stack

    outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
    outer.set_halign(Gtk.Align.CENTER)
    outer.set_valign(Gtk.Align.CENTER)

    _inner_stack = Gtk.Stack()
    _inner_stack.set_transition_type(Gtk.StackTransitionType.SLIDE_LEFT)
    _inner_stack.set_transition_duration(300)
    _inner_stack.add_named(_build_welcome_page(), "welcome")
    _inner_stack.add_named(_build_pairing_page(), "pairing")
    _inner_stack.add_named(_build_done_page(), "done")
    _inner_stack.set_visible_child_name("welcome")

    outer.pack_start(_inner_stack, False, False, 0)
    return outer
