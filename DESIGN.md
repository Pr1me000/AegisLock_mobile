# AegisLock — Design de l'application mobile

## Vue d'ensemble

AegisLock est une application Android (Flutter) qui permet de verrouiller et déverrouiller un PC à distance via Bluetooth Low Energy (BLE). Le téléphone émet des commandes chiffrées que le daemon desktop intercepte et exécute.

---

## Identité visuelle

### Palette de couleurs

| Token | Hex | Usage |
|-------|-----|-------|
| `_bg` | `#0B0D14` | Fond principal de toutes les pages |
| `_card` | `#111520` | Cartes, bottom nav bar |
| `_border` | `#1C2035` | Bordures de cartes et containers |
| `_accent` | `#4F7EFF` | Couleur primaire (boutons, icônes actives, indicateurs) |
| Success | `#4CAF82` | Événements de déverrouillage dans l'historique |
| Error | `redAccent` | Messages d'erreur |

### Typographie

- Police système Material Design
- Poids utilisés : `w400` (normal), `w500` (medium), `w600` (semibold), `w700` (bold)
- Logo : `"Aegis"` en blanc `w700` + `"Lock"` en `#4F7EFF` `w700`, taille 20, letterspacing -0.5

### Principes de design

- Thème entièrement sombre (pas de mode clair)
- Bords arrondis systématiques (`radius: 10–16`)
- Bordures fines sur tous les containers
- Feedback haptique sur les actions critiques (`mediumImpact` au déclenchement, `lightImpact` au succès)
- Orientation portrait verrouillée

---

## Architecture de navigation

```
App (MaterialApp)
├── OnboardingScreen      ← premier lancement uniquement
└── MainNavigator         ← navigation principale (PageView + bottom nav)
    ├── [0] DashboardPage  (tab "Aegis" — icône shield)
    └── [1] SettingsPage   (tab "Config" — icône tune)
        └── → PairingScreen   (push)
            └── → DevicesScreen (push, "Sonar")
```

**Bottom Navigation Bar** : container de hauteur 58, `borderRadius: 16`, pas de shadow. Onglet actif : fond `accent×0.1` + icône/texte en `accent`. Onglet inactif : icône/texte `white×0.25`. Animation de transition 180 ms.

---

## Écrans

### 1. Onboarding

Premier lancement de l'application.

**Structure** :
- Suite de slides expliquant le fonctionnement de l'app
- Bouton "Terminer" qui sauvegarde `onboarding_done = true` dans SharedPreferences
- Déclenche la navigation vers `MainNavigator`

---

### 2. Dashboard (`DashboardPage`)

Écran principal de contrôle.

**Layout vertical (SafeArea) :**

```
┌─────────────────────────────────┐
│  AegisLock              [Envoi…]│  ← Header
├─────────────────────────────────┤
│  [💻 Nom du PC]       [● dot]   │  ← Device card (card bg, border)
│                                 │
│          ┌─────────┐            │
│          │  🔒     │            │  ← Bouton principal (cercle ø158)
│          │Verrouil.│            │
│          └─────────┘            │
│                                 │
│  ┌─────────────────────────┐    │
│  │ 🔓  Déverrouiller       │    │  ← Bouton secondaire (h50, radius 14)
│  └─────────────────────────┘    │
│                                 │
│  [⚠ Message d'erreur       ×]  │  ← Error chip (conditionnel)
├─────────────────────────────────┤
│  RÉCENT                         │  ← Historique (conditionnel, 3 derniers)
│  🔒 Verrou manuel   il y a 2min │
│  🔓 Déverrouillage  il y a 5min │
└─────────────────────────────────┘
```

**Device card** : hauteur dynamique, `padding: 16×12`, affiche nom du PC + adresse BLE (police monospace, taille 10). Indicateur coloré (dot 7px) : bleu si appairé, orange sinon.

**Bouton Lock (cercle)** :
- Diamètre : 158
- Repos : fond `_card`, bordure `accent×0.3`
- Actif : fond `accent×0.06`, bordure `accent` épaisseur 1.5, animation `ScaleTransition` (0.97→1.03, 1200ms)
- Non configuré : bordure `white×0.08`, icône/texte `white24`

**Bouton Unlock (rectangle)** :
- Hauteur : 50, `borderRadius: 14`
- Repos : fond `white×0.03`, bordure `_border`
- Actif : fond `accent×0.07`, bordure `accent×0.25`
- Désactivé : `Opacity(0.3)`

**Error chip** : fond `red×0.06`, bordure `red×0.15`, bouton `×` pour fermer.

**Historique** : max 10 événements persistés, 3 affichés. Chaque ligne : icône colorée (bleu=verrou, vert=déverrou) + label + temps relatif (`Xs`, `X min`, `X h`, `X j`).

---

### 3. Settings (`SettingsPage`)

Accès via tab "Config".

**Layout (SingleChildScrollView) :**

