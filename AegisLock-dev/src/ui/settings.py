"""
AegisLock — ui/settings.py
Page de réglages de l'application.

Paramètres :
 - Verrouillage automatique quand le téléphone s'éloigne
 - Délai de verrouillage
 - Seuil de distance RSSI
 - Exiger la biométrie pour déverrouiller
 - Notifications
 - Lancement au démarrage
"""
import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

from .. import app
from ..app import PairingState
from ..persistence import clear_paired_device


# ── Widgets locaux ─────────────────────────────────────────────────
_sw_auto_lock: Gtk.Switch | None = None
_scale_delay: Gtk.Scale | None = None
_scale_rssi: Gtk.Scale | None = None
_sw_biometric: Gtk.Switch | None = None
_sw_notify_lock: Gtk.Switch | None = None
_sw_notify_unlock: Gtk.Switch | None = None
_sw_start_on_boot: Gtk.Switch | None = None
_save_status_label: Gtk.Label | None = None
_paired_info_label: Gtk.Label | None = None


# ── Helpers ────────────────────────────────────────────────────────

def _make_setting_row(label_text: str, desc_text: str | None, control: Gtk.Widget) -> Gtk.Widget:
    """Ligne de réglage : label + description à gauche, widget à droite."""
    row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=16)
    row.get_style_context().add_class("settings-row")

    text_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
    text_box.set_hexpand(True)

    lbl = Gtk.Label(label=label_text)
    lbl.get_style_context().add_class("settings-label")
    lbl.set_halign(Gtk.Align.START)
    text_box.pack_start(lbl, False, False, 0)

    if desc_text:
        desc = Gtk.Label(label=desc_text)
        desc.get_style_context().add_class("settings-desc")
        desc.set_halign(Gtk.Align.START)
        desc.set_line_wrap(True)
        desc.set_max_width_chars(60)
        text_box.pack_start(desc, False, False, 0)

    row.pack_start(text_box, True, True, 0)
    control.set_valign(Gtk.Align.CENTER)
    row.pack_start(control, False, False, 0)
    return row


def _make_settings_group(group_title: str) -> Gtk.Box:
    group = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
    group.get_style_context().add_class("settings-group")

    title = Gtk.Label(label=group_title)
    title.get_style_context().add_class("settings-group-title")
    title.set_halign(Gtk.Align.START)
    group.pack_start(title, False, False, 0)

    return group


# ── Refresh ────────────────────────────────────────────────────────

def refresh_settings():
    """Met à jour les infos dynamiques de la page Réglages."""
    if _paired_info_label is None:
        return
    if app.paired_phone is not None:
        dev = app.paired_phone
        _paired_info_label.set_text(f"Parrainé : {dev.name} ({dev.address})")
    else:
        _paired_info_label.set_text(
            'Aucun téléphone parrainé. Rendez-vous dans "Parrainage".'
        )


# ── Callbacks ──────────────────────────────────────────────────────

def _on_save_settings(_btn):
    app.settings.auto_lock = _sw_auto_lock.get_active()
    app.settings.lock_delay_sec = int(_scale_delay.get_value())
    app.settings.rssi_threshold = int(_scale_rssi.get_value())
    app.settings.biometric_required = _sw_biometric.get_active()
    app.settings.notify_on_lock = _sw_notify_lock.get_active()
    app.settings.notify_on_unlock = _sw_notify_unlock.get_active()
    app.settings.start_on_boot = _sw_start_on_boot.get_active()
    # TODO: Persister dans un fichier de config
    _save_status_label.set_text("✓ Réglages sauvegardés avec succès !")


def _on_unpair(_btn):
    app.paired_phone = None
    app.pairing_state = PairingState.IDLE
    clear_paired_device()

    if "nav_bar" in app.widgets:
        app.widgets["nav_bar"].hide()

    # Import local pour éviter la dépendance circulaire
    from ..ui.setup import reset_setup
    reset_setup()

    switch = app.widgets.get("switch_page")
    if switch:
        switch("setup")


# ── Construction ───────────────────────────────────────────────────

