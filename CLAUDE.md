# CLAUDE.md — AegisLock mobile

> Lis ce fichier en premier. Il te donne 80 % de ce qu'il faut savoir en 5 minutes.

---

## 1. Qu'est-ce que ce projet ?

Application Android (Flutter) qui **verrouille et déverrouille un PC à distance** via Bluetooth Low Energy. Le téléphone émet des commandes chiffrées (AES-256-GCM) ; le daemon desktop les intercepte et exécute le lock/unlock.

Trois codebases dans l'écosystème AegisLock :
- **Ce repo** (mobile) — Flutter + Android natif (Kotlin)
- **Desktop** (`/home/prime/desktop/AegisLock`) — PySide6 Linux + Credential Provider C++ Windows
- **Site web** — repo séparé

Stade : Android opérationnel (lock/unlock chiffrés bout-en-bout, widget 1×2, auto-lock BLE par RSSI, biométrie). Transport BLE **Windows** câblé côté mobile (enrôlement pubKey ECDSA après le PIN + unlock challenge-response `…0fe9/…0fea/…0feb/…0fec`) — cf. `DESKTOP_INTERACTIONS.md` §Windows ; non testable bout-en-bout tant que le service Windows *live* n'existe pas côté desktop.

---

## 2. Par où commencer selon ta tâche

| Ta tâche | Lis dans cet ordre |
|---|---|
| **Comprendre le projet globalement** | Ce fichier → `docs/architecture.md` |
| **Modifier l'UI / le design** | `DESIGN.md` → `lib/screens/` concerné |
| **Toucher au crypto ou au protocole BLE** | `DESKTOP_INTERACTIONS.md` → `android/.../EciesBleClient.kt` |
| **Travailler sur le service fond / widget** | `docs/architecture.md` §4 → `android/.../LockForegroundService.kt` |
| **Débugger un crash / une anomalie BLE** | `docs/runbook.md` |
| **Comprendre le protocole côté desktop** | `/home/prime/desktop/AegisLock/docs/architecture.md` |

---

## 3. Règles dures

- **Ne jamais modifier `EciesBleClient.kt`** sans raison crypto explicite — implémentation ECIES auditée (Phase 1 + construction du paquet AES-GCM).
- **Ne jamais changer le format `manufacturer_data`** (`counter(4 BE) || ciphertext || tag(16)`) sans synchroniser simultanément avec le repo desktop. Tout décalage casse le déchiffrement silencieusement.
- **Protocole v2 (psk).** La `psk` lue dans le QR ne doit **jamais** être envoyée en BLE ni loguée. Elle vit dans `PskStore.kt` (chiffrée Keystore). Vecteurs de test : `docs/crypto/cryptographie-mobile.md` §10.5 du repo desktop.
- **Les UUIDs BLE sont en dur et partagés** avec le desktop (`bf27730d-…0fe7`, `…0fe8`, `…0fe1`). Un changement casse l'appairage de tous les utilisateurs en prod.
- **Les MethodChannels sont des contrats.** Les noms de channel (`aegislock/ecies`, `aegislock/background`) et les noms de méthodes sont partagés Dart ↔ Kotlin. Modifier un côté sans l'autre provoque un crash à l'exécution.
- **`LockForegroundService` tourne sans Flutter engine.** N'y ajoute jamais de dépendance vers du code Dart/Flutter — il doit fonctionner quand l'app est tuée.
- **Spec avant code sur la crypto.** Toute évolution du protocole BLE → mettre à jour `DESKTOP_INTERACTIONS.md` et le repo desktop avant d'implémenter.

---

## 4. Build & lancer

```bash
# Analyser le code (aucune erreur acceptée)
flutter analyze

# Lancer les tests
flutter test

# Lancer sur device connecté en debug
flutter run

# Build APK release
flutter build apk --release
```

Prérequis : device Android 8.0+ (API 26+), Bluetooth BLE actif, desktop AegisLock tournant avec un appareil parrainé. Détails et pièges dans `docs/runbook.md`.

---

## 5. Conventions

- **Langue** : UI et commentaires en **français** ; noms de variables/fonctions en **anglais** (`camelCase` Dart, `camelCase` Kotlin).
- **Couleurs** : utiliser les constantes `_accent`, `_bg`, `_card`, `_border` définies dans chaque fichier screen — ne jamais hardcoder une couleur dans un widget. Valeurs de référence dans `DESIGN.md`.
- **`withOpacity()`** est déprécié — utiliser `.withValues(alpha: x)` dans le nouveau code.
- **Commentaires** : seulement quand le *pourquoi* n'est pas évident depuis le code. Pas de blocs multi-lignes.
