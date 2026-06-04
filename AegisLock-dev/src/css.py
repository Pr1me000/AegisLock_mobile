"""
AegisLock — css.py
"""
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gtk, Gdk

CSS = """
/* ── Base ───────────────────────────────────────────────────────────── */
window, .background {
    background-color: #0b0d14;
    color: #e8eaf6;
}

/* ── Headerbar ──────────────────────────────────────────────────────── */
headerbar {
    background-color: #0f1120;
    border-bottom: 1px solid #1c2035;
    color: #e8eaf6;
    min-height: 52px;
    padding: 0 14px;
}
headerbar .title {
    font-size: 15px;
    font-weight: 700;
    color: #e8eaf6;
    letter-spacing: -0.2px;
}
headerbar .subtitle { color: transparent; }

/* ── Nav pills ──────────────────────────────────────────────────────── */
.nav-pills {
    background-color: #111520;
    border-radius: 10px;
    padding: 3px;
    border: 1px solid #1c2035;
}
.nav-pill {
    background: transparent;
    border: none;
    border-radius: 7px;
    padding: 6px 20px;
    color: #4a5080;
    font-size: 13px;
    font-weight: 500;
    min-width: 90px;
}
.nav-pill:hover {
    background-color: rgba(255,255,255,0.04);
    color: #9aa5d0;
}
.nav-pill-active {
    background-color: rgba(79,126,255,0.12);
    color: #e8eaf6;
    font-weight: 600;
}

/* ── Cards ──────────────────────────────────────────────────────────── */
.card {
    background-color: #111520;
    border-radius: 14px;
    padding: 22px;
    border: 1px solid #1c2035;
}
.card-title {
    font-size: 10px;
    font-weight: 700;
    color: #3a4060;
    letter-spacing: 1.2px;
}
.card-value {
    font-size: 22px;
    font-weight: 700;
    color: #e8eaf6;
    margin-top: 4px;
}
.card-value.green { color: #4caf82; }
.card-value.red   { color: #ef5350; }
.card-value.blue  { color: #4f7eff; }

/* ── Status badge ───────────────────────────────────────────────────── */
.status-badge {
    background-color: rgba(79,126,255,0.1);
    border-radius: 8px;
    padding: 4px 12px;
    border: 1px solid rgba(79,126,255,0.25);
    color: #4f7eff;
    font-size: 12px;
    font-weight: 600;
}
.status-badge.offline {
    background-color: rgba(255,255,255,0.04);
    border-color: #1c2035;
    color: #3a4060;
}
.status-badge.locked {
    background-color: rgba(239,83,80,0.08);
    border-color: rgba(239,83,80,0.2);
    color: #ef5350;
}
.status-badge.unlocked {
    background-color: rgba(76,175,130,0.08);
    border-color: rgba(76,175,130,0.2);
    color: #4caf82;
}

/* ── Section titles ─────────────────────────────────────────────────── */
.section-title {
    font-size: 19px;
    font-weight: 700;
    color: #e8eaf6;
    letter-spacing: -0.3px;
}
.section-subtitle {
    font-size: 13px;
    color: #3a4060;
}

/* ── Entries ────────────────────────────────────────────────────────── */
entry {
    background-color: #111520;
    border: 1px solid #1c2035;
    border-radius: 9px;
    padding: 10px 14px;
    color: #e8eaf6;
    font-size: 14px;
    caret-color: #4f7eff;
}
entry:focus {
    border-color: rgba(79,126,255,0.6);
    box-shadow: 0 0 0 3px rgba(79,126,255,0.12);
}

/* ── Buttons ────────────────────────────────────────────────────────── */
.btn-primary {
    background-color: #4f7eff;
    color: #ffffff;
    border-radius: 9px;
    padding: 10px 26px;
    font-weight: 600;
    font-size: 13px;
    border: none;
}
.btn-primary:hover { background-color: #6090ff; }
.btn-primary:active { background-color: #3a6bef; }

.btn-danger {
    background-color: rgba(239,83,80,0.08);
    color: #ef5350;
    border-radius: 9px;
    padding: 9px 20px;
    font-weight: 600;
    font-size: 13px;
    border: 1px solid rgba(239,83,80,0.2);
}
.btn-danger:hover {
    background-color: rgba(239,83,80,0.15);
    border-color: rgba(239,83,80,0.35);
}

.btn-save {
    background-color: #4f7eff;
    color: #ffffff;
    border-radius: 9px;
    padding: 10px 26px;
    font-weight: 600;
    font-size: 13px;
    border: none;
}
.btn-save:hover { background-color: #6090ff; }

/* ── Wizard / setup ─────────────────────────────────────────────────── */
.login-title {
    font-size: 24px;
    font-weight: 700;
    color: #e8eaf6;
    letter-spacing: -0.3px;
}

/* ── Pairing steps ──────────────────────────────────────────────────── */
.pairing-step {
    font-size: 13px;
    color: #3a4060;
    padding: 8px 16px;
    border-radius: 8px;
    background-color: #111520;
    border: 1px solid #1c2035;
    font-weight: 500;
}
.pairing-step-active {
    font-size: 13px;
    color: #4f7eff;
    padding: 8px 16px;
    border-radius: 8px;
    background-color: rgba(79,126,255,0.08);
    border: 1px solid rgba(79,126,255,0.25);
    font-weight: 700;
}
.pairing-step-done {
    font-size: 13px;
    color: #4caf82;
    padding: 8px 16px;
    border-radius: 8px;
    background-color: rgba(76,175,130,0.07);
    border: 1px solid rgba(76,175,130,0.22);
    font-weight: 600;
}

/* ── QR Code ────────────────────────────────────────────────────────── */
.qr-frame {
    background-color: #ffffff;
    border-radius: 16px;
    padding: 18px;
    border: none;
}
.qr-key-label {
    font-size: 20px;
    font-weight: 700;
    font-family: monospace;
    color: #4f7eff;
    letter-spacing: 6px;
    margin-top: 10px;
}
.qr-timer-label {
    font-size: 12px;
    color: #3a4060;
    margin-top: 2px;
}

/* ── Settings groups ────────────────────────────────────────────────── */
.settings-group {
    background-color: #111520;
    border-radius: 12px;
    padding: 20px;
    border: 1px solid #1c2035;
}
.settings-group-title {
    font-size: 10px;
    font-weight: 700;
    color: #4f7eff;
    letter-spacing: 1.2px;
    margin-bottom: 4px;
}
.settings-row { padding: 9px 0; }
.settings-label {
    font-size: 14px;
    color: #e8eaf6;
    font-weight: 500;
}
.settings-desc {
    font-size: 12px;
    color: #3a4060;
    margin-top: 2px;
}

/* ── Switches & scales ──────────────────────────────────────────────── */
switch {
    background-color: transparent;
    border-radius: 100px;
    border: 1.5px solid #252a45;
    min-width: 42px;
    min-height: 22px;
}
switch:checked {
    background-color: transparent;
    border-color: #4f7eff;
}
switch slider {
    background-color: #4a5080;
    border-radius: 50%;
    min-width: 16px;
    min-height: 16px;
    border: none;
    box-shadow: none;
}
switch:checked slider {
    background-color: #4f7eff;
}
scale trough {
    background-color: #1c2035;
    border-radius: 4px;
    min-height: 4px;
}
scale highlight {
    background-color: #4f7eff;
    border-radius: 4px;
}
scale slider {
    background-color: #e8eaf6;
    border-radius: 50%;
    min-width: 14px;
    min-height: 14px;
}

/* ── Scrollbar ──────────────────────────────────────────────────────── */
scrollbar slider {
    background-color: #252a45;
    border-radius: 10px;
    min-width: 4px;
}
scrollbar trough { background-color: transparent; }

/* ── Separator ──────────────────────────────────────────────────────── */
separator {
    background-color: #1c2035;
    min-height: 1px;
}

/* ── Combobox ───────────────────────────────────────────────────────── */
combobox button {
    background-color: #111520;
    border: 1px solid #1c2035;
    border-radius: 9px;
    padding: 8px 14px;
    color: #e8eaf6;
}
checkbutton { color: #e8eaf6; }

/* ── Event row ──────────────────────────────────────────────────────── */
.event-row {
    padding: 7px 0;
    border-bottom: 1px solid #1c2035;
}
.event-label {
    font-size: 13px;
    color: #9aa5d0;
}
.event-time {
    font-size: 12px;
    color: #3a4060;
}
"""


def build_css():
    provider = Gtk.CssProvider()
    provider.load_from_data(CSS.encode("utf-8"))
    Gtk.StyleContext.add_provider_for_screen(
        Gdk.Screen.get_default(),
        provider,
        Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION,
    )
