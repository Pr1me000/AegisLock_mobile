"""
AegisLock — app.py
Etat global de l'application (types, donnees partagees).
"""
from dataclasses import dataclass
from enum import Enum, auto


# ── Types ──────────────────────────────────────────────────────────

@dataclass
class Device:
    name: str = ""
    dev_type: str = ""
    address: str = ""
    locked: bool = False


class PairingState(Enum):
    IDLE = auto()
    QR_DISPLAYED = auto()   # QR code affiche, en attente du scan telephone
    SCANNING = auto()       # Scan BLE en cours, ecoute du telephone
    PAIRING = auto()        # Parrainage en cours (secret valide)
    DONE = auto()           # Parrainage termine


@dataclass
class AppSettings:
    auto_lock: bool = True
    lock_delay_sec: int = 30
    notify_on_lock: bool = True
    notify_on_unlock: bool = True
    biometric_required: bool = True
    rssi_threshold: int = -70
    start_on_boot: bool = False


# ── Etat global ────────────────────────────────────────────────────

settings = AppSettings()
pairing_state = PairingState.IDLE
paired_phone: Device | None = None  # Telephone parraine

# Widgets partages (remplis au build)
widgets: dict = {}
