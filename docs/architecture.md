# Architecture — AegisLock mobile

> Référence vivante de l'organisation du code. Si tu modifies le code de façon structurelle, mets ce fichier à jour.

---

## 1. Vue d'ensemble en 4 couches

```
┌─────────────────────────────────────────────────────────────────┐
│  COUCHE UI (Flutter / Dart)                                      │
│  lib/main.dart · lib/screens/*.dart · lib/hint_arrow.dart        │
│                                                                  │
│  Thread : Flutter main isolate                                   │
└──────────────────────────┬──────────────────────────────────────┘
                           │ MethodChannel (appels asynchrones)
┌──────────────────────────▼──────────────────────────────────────┐
│  COUCHE BRIDGE (Kotlin — MainActivity)                           │
│  android/.../MainActivity.kt                                     │
│  ├── channel "aegislock/ecies"       → EciesBleClient            │
│  └── channel "aegislock/background" → LockForegroundService      │
│                                                                  │
│  Thread : Kotlin main thread (callbacks MethodChannel)           │
│         + executor single-thread (opérations GATT bloquantes)   │
└──────────────────────────┬──────────────────────────────────────┘
                           │
        ┌──────────────────┴──────────────────┐
        │                                     │
┌───────▼──────────────────┐   ┌──────────────▼──────────────────┐
│  CRYPTO / GATT CLIENT    │   │  SERVICE BLE FOND               │
│  EciesBleClient.kt       │   │  LockForegroundService.kt        │
│  Phase 1 : ECDH P-256    │   │  Scan RSSI + auto-lock           │
│  Phase 2 : AES-256-GCM   │   │  BootReceiver.kt (redémarrage)   │
│                          │   │  LockWidgetProvider.kt (widget)  │
└──────────────────────────┘   └─────────────────────────────────┘
                           │
┌──────────────────────────▼──────────────────────────────────────┐
│  COUCHE ANDROID OS                                               │
│  BluetoothLeAdvertiser · BluetoothLeScanner · BluetoothGatt      │
│  BiometricPrompt · SharedPreferences · NotificationManager       │
└─────────────────────────────────────────────────────────────────┘
```

---

## 2. Carte des modules

### Flutter / Dart (`lib/`)

| Module | Rôle | Importe |
|---|---|---|
| `main.dart` | Bootstrap app, `PageView` 2 onglets (Dashboard + Config), auto-restart service fond | `dashboard`, `settings`, `background_lock_service`, `onboarding` |
| `screens/dashboard.dart` | Boutons Verrouiller / Déverrouiller, historique des commandes, état vide si non appairé | `security_service` |
| `screens/settings.dart` | Nom d'affichage, mode payload, auto-lock (threshold RSSI, auto-unlock), gestion batterie | `background_lock_service`, `pairing` |
| `screens/pairing.dart` | Scan QR code (Phase 0 + Phase 1) | — |
| `screens/devices.dart` | Sonar — scan BLE pour trouver le PC cible | — |
| `screens/onboarding.dart` | Wizard premier lancement (3 étapes) | — |
| `security_service.dart` | Wrapper Dart → MethodChannel `aegislock/ecies`. Retourne les bytes `manufacturer_data` prêts à advertiser | — |
| `background_lock_service.dart` | Wrapper Dart → MethodChannel `aegislock/background`. Démarrage/arrêt du service Kotlin | — |
| `auth_grace.dart` | Biométrie (BiometricPrompt Android) + grace period (pas de re-prompt si déverrouillé récemment) | — |
| `hint_arrow.dart` | Widget flèche animée pour guider vers l'onglet Config au premier lancement | — |

### Android natif (`android/app/src/main/kotlin/…`)

| Module | Rôle | Ne pas toucher si… |
|---|---|---|
| `MainActivity.kt` | Point d'entrée Android + handlers des 2 MethodChannels. Pause/resume le scan fond avant/après GATT | — |
| `EciesBleClient.kt` | **Phase 1** : client GATT ECDH P-256 → dérive `aes_key` 32 B. **Phase 2** : construit `counter(4) || AES-256-GCM(cmd)` | **Sans raison crypto explicite** |
| `LockForegroundService.kt` | Service fond persistant. Scan BLE RSSI, détection absence → lock auto. Gère `ACTION_LOCK_NOW`, `ACTION_UNLOCK_NOW` | Tourne sans Flutter engine — pas de dépendance Dart |
| `LockWidgetProvider.kt` | Widget home screen 1×2 (Verrouiller + Déverrouiller). Wires les `PendingIntent` vers le service | — |
| `BootReceiver.kt` | `BroadcastReceiver` `BOOT_COMPLETED` — redémarre le service si activé en prefs | — |

---

## 3. Flux runtime — envoyer une commande manuelle

