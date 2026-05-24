"""
AegisLock — platform/linux.py
Implementations Linux (Debian/Ubuntu) des operations systeme.

- lock_computer   : systemd-logind (loginctl) en priorite, puis fallbacks
                    gnome-screensaver / dm-tool / xdg-screensaver.
- unlock_computer : loginctl unlock-session puis gdbus org.gnome.ScreenSaver
                    et fallbacks anciens screensavers.
- current_session_id : valeur de XDG_SESSION_ID, sert a cibler la session
                       active dans les commandes loginctl.

Si l'environnement durcit polkit, certaines commandes peuvent echouer
silencieusement — verifier `journalctl -b -u polkit`.
"""
from __future__ import annotations

import os
import shutil
import subprocess


def _log(msg: str) -> None:
    print(f"[PLATFORM-LINUX] {msg}")


def current_session_id() -> str | None:
    return os.environ.get("XDG_SESSION_ID")


def lock_computer() -> bool:
    commands: list[list[str]] = []

    if shutil.which("loginctl"):
        sid = current_session_id()
        if sid:
            commands.append(["loginctl", "lock-session", sid])
        commands.append(["loginctl", "lock-session"])

    if shutil.which("gnome-screensaver-command"):
        commands.append(["gnome-screensaver-command", "-l"])
    if shutil.which("dm-tool"):
        commands.append(["dm-tool", "lock"])
    if shutil.which("xdg-screensaver"):
        commands.append(["xdg-screensaver", "lock"])

    for cmd in commands:
        try:
            subprocess.run(
                cmd, check=True,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            _log(f"Session verrouillee via: {' '.join(cmd)}")
            return True
        except Exception:
            continue

    _log("Aucune commande de verrouillage n'a fonctionne.")
    return False


def unlock_computer() -> bool:
    commands: list[list[str]] = []

    if shutil.which("loginctl"):
        sid = current_session_id()
        if sid:
            commands.append(["loginctl", "unlock-session", sid])
        commands.append(["loginctl", "unlock-session"])

    if shutil.which("gdbus"):
        commands.append([
            "gdbus", "call", "--session",
            "--dest", "org.gnome.ScreenSaver",
            "--object-path", "/org/gnome/ScreenSaver",
            "--method", "org.gnome.ScreenSaver.SetActive", "false",
        ])

    if shutil.which("gnome-screensaver-command"):
        commands.append(["gnome-screensaver-command", "-d"])
    if shutil.which("xscreensaver-command"):
        commands.append(["xscreensaver-command", "-deactivate"])

    for cmd in commands:
        try:
            subprocess.run(
                cmd, check=True,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            _log(f"Session deverrouillee via: {' '.join(cmd)}")
            return True
        except Exception as exc:
            _log(f"Echec '{' '.join(cmd)}' : {exc}")
            continue

    _log("Aucune commande de deverrouillage n'a fonctionne.")
    return False
