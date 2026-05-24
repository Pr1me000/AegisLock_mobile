#!/usr/bin/env python3
"""
AegisLock — main.py
Point d'entrée de l'application GTK3.

Lancement :
    python -m src.main
  OU
    python src/main.py      (si le sys.path est ajusté)
"""
import sys
import os

if __name__ == "__main__":
    _here = os.path.dirname(os.path.abspath(__file__))
    sys.path.insert(0, os.path.dirname(_here))

import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

from src import app
from src.css import build_css
from src.assets import pixbuf_from_png
from src.ui.setup import build_setup_page, restore_paired_device
from src.ui.settings import build_settings_page
from src.ui.sidebar import build_dashboard_page
from src.ble.ble import ble_cleanup
from src.gatt.gatt import gatt_stop_auth
from src.gatt.ecies_server import ecies_stop


# ── Navigation ─────────────────────────────────────────────────────

def switch_page(name: str):
    stack: Gtk.Stack = app.widgets.get("stack")
    if stack:
        stack.set_visible_child_name(name)


def _set_active_nav(page: str):
    for key, btn in [
        ("dashboard", app.widgets.get("nav_btn_dashboard")),
        ("settings",  app.widgets.get("nav_btn_settings")),
    ]:
        if btn:
            ctx = btn.get_style_context()
            if key == page:
                ctx.add_class("nav-pill-active")
            else:
                ctx.remove_class("nav-pill-active")


def _nav_dashboard(_btn=None):
    from src.ui.setup import stop_setup
    from src.ui.sidebar import refresh_dashboard
    stop_setup()
    refresh_dashboard()
    switch_page("dashboard")
    _set_active_nav("dashboard")


def _nav_settings(_btn=None):
    from src.ui.setup import stop_setup
    from src.ui.settings import refresh_settings
    stop_setup()
    refresh_settings()
    switch_page("settings")
    _set_active_nav("settings")


# ── Activation ─────────────────────────────────────────────────────

def on_activate(gtk_app: Gtk.Application):
    build_css()

    win = Gtk.ApplicationWindow(application=gtk_app)
    win.set_title("AegisLock")
    win.set_default_size(1000, 680)
    win.set_position(Gtk.WindowPosition.CENTER)
    app.widgets["window"] = win
    app.widgets["switch_page"] = switch_page
    app.widgets["set_active_nav"] = _set_active_nav

    # Icône fenêtre
    icon_pb = pixbuf_from_png(64, 64)
    if icon_pb:
        win.set_icon(icon_pb)

    # ── Headerbar
    header = Gtk.HeaderBar()
    header.set_title("AegisLock")
    header.set_show_close_button(True)
    win.set_titlebar(header)

    # Pills de navigation (cachées pendant le wizard)
    nav_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=1)
    nav_box.get_style_context().add_class("nav-pills")

    btn_home = Gtk.Button(label="Dashboard")
    btn_home.get_style_context().add_class("nav-pill")
    btn_home.connect("clicked", _nav_dashboard)

    btn_settings = Gtk.Button(label="Réglages")
    btn_settings.get_style_context().add_class("nav-pill")
    btn_settings.connect("clicked", _nav_settings)

    nav_box.pack_start(btn_home, False, False, 0)
    nav_box.pack_start(btn_settings, False, False, 0)
    header.pack_end(nav_box)

    app.widgets["nav_bar"]          = nav_box
    app.widgets["nav_btn_dashboard"] = btn_home
    app.widgets["nav_btn_settings"]  = btn_settings

    # ── Stack (pleine fenêtre, pas de sidebar)
    stack = Gtk.Stack()
    stack.set_transition_type(Gtk.StackTransitionType.CROSSFADE)
    stack.set_transition_duration(180)
    app.widgets["stack"] = stack

    stack.add_named(build_dashboard_page(), "dashboard")
    stack.add_named(build_setup_page(),     "setup")
    stack.add_named(build_settings_page(),  "settings")

    win.add(stack)
    win.show_all()

    # Navigation masquée par défaut (affichée par le wizard ou restore)
    nav_box.hide()

    # Appareil déjà parrainé → dashboard direct ; sinon → wizard
    if restore_paired_device():
        nav_box.show()
        _set_active_nav("dashboard")
        switch_page("dashboard")
    else:
        switch_page("setup")


# ── Main ───────────────────────────────────────────────────────────

def main():
    gtk_app = Gtk.Application(application_id="com.aegislock.app")
    gtk_app.connect("activate", lambda a: on_activate(a))

    try:
        status = gtk_app.run(sys.argv)
    finally:
        gatt_stop_auth()
        ecies_stop()
        ble_cleanup()

    return status


if __name__ == "__main__":
    sys.exit(main())
