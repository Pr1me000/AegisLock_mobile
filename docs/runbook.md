# Runbook — AegisLock mobile

Comment build, lancer, et débugger. Pièges connus avec symptômes et fixes.

---

## 1. Démarrage rapide

### Prérequis

- Flutter SDK installé et dans le PATH (`flutter --version`)
- Device Android 8.0+ (API 26+) connecté en USB avec le débogage USB activé
- Bluetooth BLE actif sur le téléphone
- Desktop AegisLock tournant sur le PC cible avec un appairage existant

### Commandes

```bash
# Analyser le code — aucune erreur acceptée avant de commit
flutter analyze

# Lancer les tests
flutter test

# Lancer en debug sur device (logs dans le terminal)
flutter run

# Build APK debug
flutter build apk --debug

# Build APK release (signé, ~30 % plus petit)
flutter build apk --release

# Logs Android natifs (Kotlin) en temps réel
adb logcat -s "AegisECIES" "AegisLockBg" "AegisBoot"
```

---

## 2. Premier lancement

1. App démarre → `onboarding_done` absent → wizard d'onboarding affiché.
2. L'utilisateur suit les étapes : permission Bluetooth, permission caméra.
3. Onglet **Config → Sonar** : scan BLE → sélection du PC cible (adresse MAC sauvée dans `target_device_id`).
4. Onglet **Config** → scan QR code du desktop → Phase 0 (PIN) puis Phase 1 (ECIES) → `pairing_identifier` sauvé.
5. Dashboard : boutons Verrouiller / Déverrouiller actifs (fond bleu/vert).

Lancements suivants : restore automatique, dashboard direct si appairé.

---

## 3. Pièges connus

### 3.1 "Bluetooth occupé — réessayez" au moment d'envoyer une commande

**Symptôme** : `_friendlyError()` retourne "Bluetooth occupé", commande échouée.

**Causes** :
- Le service fond (`LockForegroundService`) était en train de scanner ou d'advertiser au moment de la commande manuelle.
- Sur les appareils mono-radio, advertising et scan ne peuvent pas coexister.

**Fix** : `MainActivity` pause le scan avant le GATT (`pauseScanForGatt`) et le reprend après 1 500 ms. Si ça persiste, vérifier que `LockForegroundService.cancelPendingScanRestart()` est bien appelé avant `pauseScanForGatt` dans `MainActivity.kt`.

---

### 3.2 Phase 1 GATT échoue ("characteristic not found" ou timeout)

**Symptôme** : snack "Appairage expiré — réappairez dans Config."

**Causes possibles** :
- Le daemon desktop a été redémarré → la session ECIES a expiré. Solution : scanner à nouveau le QR code dans Config.
- Le PC est hors de portée BLE au moment de la connexion GATT.
- Le scan fond était encore actif lors de la tentative GATT (voir §3.1).

**Debug** : `adb logcat -s "AegisECIES"` — chercher `GATT connect`, `onCharacteristicChanged`, `latch await timed out`.

---

### 3.3 Auto-lock ne se déclenche pas quand on s'éloigne du PC

**Symptôme** : le PC ne se verrouille pas quand on quitte la pièce.

**Causes** :
- L'optimisation batterie Android tue le service fond. Fix : Config → désactiver l'optimisation batterie pour AegisLock (`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`).
- Le threshold RSSI est trop bas (−90 dBm) — ajuster dans Config (slider).
- `RECEIVE_BOOT_COMPLETED` refusé par le lanceur : forcer un redémarrage de l'app après le reboot.

**Debug** : `adb logcat -s "AegisLockBg"` — vérifier que le scan tourne (`BLE scan started`) et que les RSSI remontent (`handleRssi`).

---

### 3.4 Widget "Verrouiller" ne fait rien

**Symptôme** : tap sur le widget, rien ne se passe sur le PC.

**Causes** :
- `target_device_id` ou `pairing_identifier` absent des SharedPreferences du service (`aegislock_bg`). Ces prefs sont peuplées quand `LockForegroundService` démarre normalement depuis l'app. Si le service n'a jamais démarré (auto-lock désactivé), le widget tente de relire les prefs mais elles sont vides.
- Desktop éteint ou hors de portée BLE.

**Fix** : activer l'auto-lock au moins une fois dans Config pour peupler les prefs du service, puis le désactiver si non désiré.

---

### 3.5 Permissions manquantes sur Android 12+

**Symptôme** : crash ou exception `SecurityException` au démarrage du scan ou de l'advertising.

**Permissions requises** (Android 12+ / API 31+) :
- `BLUETOOTH_SCAN` (avec `neverForLocation`)
- `BLUETOOTH_CONNECT`
- `BLUETOOTH_ADVERTISE`

Ces permissions sont dans `AndroidManifest.xml`. Si l'utilisateur les refuse au runtime, le scan ne démarre pas silencieusement. Vérifier via `adb logcat -s "AegisLockBg"` : chercher `bluetoothLeScanner null`.

---

### 3.6 "PC ne répond pas" après une commande

**Symptôme** : snack "PC ne répond pas — réessayez", echec du GATT.

**Causes** :
- Le desktop AegisLock n'est pas lancé.
- L'adaptateur BLE du PC est désactivé ou BlueZ arrêté (`sudo systemctl start bluetooth` côté desktop).
- Le téléphone est trop loin du PC (GATT fiable jusqu'à ~5–10 m en intérieur).

---

## 4. Logs utiles

```bash
# Tous les logs ECIES (Phase 1 + construction payload)
adb logcat -s "AegisECIES"

# Logs du service fond (scan, RSSI, lock auto, advertising)
adb logcat -s "AegisLockBg"

# Logs du BootReceiver
adb logcat -s "AegisBoot"

# Flutter + Android en même temps
flutter run  # les logs Flutter et Android s'affichent dans le terminal
```

---

## 5. Rebuild du widget après modification

Le widget utilise des layouts XML Android (`res/layout/widget_lock.xml`). Pour voir les changements :
1. `flutter build apk --debug && adb install -r build/app/outputs/flutter-apk/app-debug.apk`
2. Retirer et rajouter le widget sur l'écran d'accueil (Android met souvent les layouts en cache).
