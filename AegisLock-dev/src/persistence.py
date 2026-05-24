"""
AegisLock — persistence.py
Sauvegarde et restauration de l'appareil parraine (mono-appareil).

Le fichier est stocke dans le repertoire de configuration utilisateur
(XDG_CONFIG_HOME, ~/.config par defaut sous Linux) en mode 0600 pour
limiter la lecture aux autres processus du meme utilisateur.

Une migration ponctuelle est effectuee depuis l'ancien emplacement
(./paired_device.json) si le fichier y existe encore.
"""
import json
import os

_FILENAME = "paired_device.json"


def _log(msg: str) -> None:
    print(f"[PERSIST] {msg}")


def _config_dir() -> str:
    """Repertoire de config utilisateur : $XDG_CONFIG_HOME/aegislock ou ~/.config/aegislock."""
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(
        os.path.expanduser("~"), ".config"
    )
    return os.path.join(base, "aegislock")


def _config_path() -> str:
    return os.path.join(_config_dir(), _FILENAME)


def _legacy_path() -> str:
    """Ancien emplacement (./paired_device.json) — pour migration."""
    return os.path.join(os.getcwd(), _FILENAME)


def _migrate_if_needed() -> None:
    """Deplace ./paired_device.json vers $XDG_CONFIG_HOME/aegislock/ si necessaire."""
    new_path = _config_path()
    if os.path.isfile(new_path):
        return
    legacy = _legacy_path()
    if not os.path.isfile(legacy):
        return
    try:
        os.makedirs(_config_dir(), mode=0o700, exist_ok=True)
        os.replace(legacy, new_path)
        os.chmod(new_path, 0o600)
        _log(f"Migration : {legacy} -> {new_path}")
    except OSError as exc:
        _log(f"Migration impossible ({exc}) — l'app continuera sans appareil parraine")


def save_paired_device(token: str, name: str, address: str = "") -> None:
    """Persiste les informations de l'appareil parraine (chmod 0600)."""
    path = _config_path()
    os.makedirs(_config_dir(), mode=0o700, exist_ok=True)
    data = {"token": token, "name": name, "address": address}
    # Ecriture atomique : tmpfile + rename pour eviter un fichier tronque
    # si l'app est tuee en plein write.
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    _log(f"Appareil sauvegarde : name='{name}' -> {path}")


def load_paired_device() -> dict | None:
    """Charge les informations de l'appareil parraine, ou None si absent/invalide."""
    _migrate_if_needed()
    path = _config_path()
    if not os.path.isfile(path):
        _log(f"Aucun appareil parraine (fichier absent : {path})")
        return None
    try:
        with open(path, "r") as f:
            data = json.load(f)
        _log(f"Appareil charge : name='{data.get('name','')}'")
        return data
    except Exception as exc:
        _log(f"Echec lecture {path} : {exc}")
        return None


def is_token_known(token: str) -> bool:
    """Verifie si le token correspond a l'appareil parraine."""
    if not token:
        return False
    data = load_paired_device()
    known = data is not None and data.get("token") == token
    _log(f"Verification token -> {'connu' if known else 'inconnu'}")
    return known


def clear_paired_device() -> None:
    """Supprime les donnees de l'appareil parraine (de-parrainage)."""
    path = _config_path()
    if os.path.isfile(path):
        os.remove(path)
        _log(f"Appareil parraine supprime : {path}")
    else:
        _log("clear_paired_device() appele mais aucun fichier a supprimer")
