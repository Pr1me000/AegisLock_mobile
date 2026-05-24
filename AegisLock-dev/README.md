# AegisLock

Application desktop **GTK3 / Python** qui verrouille et déverrouille un
ordinateur via la biométrie d'un téléphone Android, par Bluetooth Low Energy.
Objectif : passwordless — le téléphone sert de facteur de présence et
d'authentification biométrique.

![Python](https://img.shields.io/badge/Python-3.13-3776AB?style=flat&logo=python&logoColor=white)
![GTK3](https://img.shields.io/badge/GTK3-4A86CF?style=flat&logo=gnome&logoColor=white)
![BLE](https://img.shields.io/badge/BLE-bleak%20%2F%20bless-0082FC?style=flat&logo=bluetooth&logoColor=white)
![Linux](https://img.shields.io/badge/Linux-supported-FCC624?style=flat&logo=linux&logoColor=black)
![Windows](https://img.shields.io/badge/Windows-WIP-blue?style=flat&logo=windows&logoColor=white)

## Stack technique

| Composant       | Technologie                                  |
|-----------------|----------------------------------------------|
| Langage         | Python 3.13                                  |
| Interface       | GTK 3 (PyGObject) + thème CSS sombre         |
| Scan BLE        | `bleak` (asyncio)                            |
| Serveur GATT    | `bless`                                      |
| Crypto          | `cryptography` (ECDH P-256, HKDF-SHA256, AES-GCM) |
| QR code         | `qrcode` + `Pillow`                          |
| OS supportés    | Linux (Debian/Ubuntu). Windows : en cours    |

## Prérequis (Debian / Ubuntu)

```bash
sudo apt-get install \
  python3 python3-pip python3-gi \
  libgirepository1.0-dev gir1.2-gtk-3.0 \
  bluez
sudo systemctl start bluetooth
```

Le service BlueZ doit tourner, et l'utilisateur doit avoir les permissions
D-Bus pour piloter BlueZ (par défaut OK sur la plupart des distributions
desktop).

## Installation

```bash
pip install -r requirements.txt
```

## Exécution

```bash
make run
# ou
python -m src.main
```

## Architecture

```
            ┌─────────────────────────────────────────┐
            │  Phase 0 : Parrainage (QR + PIN, clair) │
            │   src/gatt/gatt.py                      │
            └────────────────────┬────────────────────┘
                                 │ paired_device.json
                                 ▼
            ┌─────────────────────────────────────────┐
            │  Phase 1 : Échange de clés ECIES        │
            │  ECDH P-256 + HKDF-SHA256 → aes_key     │
            │   src/gatt/ecies_server.py              │
            └────────────────────┬────────────────────┘
                                 │ aes_key en mémoire
                                 ▼
            ┌─────────────────────────────────────────┐
            │  Phase 2 : Commandes lock/unlock        │
            │  Advertisement BLE + AES-256-GCM        │
            │  + anti-replay par compteur monotone    │
            │   src/ble/ble.py                        │
            └─────────────────────────────────────────┘

            Operations OS : src/platform/  (Linux / Windows)
```

Détails complets : `docs/crypto/appairage-et-chiffrement.md` (spec protocole) et
`CLAUDE.md` (architecture du repo).

## Persistance

- `~/.config/aegislock/paired_device.json` (mode `0600`) — appareil parrainé
  (un seul, mono-appareil).
- `qr_code.png` — QR courant, regénéré toutes les 15 secondes pendant le
  parrainage.

## Portage Windows (en cours de spécification)

- Lock : `LockWorkStation` (Win32) — trivial.
- Unlock : nécessite un **Credential Provider** (DLL C++/COM) + service
  Windows. Voir `src/platform/windows/unlock.py` et
  `docs/crypto/chiffrement_windows.md`.
- Décision protocole à trancher : `docs/crypto/protocole-linux-vs-windows.md`.

## Licence

Projet à des fins de démonstration / formation.
