"""
AegisLock — css.py
Thème sombre premium.
"""
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk, Gdk

CSS = """
/* ── Base ──────────────────────────────────────────────────────── */
window, .background {
    background-color: #0c0c16;
    color: #e2e2ff;
}

/* ── Headerbar ──────────────────────────────────────────────────── */
headerbar {
    background-color: #0c0c16;
    border-bottom: 1px solid #1c1c30;
    color: #e2e2ff;
    min-height: 50px;
    padding: 0 10px;
    box-shadow: 0 1px 0 rgba(255,255,255,0.03);
}
headerbar .title {
    font-size: 15px;
    font-weight: 700;
    color: #e2e2ff;
    letter-spacing: 0.2px;
}
headerbar .subtitle { color: transparent; }

/* ── Nav pills (headerbar) ──────────────────────────────────────── */
.nav-pills {
    background-color: #13131f;
    border-radius: 10px;
    padding: 3px;
    border: 1px solid #1c1c30;
}
.nav-pill {
    background: transparent;
    border: none;
    border-radius: 7px;
    padding: 6px 18px;
    color: #55557a;
    font-size: 13px;
    font-weight: 500;
    min-width: 90px;
}
.nav-pill:hover {
    background-color: rgba(255,255,255,0.05);
    color: #c0c0e8;
}
.nav-pill-active {
    background-color: #1e1e38;
    color: #e2e2ff;
    font-weight: 600;
}

/* ── Cards ──────────────────────────────────────────────────────── */
.card {
    background-color: #13131f;
    border-radius: 16px;
    padding: 24px;
    border: 1px solid #1c1c30;
    box-shadow: 0 4px 32px rgba(0,0,0,0.45);
}
.card-title {
    font-size: 11px;
    font-weight: 700;
    color: #55557a;
    letter-spacing: 1px;
}
.card-value {
    font-size: 26px;
    font-weight: 700;
    color: #e2e2ff;
    margin-top: 6px;
}
.card-value.green { color: #10b981; }
.card-value.red   { color: #ef4444; }

/* ── Section titles ─────────────────────────────────────────────── */
.section-title {
    font-size: 20px;
    font-weight: 700;
    color: #e2e2ff;
    letter-spacing: -0.2px;
}
.section-subtitle {
    font-size: 13px;
    color: #55557a;
}

/* ── Entries ────────────────────────────────────────────────────── */
entry {
    background-color: #13131f;
    border: 1px solid #1c1c30;
    border-radius: 9px;
    padding: 10px 14px;
    color: #e2e2ff;
    font-size: 14px;
    caret-color: #7c3aed;
    box-shadow: inset 0 1px 3px rgba(0,0,0,0.3);
}
entry:focus {
    border-color: #7c3aed;
    box-shadow: 0 0 0 3px rgba(124,58,237,0.18), inset 0 1px 3px rgba(0,0,0,0.3);
}

/* ── Buttons ────────────────────────────────────────────────────── */
.btn-primary {
    background: linear-gradient(145deg, #7c3aed, #6025c0);
    color: #ffffff;
    border-radius: 9px;
    padding: 11px 28px;
    font-weight: 700;
    font-size: 14px;
    border: none;
    box-shadow: 0 4px 16px rgba(124,58,237,0.4);
}
.btn-primary:hover {
    background: linear-gradient(145deg, #8b4ffc, #7c3aed);
}
.btn-primary:active {
    background: linear-gradient(145deg, #6025c0, #4e1ea0);
    box-shadow: 0 2px 8px rgba(124,58,237,0.3);
}
.btn-danger {
    background-color: rgba(239,68,68,0.1);
    color: #ef4444;
    border-radius: 9px;
    padding: 9px 20px;
    font-weight: 600;
    font-size: 13px;
    border: 1px solid rgba(239,68,68,0.22);
}
.btn-danger:hover {
    background-color: rgba(239,68,68,0.18);
    border-color: rgba(239,68,68,0.38);
}
.btn-save {
    background: linear-gradient(145deg, #10b981, #059669);
    color: #ffffff;
    border-radius: 9px;
    padding: 10px 28px;
    font-weight: 700;
    font-size: 14px;
    border: none;
    box-shadow: 0 4px 14px rgba(16,185,129,0.3);
}
.btn-save:hover {
    background: linear-gradient(145deg, #34d399, #10b981);
}

/* ── Wizard / setup ─────────────────────────────────────────────── */
.login-title {
    font-size: 26px;
    font-weight: 700;
    color: #e2e2ff;
    letter-spacing: -0.3px;
}

/* ── Pairing steps ──────────────────────────────────────────────── */
.pairing-step {
    font-size: 13px;
    color: #55557a;
    padding: 8px 16px;
    border-radius: 8px;
    background-color: #13131f;
    border: 1px solid #1c1c30;
    font-weight: 500;
}
.pairing-step-active {
    font-size: 13px;
    color: #a78bfa;
    padding: 8px 16px;
    border-radius: 8px;
    background-color: rgba(124,58,237,0.1);
    border: 1px solid rgba(124,58,237,0.28);
    font-weight: 700;
}
.pairing-step-done {
    font-size: 13px;
    color: #10b981;
    padding: 8px 16px;
    border-radius: 8px;
    background-color: rgba(16,185,129,0.08);
    border: 1px solid rgba(16,185,129,0.25);
    font-weight: 600;
}

/* ── QR Code ────────────────────────────────────────────────────── */
.qr-frame {
    background-color: #ffffff;
    border-radius: 20px;
    padding: 20px;
    border: none;
    box-shadow: 0 12px 48px rgba(0,0,0,0.6);
}
.qr-key-label {
    font-size: 22px;
    font-weight: 700;
    font-family: monospace;
    color: #a78bfa;
    letter-spacing: 7px;
    margin-top: 12px;
}
.qr-timer-label {
    font-size: 12px;
    color: #55557a;
    margin-top: 2px;
}

/* ── Settings groups ────────────────────────────────────────────── */
.settings-group {
    background-color: #13131f;
    border-radius: 14px;
    padding: 22px;
    border: 1px solid #1c1c30;
    box-shadow: 0 2px 16px rgba(0,0,0,0.25);
}
.settings-group-title {
    font-size: 11px;
    font-weight: 700;
    color: #7c3aed;
    letter-spacing: 1px;
    margin-bottom: 6px;
}
.settings-row { padding: 10px 0; }
.settings-label {
    font-size: 14px;
    color: #e2e2ff;
    font-weight: 500;
}
.settings-desc {
    font-size: 12px;
    color: #55557a;
    margin-top: 2px;
}

/* ── Switches & scales ──────────────────────────────────────────── */
switch {
    background-color: #1c1c30;
    border-radius: 14px;
    border: 1px solid #252545;
}
switch:checked { background-color: #7c3aed; border-color: #7c3aed; }
scale trough {
    background-color: #1c1c30;
    border-radius: 4px;
    min-height: 5px;
}
scale highlight {
    background-color: #7c3aed;
    border-radius: 4px;
}
scale slider {
    background-color: #e2e2ff;
    border-radius: 50%;
    min-width: 14px;
    min-height: 14px;
    box-shadow: 0 2px 6px rgba(0,0,0,0.4);
}

/* ── Scrollbar ──────────────────────────────────────────────────── */
scrollbar slider {
    background-color: #252545;
    border-radius: 10px;
    min-width: 5px;
}
scrollbar trough { background-color: transparent; }

/* ── Separator ──────────────────────────────────────────────────── */
separator {
    background-color: #1c1c30;
    min-height: 1px;
}

/* ── Combobox ───────────────────────────────────────────────────── */
combobox button {
    background-color: #13131f;
    border: 1px solid #1c1c30;
    border-radius: 9px;
    padding: 8px 14px;
    color: #e2e2ff;
}
checkbutton { color: #e2e2ff; }
"""


def build_css():
    provider = Gtk.CssProvider()
    provider.load_from_data(CSS.encode("utf-8"))
    Gtk.StyleContext.add_provider_for_screen(
        Gdk.Screen.get_default(),
        provider,
        Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION,
    )
