"""
AegisLock — assets.py
Chargement du logo PNG.
"""
import os

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("GdkPixbuf", "2.0")
from gi.repository import GdkPixbuf

LOGO_PNG_PATH = os.path.join(
    os.path.dirname(os.path.abspath(__file__)),
    "logo", "logo.png",
)


def pixbuf_from_png(w: int, h: int) -> GdkPixbuf.Pixbuf | None:
    """Charge logo.png et le redimensionne a (w, h)."""
    if not os.path.isfile(LOGO_PNG_PATH):
        return None
    try:
        pb = GdkPixbuf.Pixbuf.new_from_file(LOGO_PNG_PATH)
        return pb.scale_simple(w, h, GdkPixbuf.InterpType.BILINEAR)
    except Exception:
        return None
