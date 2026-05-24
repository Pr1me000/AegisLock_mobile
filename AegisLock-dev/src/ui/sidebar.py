"""
AegisLock — ui/sidebar.py
Page dashboard et fonctions de refresh associées.
(La navigation est gérée dans main.py via la headerbar.)
"""
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

from .. import app
from ..assets import pixbuf_from_png


# ── Widgets dashboard ───────────────────────────────────────────────
_paired_status_label: Gtk.Label | None = None
_paired_detail_label: Gtk.Label | None = None


# ── Refresh ────────────────────────────────────────────────────────

def refresh_dashboard():
    """Met à jour la carte téléphone du dashboard."""
    if _paired_status_label is None:
        return

    if app.paired_phone is not None:
        dev = app.paired_phone
        _paired_status_label.set_text(f"✓ {dev.name}")
        ctx = _paired_status_label.get_style_context()
        ctx.remove_class("red")
        ctx.add_class("green")
        _paired_detail_label.set_text(
            f"Type : {dev.dev_type}\nAdresse MAC : {dev.address or '—'}"
        )
    else:
        _paired_status_label.set_text("Aucun téléphone associé")
        ctx = _paired_status_label.get_style_context()
        ctx.remove_class("green")
        ctx.add_class("red")
        _paired_detail_label.set_text(
            'Allez dans Réglages pour associer un nouveau téléphone.'
        )


# ── Construction ────────────────────────────────────────────────────

def build_dashboard_page() -> Gtk.Widget:
    global _paired_status_label, _paired_detail_label

    scroll = Gtk.ScrolledWindow()
    scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)

    page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=24)
    page.set_margin_start(40)
    page.set_margin_end(40)
    page.set_margin_top(36)
    page.set_margin_bottom(36)

    # ── En-tête
    top = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=16)

    logo_pb = pixbuf_from_png(52, 52)
    if logo_pb:
        logo = Gtk.Image.new_from_pixbuf(logo_pb)
    else:
        logo = Gtk.Image.new_from_icon_name("security-high-symbolic", Gtk.IconSize.DIALOG)
    top.pack_start(logo, False, False, 0)

    title_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=3)
    title = Gtk.Label(label="Tableau de bord")
    title.get_style_context().add_class("section-title")
    title.set_halign(Gtk.Align.START)
    title_box.pack_start(title, False, False, 0)

    sub = Gtk.Label(label="État de la protection biométrique de votre session.")
    sub.get_style_context().add_class("section-subtitle")
    sub.set_halign(Gtk.Align.START)
    title_box.pack_start(sub, False, False, 0)

    top.pack_start(title_box, True, True, 0)
    page.pack_start(top, False, False, 0)
    page.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 0)

    # ── Carte téléphone parrainé
    card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
    card.get_style_context().add_class("card")

    card_header = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
    phone_icon = Gtk.Image.new_from_icon_name("phone-symbolic", Gtk.IconSize.MENU)
    card_header.pack_start(phone_icon, False, False, 0)

    ct = Gtk.Label(label="TÉLÉPHONE ASSOCIÉ")
    ct.get_style_context().add_class("card-title")
    ct.set_halign(Gtk.Align.START)
    card_header.pack_start(ct, False, False, 0)
    card.pack_start(card_header, False, False, 0)

    if app.paired_phone is not None:
        status_txt  = f"✓ {app.paired_phone.name}"
        status_cls  = "green"
        detail_txt  = (
            f"Type : {app.paired_phone.dev_type}\n"
            f"Adresse MAC : {app.paired_phone.address or '—'}"
        )
    else:
        status_txt = "Aucun téléphone associé"
        status_cls = "red"
        detail_txt = 'Allez dans Réglages pour associer un nouveau téléphone.'

    _paired_status_label = Gtk.Label(label=status_txt)
    _paired_status_label.get_style_context().add_class("card-value")
    _paired_status_label.get_style_context().add_class(status_cls)
    _paired_status_label.set_halign(Gtk.Align.START)
    card.pack_start(_paired_status_label, False, False, 0)

    _paired_detail_label = Gtk.Label(label=detail_txt)
    _paired_detail_label.get_style_context().add_class("section-subtitle")
    _paired_detail_label.set_halign(Gtk.Align.START)
    _paired_detail_label.set_line_wrap(True)
    card.pack_start(_paired_detail_label, False, False, 0)

    page.pack_start(card, False, False, 0)

    scroll.add(page)
    return scroll
