"""
AegisLock — ui/sidebar.py
Page dashboard principale.
"""
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

from .. import app
from ..assets import pixbuf_from_png


_status_value_label: Gtk.Label | None = None
_phone_value_label:  Gtk.Label | None = None
_phone_detail_label: Gtk.Label | None = None
_phone_badge:        Gtk.Label | None = None


def refresh_dashboard():
    if _phone_value_label is None:
        return

    if app.paired_phone is not None:
        dev = app.paired_phone
        _phone_value_label.set_text(dev.name or "Téléphone associé")
        ctx_v = _phone_value_label.get_style_context()
        ctx_v.remove_class("red")
        ctx_v.add_class("green")
        _phone_detail_label.set_text(dev.address or "—")

        if _phone_badge:
            _phone_badge.set_text("Associé")
            ctx_b = _phone_badge.get_style_context()
            ctx_b.remove_class("offline")
            ctx_b.add_class("status-badge")
    else:
        _phone_value_label.set_text("Aucun téléphone")
        ctx_v = _phone_value_label.get_style_context()
        ctx_v.remove_class("green")
        ctx_v.add_class("red")
        _phone_detail_label.set_text("Allez dans Réglages pour associer un téléphone.")

        if _phone_badge:
            _phone_badge.set_text("Non associé")
            ctx_b = _phone_badge.get_style_context()
            ctx_b.remove_class("status-badge")
            ctx_b.add_class("offline")


def build_dashboard_page() -> Gtk.Widget:
    global _status_value_label, _phone_value_label, _phone_detail_label, _phone_badge

    scroll = Gtk.ScrolledWindow()
    scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)

    page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=20)
    page.set_margin_start(36)
    page.set_margin_end(36)
    page.set_margin_top(32)
    page.set_margin_bottom(32)

    # ── En-tête ─────────────────────────────────────────────────────
    header_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)

    title_col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
    title_col.set_hexpand(True)

    wordmark = Gtk.Label()
    wordmark.set_markup(
        '<span font_weight="heavy" font_size="large" foreground="#e8eaf6">Aegis</span>'
        '<span font_weight="heavy" font_size="large" foreground="#4f7eff">Lock</span>'
    )
    wordmark.set_halign(Gtk.Align.START)
    title_col.pack_start(wordmark, False, False, 0)

    sub = Gtk.Label(label="Tableau de bord")
    sub.get_style_context().add_class("section-subtitle")
    sub.set_halign(Gtk.Align.START)
    title_col.pack_start(sub, False, False, 0)

    header_box.pack_start(title_col, True, True, 0)

    page.pack_start(header_box, False, False, 0)
    page.pack_start(
        Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0
    )

    # ── Rangée de stats (2 cartes) ───────────────────────────────────
    stats_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=14)

    # Carte téléphone
    card_phone = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
    card_phone.get_style_context().add_class("card")
    card_phone.set_hexpand(True)

    phone_header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
    ct_phone = Gtk.Label(label="TÉLÉPHONE")
    ct_phone.get_style_context().add_class("card-title")
    ct_phone.set_halign(Gtk.Align.START)
    ct_phone.set_hexpand(True)
    phone_header.pack_start(ct_phone, True, True, 0)

    _phone_badge = Gtk.Label(
        label="Associé" if app.paired_phone else "Non associé"
    )
    ctx_badge = _phone_badge.get_style_context()
    if app.paired_phone:
        ctx_badge.add_class("status-badge")
    else:
        ctx_badge.add_class("status-badge")
        ctx_badge.add_class("offline")
    phone_header.pack_start(_phone_badge, False, False, 0)
    card_phone.pack_start(phone_header, False, False, 0)

    phone_name_txt = (
        app.paired_phone.name if app.paired_phone else "Aucun téléphone"
    )
    _phone_value_label = Gtk.Label(label=phone_name_txt)
    _phone_value_label.get_style_context().add_class("card-value")
    if app.paired_phone:
        _phone_value_label.get_style_context().add_class("green")
    else:
        _phone_value_label.get_style_context().add_class("red")
    _phone_value_label.set_halign(Gtk.Align.START)
    _phone_value_label.set_ellipsize(3)  # PANGO_ELLIPSIZE_END
    card_phone.pack_start(_phone_value_label, False, False, 0)

    phone_detail_txt = (
        app.paired_phone.address
        if app.paired_phone
        else "Allez dans Réglages pour associer un téléphone."
    )
    _phone_detail_label = Gtk.Label(label=phone_detail_txt)
    _phone_detail_label.get_style_context().add_class("section-subtitle")
    _phone_detail_label.set_halign(Gtk.Align.START)
    _phone_detail_label.set_line_wrap(True)
    card_phone.pack_start(_phone_detail_label, False, False, 0)

    stats_row.pack_start(card_phone, True, True, 0)

    # Carte protection
    card_prot = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
    card_prot.get_style_context().add_class("card")
    card_prot.set_hexpand(True)

    ct_prot = Gtk.Label(label="PROTECTION")
    ct_prot.get_style_context().add_class("card-title")
    ct_prot.set_halign(Gtk.Align.START)
    card_prot.pack_start(ct_prot, False, False, 0)

    auto_lock_val = "Activée" if app.settings.auto_lock else "Désactivée"
    prot_value = Gtk.Label(label=auto_lock_val)
    prot_value.get_style_context().add_class("card-value")
    prot_value.get_style_context().add_class(
        "green" if app.settings.auto_lock else "red"
    )
    prot_value.set_halign(Gtk.Align.START)
    card_prot.pack_start(prot_value, False, False, 0)

    rssi_lbl = Gtk.Label(
        label=f"Seuil RSSI : {app.settings.rssi_threshold} dBm"
    )
    rssi_lbl.get_style_context().add_class("section-subtitle")
    rssi_lbl.set_halign(Gtk.Align.START)
    card_prot.pack_start(rssi_lbl, False, False, 0)

    stats_row.pack_start(card_prot, True, True, 0)

    page.pack_start(stats_row, False, False, 0)

    # ── Carte protocole ──────────────────────────────────────────────
    card_proto = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
    card_proto.get_style_context().add_class("card")

    ct_proto = Gtk.Label(label="PROTOCOLE")
    ct_proto.get_style_context().add_class("card-title")
    ct_proto.set_halign(Gtk.Align.START)
    card_proto.pack_start(ct_proto, False, False, 0)

    proto_rows = [
        ("Transport",   "BLE 5.0 Advertisement"),
        ("Chiffrement", "ECIES — ECDH P-256 + AES-256-GCM"),
        ("Phase 0",     "GATT — appairage PIN"),
        ("Phase 1",     "GATT — échange de clé ECDH"),
        ("Phase 2",     "Advertisement — commandes chiffrées"),
    ]
    for label, value in proto_rows:
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=0)
        lbl = Gtk.Label(label=label)
        lbl.get_style_context().add_class("section-subtitle")
        lbl.set_halign(Gtk.Align.START)
        lbl.set_size_request(140, -1)
        row.pack_start(lbl, False, False, 0)

        val = Gtk.Label(label=value)
        val.set_markup(
            f'<span font_family="monospace" foreground="#9aa5d0">{value}</span>'
        )
        val.set_halign(Gtk.Align.START)
        row.pack_start(val, True, True, 0)

        card_proto.pack_start(row, False, False, 0)

    page.pack_start(card_proto, False, False, 0)

    scroll.add(page)
    return scroll