```
┌─────────────────────────────────┐
│  [⚙] Config                    │  ← Header avec icône dans container accent
│       Paramètres système        │
├─────────────────────────────────┤
│  APPAIRAGE                      │  ← Section label (white×0.3, uppercase, tracking)
│ ┌───────────────────────────┐   │
│ │ [💻] Nom PC    [● dot]    │   │  ← État appairage
│ │      Appairé — id: xxx    │   │
│ │ [Scanner QR] [Réinitial.] │   │  ← Boutons côte à côte
│ └───────────────────────────┘   │
├─────────────────────────────────┤
│  BLUETOOTH                      │
│ ┌───────────────────────────┐   │
│ │ Nom BLE du téléphone  [✓] │   │  ← TextField + bouton Enregistrer
│ └───────────────────────────┘   │
│ ┌───────────────────────────┐   │
│ │ Mode payload              │   │  ← Sélecteur id_pin / token_only
│ └───────────────────────────┘   │
├─────────────────────────────────┤
│  VERROUILLAGE AUTO              │
│ ┌───────────────────────────┐   │
│ │ Auto-lock   [Toggle]      │   │
│ │ Seuil RSSI: -65 dBm       │   │  ← Slider (-90 à -40)
│ │ Auto-déverrou. [Toggle]   │   │
│ └───────────────────────────┘   │
├─────────────────────────────────┤
│  SYSTÈME                        │
│ ┌───────────────────────────┐   │
│ │ Optimisation batterie     │   │  ← Bouton si non désactivé
│ └───────────────────────────┘   │
└─────────────────────────────────┘
```

**Section labels** : texte `white×0.3`, taille 11, `FontWeight.w600`, `letterSpacing: 1.2`, uppercase.

**Toggle (Switch)** : couleur active `accent`.

**Slider RSSI** : range `-90` à `-40` dBm, divisions tous les 5 dBm, couleur `accent`. Valeur par défaut : `-65`.

**Dialog de réinitialisation** : fond `#161920`, `borderRadius: 16`, confirmation destructive en `redAccent`.

---

### 4. Pairing (`Pairing` / `PairingScreen`)

Scanner de QR code pour l'appairage initial.

**Flux** :
1. Affichage de la caméra (`mobile_scanner`) en plein écran
2. Scan du QR code affiché par le daemon desktop (contient `identifier:PIN`)
3. Connexion GATT au PC → échange de clés ECIES
4. Sauvegarde des credentials dans SharedPreferences
5. Retour auto vers Settings avec état "Appairé"

---

### 5. Devices — Sonar (`DevicesScreen`)

Scanner BLE pour sélectionner le PC cible.

**Flux** :
1. Scan actif des périphériques BLE environnants
2. Filtrage sur le service UUID `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
3. Liste des appareils détectés avec RSSI
4. Sélection → sauvegarde `target_device_id` et `target_device_name`

---

## Architecture technique (Flutter ↔ Android natif)

### Canaux de communication (`MethodChannel`)

| Canal | Sens | Usage |
|-------|------|-------|
| `aegislock/ecies` | Flutter → Kotlin | `buildEncryptedManufacturerData` — chiffrement ECIES |
| `aegislock/background` | Flutter → Kotlin | `startAutoLockService` / `stopAutoLockService` / `isBatteryOptimizationDisabled` / `requestDisableBatteryOptimization` |

### Service de fond (`BackgroundLockService`)

- Service Android foreground en Kotlin pur (pas besoin du moteur Flutter)
- Scan BLE continu → mesure RSSI du device cible
- Si RSSI < seuil → envoi commande `lock` via advertisement
- Si RSSI > seuil et `autoUnlock` → envoi commande `unlock`
- Fonctionne écran verrouillé, nécessite exemption d'optimisation batterie

### Sécurité

- **Appairage** : GATT write en clair `"{identifier}:{PIN}"`, PIN rotatif 6 chiffres (15s)
- **Commandes** : chiffrement ECIES (côté natif Kotlin)
  - Payload advertisement : `counter(4) || ciphertext || tag(16)`
  - Service UUID : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
  - `manufacturerId: 0xFFFF`
  - Mode : `LOW_LATENCY`, `TX_POWER_HIGH`, non-connectable
  - Durée d'émission : ~500ms (assure la réception)

### Persistance (SharedPreferences)

| Clé | Type | Description |
|-----|------|-------------|
| `onboarding_done` | bool | Onboarding complété |
| `display_name` | String | Nom BLE du téléphone (default: `AegisPhone-PRIME`) |
| `target_device_id` | String | Adresse BLE du PC cible |
| `target_device_name` | String | Nom affiché du PC |
| `pairing_identifier` | String | Identifiant d'appairage |
| `pairing_secret` | String | PIN sauvegardé |
| `desktop_payload_mode` | String | `id_pin` ou `token_only` |
| `auto_lock_enabled` | bool | Service de verrou auto activé |
| `auto_lock_threshold` | int | Seuil RSSI en dBm (default: -65) |
| `auto_unlock_enabled` | bool | Déverrou auto activé |
| `lock_events` | String | JSON des 10 derniers événements |

---

## Dépendances Flutter

| Package | Usage |
|---------|-------|
| `local_auth ^3.0.1` | Authentification biométrique |
| `flutter_blue_plus 1.31.0` | Scan BLE (Sonar) |
| `flutter_ble_peripheral ^2.1.0` | Émission BLE (commandes) |
| `mobile_scanner ^7.2.0` | Scanner QR code |
| `permission_handler ^12.0.1` | Gestion permissions Android |
| `shared_preferences ^2.5.4` | Persistance locale |