```
[Utilisateur tape "Verrouiller" dans DashboardPage]
          │
          ▼
dashboard.dart : _sendCommand('lock')
          │
          ▼ await
SecurityService.buildEncryptedManufacturerData(address, identifier, 'lock')
          │  MethodChannel 'aegislock/ecies'
          ▼
MainActivity.kt : eciesChannel handler
          │  pause scan fond (LockForegroundService.pauseScanForGatt)
          │  executor.execute { ... }
          ▼
EciesBleClient.buildEncryptedManufacturerData(address, identifier, 'lock')
          ├── GATT connect → desktop (phase 1 si pas de session)
          │     Write char 0fe1 : TAG(32) || PK_phone(65)   (TAG = HMAC(psk, …), v2)
          │     ← Notify char 0fe1 : PK_dev(65)
          │     ECDH P-256 + HKDF-SHA256 → aes_key(32)
          │
          └── AES-256-GCM encrypt('lock', nonce=counter||00*8)
              returns: counter(4 BE) || ciphertext || tag(16)
          │
          ▼  resume scan fond (délai 1500 ms)
          ▼  result.success(bytes)
          │
          ▼ Uint8List retourné à Dart
dashboard.dart : _peripheral.start(advertiseData: mfrData=bytes, serviceUuid=0fe7)
          │  BLE advertisement non-connectable, 500 ms, LOW_LATENCY
          ▼
[Desktop reçoit l'advertisement, déchiffre, exécute loginctl lock-session]
```

---

## 4. Flux runtime — auto-lock en fond

```
[Service démarré par settings.dart via BackgroundLockService.start()]
          │
          ▼
LockForegroundService.onStartCommand()
          ├── lit target_address + pairing_identifier depuis SharedPreferences
          ├── startBleScan() — filtre sur UUID service 0fe7
          ├── watchdog toutes les 4 min (relance scan si mort)
          └── absenceChecker toutes les 3 s

[BLE scan]
  onScanResult() → handleRssi(rssi)
          ├── rssi >= threshold  → device en range, lockSent = false
          └── rssi < threshold   → scheduleCommand("lock")

[Absence > 8 s sans signal]
  checkAbsence() → sendCommand("lock")
          │
          ▼
  EciesBleClient.buildEncryptedManufacturerData(...)
          │
          ▼
  advertise() → BluetoothLeAdvertiser (legacy ou extended selon API)
```

---

## 5. Threading — qui tourne où

| Thread | Code | Règle |
|---|---|---|
| **Flutter main isolate** | Tout `lib/`, y compris les callbacks MethodChannel côté Dart | Pas d'opération bloquante. Les appels MethodChannel sont `async/await`. |
| **Kotlin main thread** | Handlers MethodChannel dans `MainActivity`, `mainHandler` du service fond | Jamais de GATT ou de scan bloquant directement. |
| **`MainActivity.executor`** (1 thread) | `EciesBleClient.buildEncryptedManufacturerData()` — connexion GATT, ECDH, AES | Résultat renvoyé à Dart via `runOnUiThread { result.success(bytes) }`. |
| **`LockForegroundService.executor`** (1 thread) | Construction du payload + advertising en fond | Résultats remontés via `mainHandler.post { ... }`. |

> **Point clé** : le scan BLE fond doit être **pausé** avant toute connexion GATT, et **repris après** (délai 1200–1500 ms minimum). `MainActivity` gère cela via `LockForegroundService.pauseScanForGatt()` / `resumeScanAfterGatt()`. Oublier cette pause cause des échecs GATT intermittents sur appareils mono-radio.

---

## 6. UUIDs BLE (en dur, partagés avec le desktop)

| UUID | Usage |
|---|---|
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe7` | Service runtime Phase 2 (advertisements) + service Phase 0 |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe8` | Service GATT Phase 1 (ECIES) |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe1` | Caractéristique GATT Phase 1 (Write + Notify) |

Tout changement d'UUID **casse l'appairage existant** et doit être synchronisé avec le repo desktop dans le même commit.

---

## 7. Persistance (SharedPreferences)

| Clé | Type | Contenu |
|---|---|---|
| `target_device_id` | String | Adresse MAC BLE du PC cible |
| `target_device_name` | String | Nom affiché du PC |
| `pairing_identifier` | String | Identifiant d'appairage (ex. `AegisLock-hostname`) |
| `pairing_secret` | String | PIN legacy v1 (plus écrit en v2, effacé à la réinitialisation) |
| `protocol_version` | int | `2` après un appairage v2 (psk dans `PskStore`) |
| `display_name` | String | Nom de ce téléphone (affiché dans les advertisements) |
| `desktop_payload_mode` | String | `'id_pin'` ou `'token'` |
| `auto_lock_enabled` | Bool | Auto-lock BLE activé |
| `auto_lock_threshold` | Int | Seuil RSSI en dBm (défaut −65) |
| `auto_unlock_enabled` | Bool | Auto-unlock sur déverrouillage du téléphone |
| `lock_events` | String (JSON) | Historique des 10 dernières actions lock/unlock |
| `onboarding_done` | Bool | Wizard d'onboarding complété |

---

## 8. Widget home screen (1×2)

Le widget est géré entièrement côté Kotlin, sans Flutter engine :

- `LockWidgetProvider.kt` — `AppWidgetProvider`, câble les `PendingIntent` Lock et Unlock
- `android/.../res/layout/widget_lock.xml` — layout vertical 2 boutons
- `android/.../res/xml/appwidget_info.xml` — taille : 1×2, `minHeight=110dp`, fond transparent
- `android/.../res/drawable/widget_btn_lock.xml` — fond bleu semi-transparent
- `android/.../res/drawable/widget_btn_unlock.xml` — fond vert semi-transparent

Les actions `ACTION_LOCK_NOW` et `ACTION_UNLOCK_NOW` déclenchent `LockForegroundService` qui relit les credentials depuis les SharedPreferences du service (`BG_PREFS = "aegislock_bg"`), sans passer par Flutter.