def build_settings_page() -> Gtk.Widget:
    global _sw_auto_lock, _scale_delay, _scale_rssi, _sw_biometric
    global _sw_notify_lock, _sw_notify_unlock, _sw_start_on_boot
    global _save_status_label, _paired_info_label

    scroll = Gtk.ScrolledWindow()
    scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)

    page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=18)
    page.set_margin_start(30)
    page.set_margin_end(30)
    page.set_margin_top(24)
    page.set_margin_bottom(24)

    # ── Titre
    top = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=16)
    gear = Gtk.Image.new_from_icon_name("preferences-system-symbolic", Gtk.IconSize.DIALOG)
    top.pack_start(gear, False, False, 0)

    title_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
    title_box.set_hexpand(True)

    title = Gtk.Label(label="Réglages")
    title.get_style_context().add_class("section-title")
    title.set_halign(Gtk.Align.START)
    title_box.pack_start(title, False, False, 0)

    sub = Gtk.Label(
        label="Configurez le comportement du déverrouillage biométrique par téléphone."
    )
    sub.get_style_context().add_class("section-subtitle")
    sub.set_halign(Gtk.Align.START)
    title_box.pack_start(sub, False, False, 0)

    top.pack_start(title_box, True, True, 0)
    page.pack_start(top, False, False, 0)
    page.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

    # ════════════════════════════════════════════════════════════════
    #  Groupe 1 : Téléphone associé
    # ════════════════════════════════════════════════════════════════
    grp_phone = _make_settings_group("Téléphone associé")

    if app.paired_phone is not None:
        dev = app.paired_phone
        info_txt = f"Parrainé : {dev.name} ({dev.address})"
    else:
        info_txt = 'Aucun téléphone parrainé. Rendez-vous dans "Parrainage".'

    _paired_info_label = Gtk.Label(label=info_txt)
    _paired_info_label.get_style_context().add_class("settings-label")
    _paired_info_label.set_halign(Gtk.Align.START)
    grp_phone.pack_start(_paired_info_label, False, False, 0)

    unpair_btn = Gtk.Button(label="Supprimer le parrainage")
    unpair_btn.get_style_context().add_class("btn-danger")
    unpair_btn.set_halign(Gtk.Align.START)
    unpair_btn.set_margin_top(6)
    unpair_btn.connect("clicked", _on_unpair)
    grp_phone.pack_start(unpair_btn, False, False, 0)

    page.pack_start(grp_phone, False, False, 0)

    # ════════════════════════════════════════════════════════════════
    #  Groupe 2 : Verrouillage automatique
    # ════════════════════════════════════════════════════════════════
    grp_lock = _make_settings_group("Verrouillage automatique")

    _sw_auto_lock = Gtk.Switch()
    _sw_auto_lock.set_active(app.settings.auto_lock)
    grp_lock.pack_start(
        _make_setting_row(
            "Verrouillage automatique",
            "Verrouiller l'ordinateur quand le téléphone s'éloigne trop.",
            _sw_auto_lock,
        ),
        False, False, 0,
    )

    _scale_delay = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 120, 5)
    _scale_delay.set_value(app.settings.lock_delay_sec)
    _scale_delay.set_size_request(200, -1)
    _scale_delay.set_value_pos(Gtk.PositionType.RIGHT)
    grp_lock.pack_start(
        _make_setting_row(
            "Délai de verrouillage (secondes)",
            "Temps d'attente avant le verrouillage après perte du signal.",
            _scale_delay,
        ),
        False, False, 0,
    )

    _scale_rssi = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, -100, -30, 5)
    _scale_rssi.set_value(app.settings.rssi_threshold)
    _scale_rssi.set_size_request(200, -1)
    _scale_rssi.set_value_pos(Gtk.PositionType.RIGHT)
    grp_lock.pack_start(
        _make_setting_row(
            "Seuil de proximité (RSSI en dBm)",
            "Plus la valeur est proche de 0, plus le téléphone doit être proche.\n"
            "-50 = très proche, -80 = même pièce, -100 = loin.",
            _scale_rssi,
        ),
        False, False, 0,
    )

    page.pack_start(grp_lock, False, False, 0)

    # ════════════════════════════════════════════════════════════════
    #  Groupe 3 : Biométrie
    # ════════════════════════════════════════════════════════════════
    grp_bio = _make_settings_group("Biométrie")

    _sw_biometric = Gtk.Switch()
    _sw_biometric.set_active(app.settings.biometric_required)
    grp_bio.pack_start(
        _make_setting_row(
            "Exiger la biométrie",
            "Demander une validation biométrique (empreinte, Face ID) sur le\n"
            "téléphone pour déverrouiller l'ordinateur.",
            _sw_biometric,
        ),
        False, False, 0,
    )

    page.pack_start(grp_bio, False, False, 0)

    # ════════════════════════════════════════════════════════════════
    #  Groupe 4 : Notifications
    # ════════════════════════════════════════════════════════════════
    grp_notif = _make_settings_group("Notifications")

    _sw_notify_lock = Gtk.Switch()
    _sw_notify_lock.set_active(app.settings.notify_on_lock)
    grp_notif.pack_start(
        _make_setting_row(
            "Notification au verrouillage",
            "Envoyer une notification quand l'ordinateur se verrouille.",
            _sw_notify_lock,
        ),
        False, False, 0,
    )

    _sw_notify_unlock = Gtk.Switch()
    _sw_notify_unlock.set_active(app.settings.notify_on_unlock)
    grp_notif.pack_start(
        _make_setting_row(
            "Notification au déverrouillage",
            "Envoyer une notification quand l'ordinateur se déverrouille.",
            _sw_notify_unlock,
        ),
        False, False, 0,
    )

    page.pack_start(grp_notif, False, False, 0)

    # ════════════════════════════════════════════════════════════════
    #  Groupe 5 : Système
    # ════════════════════════════════════════════════════════════════
    grp_sys = _make_settings_group("Système")

    _sw_start_on_boot = Gtk.Switch()
    _sw_start_on_boot.set_active(app.settings.start_on_boot)
    grp_sys.pack_start(
        _make_setting_row(
            "Lancement au démarrage",
            "Démarrer AegisLock automatiquement à l'ouverture de la session.",
            _sw_start_on_boot,
        ),
        False, False, 0,
    )

    page.pack_start(grp_sys, False, False, 0)

    # ── Bouton sauvegarder
    actions = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=12)
    actions.set_margin_top(12)

    _save_status_label = Gtk.Label(label="")
    _save_status_label.get_style_context().add_class("section-subtitle")
    _save_status_label.set_halign(Gtk.Align.START)
    _save_status_label.set_hexpand(True)
    actions.pack_start(_save_status_label, True, True, 0)

    save_btn = Gtk.Button(label="Sauvegarder les réglages")
    save_btn.get_style_context().add_class("btn-save")
    save_btn.connect("clicked", _on_save_settings)
    actions.pack_start(save_btn, False, False, 0)

    page.pack_start(actions, False, False, 0)

    scroll.add(page)
    return scroll
