# AegisLock — Interactions mobile ↔ desktop

Ce document décrit toutes les interactions réseau/BLE entre l'application Android
et le daemon desktop. Il suit la séquence chronologique d'une session complète.

> **Protocole v2 (2026-12-01)** — aligné sur le desktop (branche
> `securite-2026-11-30`, `src/gatt/ecies_crypto.py`). Le QR porte une clé
> pré-partagée `psk` (32 o) qui **ne transite jamais en BLE** ; elle remplace le
> TOKEN = SHA-256(identifiant) de la v1, devinable par n'importe qui à portée.
> Changements : QR §Phase 0, TAG + sel HKDF §Phase 1, balise §Phase 3,
> enrôlement HMAC + label de signature §Windows. Un téléphone v1 doit être
> ré-appairé. Vecteurs de test : `docs/crypto/cryptographie-mobile.md` §10.5
> (repo desktop).

---

## Vue d'ensemble

```
Téléphone Android                           PC Desktop
──────────────────                          ──────────────────────────────────────
                                            [gatt.py]       service 0fe7, char 0fe0
                                            [ecies_server.py] service 0fe8, char 0fe1
                                            [ble.py]          scanner advertisement 0fe7

SONAR scan  ──────── advertisement BLE ──────────────────────────────────────────▶
            ◀──────── service UUID 0fe7 dans l'advertisement ──────────────────────

Phase 0     ──────── GATT connect ──────────────────────────────────────────────▶
(appairage) ──────── Write char 0fe0 : "{identifier}:{PIN}" ────────────────────▶
            ◀──────── Notify char 0fe0 : "Authenticated" ────────────────────────

Phase 1     ──────── GATT connect ──────────────────────────────────────────────▶
(ECIES)     ──────── Write char 0fe1 : TAG(32) || PK_phone(65) ─────────────────▶
            ◀──────── Notify char 0fe1 : PK_dev(65) ──────────────────────────────

Phase 2     ──────── advertisement BLE (non-connectable) ────────────────────────▶
(commande)           manufacturer_data : counter(4) || ciphertext || tag(16)
```

---

## Phase 0 — Appairage initial

**Déclencheur** : l'utilisateur scanne le QR code affiché sur le desktop.

**Module desktop** : `src/gatt/gatt.py`

### Transport
- Protocole : **GATT (connexion directe)**
- Service UUID : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
- Caractéristique : `bf27730d-860a-4e09-889c-2d8b6a9e0fe0` (Write + Notify)

### Flux

| Étape | Sens | Contenu |
|-------|------|---------|
| 1 | Desktop → QR code | `AegisLock-<host>:<PIN>:<psk>` (PIN + psk régénérés toutes les 15 s) |
| 2 | Mobile → Desktop | `Write` sur char `0fe0` : `"{identifier}:{PIN}"` (UTF-8, plaintext) |
| 3 | Desktop → Mobile | `Notify` sur char `0fe0` : `"Authenticated"` si PIN valide |

### Contenu du QR (v2)

```
AegisLock-<host>:<PIN>:<psk base64url sans padding>
```

Le mobile découpe sur `:` : dernier segment = `psk` (32 o une fois décodée),
avant-dernier = PIN, le reste = `identifier`. Un QR à 2 segments vient d'un PC v1
→ message « PC AegisLock trop ancien ». La `psk` est enregistrée **après** la
notification `Authenticated` (`PskStore.kt` : chiffrée par une clé AES de
l'AndroidKeyStore) et n'est **jamais** écrite en GATT (le PC refuse un payload
qui la contient).

### Format du payload envoyé par le mobile

```
{identifier}:{PIN}
```

| Champ | Description | Exemple |
|-------|-------------|---------|
| `identifier` | Identifiant stable choisi par le mobile (sans `:`) | `AegisLock-PCURA` |
| `PIN` | Dernier segment du QR code | `931685` |

> **Règle d'extraction** (côté desktop, `gatt.py:60-64`) :
> ```python
> parts = data.split(":")
> token = parts[0] if len(parts) >= 2 else "telephone"
> received_pin = parts[-1]
> ```

### Résultat côté desktop si succès
- Écrit `paired_device.json` (nom affiché) et range la `psk` du QR validé dans le
  trousseau du système
- Stoppe le serveur de parrainage

### Résultat côté mobile si succès
- Range la `psk` (`PskStore.store`, invalide toute session ECIES en cache)
- Sauvegarde `pairing_identifier = "<identifier>"` et `protocol_version = 2`
  dans SharedPreferences (le PIN n'est plus conservé)

### Cas d'erreur
| Cause | Symptôme mobile |
|-------|-----------------|
| PIN incorrect ou QR expiré | Timeout 10 s, pas de Notify `Authenticated` |
| Desktop non lancé | Échec de connexion GATT (timeout 8 s) |
| Caractéristique absente | Exception `Caractéristique d'appairage introuvable` |

---

## Phase 1 — Échange de clés ECIES

**Déclencheur** : à chaque commande lock/unlock (Phase 1 précède toujours Phase 2).

**Module desktop** : `src/gatt/ecies_server.py`

### Transport
- Protocole : **GATT (connexion directe)**
- Service UUID : `bf27730d-860a-4e09-889c-2d8b6a9e0fe8`
- Caractéristique : `bf27730d-860a-4e09-889c-2d8b6a9e0fe1` (Write + Notify)
- MTU demandé : 512 octets (pour garantir un Write de 97 octets en un seul paquet)

### Flux

| Étape | Sens | Contenu | Taille |
|-------|------|---------|--------|
| 1 | Mobile → Desktop | `Write` char `0fe1` : `TAG \|\| PK_phone` | 97 octets |
| 2 | Desktop → Mobile | `Notify` char `0fe1` : `PK_dev` | 65 octets |

### Payload Write (mobile → desktop)

```
TAG(32) || PK_phone(65)    = 97 octets
```

| Champ | Calcul | Taille |
|-------|--------|--------|
| `TAG` | `HMAC-SHA256(psk, "AegisLock-ECIES-v1" \|\| PK_phone)` | 32 octets |
| `PK_phone` | Clé publique P-256 éphémère, format non compressé `0x04 \|\| X(32) \|\| Y(32)` | 65 octets |

### Payload Notify (desktop → mobile)

```
PK_dev(65)    = 65 octets
```

Format non compressé `0x04 || X(32) || Y(32)`.

### Dérivation de la clé de session (les deux côtés)

```
shared_secret  = ECDH-P256(sk_local, PK_peer)
aes_key(32)    = HKDF-SHA256(
                   ikm  = shared_secret,
                   salt = psk,            ← 32 octets bruts (jamais transmis)
                   info = PK_phone || PK_dev,  ← PK_phone EN PREMIER
                   len  = 32
                 )
```

### Validation côté desktop
1. Vérifie que la taille reçue est exactement 97 octets.
2. Recalcule `TAG` avec la `psk` de l'appairage et compare en temps constant
   (`hmac.compare_digest`) → rejet silencieux si différent (pas de Notify).
3. Refuse un `PK_phone` déjà vu (anti-rejeu persisté) : toujours générer une
   paire éphémère neuve par Phase 1.
4. Génère `sk_dev` éphémère, calcule `PK_dev`, dérive `aes_key`.
5. Stocke `(aes_key, counter=-1)` en mémoire, attend Phase 2.

### Cas d'erreur
| Cause | Symptôme |
|-------|----------|
| Phase 0 jamais effectuée | `paired_device.json` absent → rejet silencieux, Phase 2 ignorée |
| `psk` absente / différente (téléphone v1, ré-appairage côté PC) | TAG invalide → pas de Notify → timeout `PK_dev` ; côté mobile `psk_missing` → « rescannez le QR » |
| Desktop non lancé | Timeout GATT (défaut 12 s) |
| Service ECIES absent | Exception `AEGIS characteristic not found` |

---

## Phase 2 — Commande chiffrée

**Déclencheur** : appui sur les boutons LOCK / UNLOCK dans l'app.

**Module desktop** : `src/ble/ble.py`

### Transport
- Protocole : **BLE advertisement (non-connectable, passif)**
- Service UUID annoncé : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
- Données : `manufacturer_data` (fabricant ID `0xFFFF`)
- Durée d'émission : 3 secondes

### Format du manufacturer_data

```
counter(4 BE) || ciphertext || tag(16)
```

| Champ | Taille | Contenu |
|-------|--------|---------|
| `counter` | 4 octets | Big-endian, strictement croissant. Premier envoi = `1` |
| `ciphertext` | N octets | Plaintext chiffré (4 à 26 octets selon la commande) |
| `tag` | 16 octets | Tag d'authentification AES-GCM, concaténé automatiquement |

Taille totale : `4 + len(plaintext) + 16`
- Commande `"lock"` → **24 octets**
- Commande `"unlock"` → **26 octets**

### Chiffrement AES-256-GCM

| Paramètre | Valeur |
|-----------|--------|
| Clé | `aes_key` (32 octets) dérivée en Phase 1 |
| Nonce | `counter(4 BE) \|\| 0x00 × 8` → **12 octets** |
| Plaintext | `"lock"` ou `"unlock"` (UTF-8 minuscule) |
| AAD | **Aucun** — ne pas appeler `updateAAD()` |

> ⚠️ Tout AAD côté chiffrement provoque un `InvalidTag` au déchiffrement et un
> rejet silencieux côté desktop.

### Plaintext envoyé selon le mode (configurable dans Paramètres)

| Mode (`desktop_payload_mode`) | Plaintext chiffré |
|-------------------------------|-------------------|
| `command` (spec) | `"lock"` ou `"unlock"` |
| `id_pin` | `"{identifier}:{pin}"` |
| `id_pin_command` | `"{identifier}:{pin}:{command}"` |

Le mode `command` est conforme à la spec. Les autres modes sont disponibles
pour compatibilité avec des builds desktop non-standards.

### Validation côté desktop
1. Filtre les advertisements contenant le service UUID `0fe7`.
2. Vérifie qu'une session ECIES active existe (`get_ecies_session()`).
3. Reconstruit le nonce, déchiffre avec `aes_key`.
4. **Anti-replay** : accepte uniquement `counter > counter_précédent`. Initial = `-1`.
5. Parse `"unlock"` avant `"lock"` (sinon `"lock" in "unlock"` matcherait).
6. Exécute la commande système (`loginctl`, `gnome-screensaver`, `dm-tool`, `xdg-screensaver`).

### Cas d'erreur
| Cause | Symptôme |
|-------|----------|
| Phase 1 non effectuée avant Phase 2 | Advertisement ignoré silencieusement |
| Nonce/clé différents | `InvalidTag` → rejet silencieux |
| Counter rejoué | Rejet anti-replay silencieux |
| Desktop hors range BLE | L'advertisement n'est pas reçu |

---

## Phase 3 — Beacon de présence & auto-lock (côté desktop)

**Déclencheur** : l'utilisateur active l'auto-verrouillage dans l'app mobile.

**Modules** : mobile `LockForegroundService.kt` (émission) ↔ desktop `src/ble/ble.py` (mesure + décision).

> ⚠️ **Inversion de rôle.** L'auto-lock par distance est décidé **côté desktop**, pas
> côté mobile. Le téléphone ne scanne plus le PC (le PC n'émet aucun beacon continu —
> son serveur GATT 0fe8 cesse d'annoncer dès qu'un central se connecte). À la place,
> **le téléphone émet un beacon de présence chiffré en continu** et le desktop, qui
> scanne déjà (`ble.py`), mesure son RSSI et se verrouille seul quand le téléphone
> s'éloigne.

### Transport
- Protocole : **BLE advertisement (non-connectable)**, identique à la Phase 2.
- Service UUID annoncé : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
- `manufacturer_data` (ID `0xFFFF`) : `counter(4 BE) || AES-GCM(plaintext) || tag(16)`
- Rafraîchi toutes les **~2 s** avec un **nouveau counter** (chaque battement passe
  l'anti-replay → le desktop met à jour `last_seen` + RSSI à chaque réception).

### Plaintext chiffré (le « heartbeat »)

```
ping|<rssi_threshold>|<delay_sec>
```

| Champ | Description | Exemple |
|-------|-------------|---------|
| `ping` | Marqueur de présence (préfixe fixe) | `ping` |
| `rssi_threshold` | Seuil RSSI (dBm) configuré sur le téléphone (slider de distance) | `-65` |
| `delay_sec` | Délai de grâce avant verrouillage une fois hors de portée | `10` |

Variante **`ping|off`** : envoyée une fois par le service à son arrêt (auto-lock
désactivé sur le téléphone, réinitialisation). Le desktop se **désarme** ; sans
elle, l'arrêt des balises ressemblerait à un départ du téléphone → verrouillage.

Bornes acceptées par le desktop (sinon champ ignoré, réglage du PC utilisé) :
seuil −100…−20 dBm, délai 0…600 s.

> Le seuil et le délai voyagent **dans le beacon** : aucun canal de config séparé.
> Le desktop les applique dès réception ; il retombe sur `app.settings.rssi_threshold`
> / `app.settings.lock_delay_sec` tant qu'aucun heartbeat n'a été reçu.

### Décision côté desktop (`src/ble/proximity.py`, `src/ui/autolock.py`)
1. Déchiffre le beacon comme en Phase 2 (même clé, même anti-replay).
2. Seule la **première réception d'un compteur** compte. Les ré-émissions du même
   advertisement entre deux battements sont ignorées, **RSSI compris** : ce RSSI
   serait celui de la radio qui ré-émet (un tiers pourrait sinon re-diffuser les
   balises pour fausser la mesure). → chaque battement DOIT porter un compteur neuf.
3. `ping…` → `last_seen = now`, RSSI (médiane sur 10 s), `threshold`/`delay` du
   téléphone (prioritaires sur ceux du PC) — **n'exécute aucune commande**.
4. Évaluation chaque seconde (gated par `app.settings.auto_lock`) : si le téléphone
   est **hors de portée** (médiane RSSI < `threshold`) ou **absent** (aucun compteur
   neuf depuis **30 s** — marge pour les pauses de balise pendant un GATT Phase 1)
   pendant `delay_sec`, appelle `lock_computer()` une fois (ré-armé au retour en
   portée ; nouvelle tentative + notification si le verrouillage échoue).
5. **Session détruite au verrouillage.** Le PC zéroïse sa clé Phase 2 à chaque
   `lock` (commande ou auto-lock) et après 10 min. → le mobile fait **toujours une
   Phase 1 neuve avant `unlock`** (`EciesBleClient` : `forceFresh`) et abandonne sa
   session après `lock`. Un `unlock` capturé loin du PC ne peut plus être rejoué.
6. **Une seule annonce Phase 2 à la fois** : le service suspend la balise pendant
   une commande (déjà le cas : `pauseBeacon`). Sinon une balise N+1 reçue avant
   `unlock` N ferait rejeter l'unlock par l'anti-replay.

### Cas d'erreur / notes
| Cause | Comportement |
|-------|--------------|
| Auto-lock désactivé côté desktop (`app.settings.auto_lock = False`) | Aucun verrouillage auto (dashboard PC : « désactivé sur ce PC ») |
| Téléphone jamais vu, ou `ping|off` reçu | Pas de verrouillage (moniteur désarmé) |
| Service Android tué par l'OS | Plus de balise → absent → verrouillage (fail-secure) |
| Session ECIES absente | Beacon non déchiffrable → ignoré (comme Phase 2) |
| Calibration RSSI | Le seuil dBm est calibré côté téléphone (réception) ; côté desktop (réception du téléphone) il est approximatif — ajustable via le slider |

---

## Séquence complète — premier usage

```
Mobile                              Desktop
──────                              ───────
                                    Lance gatt.py (service 0fe7/0fe0)
                                    Lance ecies_server.py (service 0fe8/0fe1)
                                    Affiche QR code avec PIN "931685"

[SONAR] scan  ─── advertisement ──▶ (service UUID 0fe7 dans l'adv)
[SONAR] tap   ─── GATT connect  ──▶
              ◀── services list ───
[SONAR]           vérifie 0fe7+0fe0 et 0fe8+0fe1 présents
[SONAR] save target_device_id

[QR scan]     ─── GATT connect  ──▶
              ──── Write 0fe0    ──▶ "AegisLock-PCURA:931685"
                                    valide PIN, écrit paired_device.json
              ◀─── Notify 0fe0  ─── "Authenticated"
[QR] save pairing_identifier = "AegisLock-PCURA"
[QR] save pairing_secret     = "931685"

[LOCK btn]    ─── GATT connect  ──▶
              ─── MTU(512)      ──▶
              ◀── MTU ok        ───
              ─── discoverSvc   ──▶
              ◀── service list  ───
              ─── Notify on     ──▶ (CCCD enable sur 0fe1)
              ─── Write 0fe1    ──▶ SHA256("AegisLock-PCURA")(32) || PK_phone(65)
                                    vérifie TOKEN, génère PK_dev, dérive aes_key
              ◀── Notify 0fe1   ─── PK_dev(65)
[mobile] dérive aes_key identique
              ─── disconnect    ──▶

[LOCK btn]    ──── advertisement (3 s) ──────────────────────────────────────▶
                   mfr_data: 00000001 || AES-GCM("lock") || tag(16)
                                    déchiffre, counter 1 > -1 ✓, exécute lock
```

---

## Séquence — utilisations suivantes

Seules **Phase 1 + Phase 2** se répètent à chaque commande.
Phase 0 n'est rejouée que si le desktop a perdu `paired_device.json`
(réinstallation, changement de machine).

```
[LOCK/UNLOCK]
  Phase 1 — GATT connect → Write TOKEN||PK_phone → Notify PK_dev → derive aes_key
  Phase 2 — Advertisement 3 s : counter(4) || AES-GCM(cmd) || tag(16)
```

---

## Données persistées côté mobile (SharedPreferences)

| Clé | Contenu | Utilisé par |
|-----|---------|-------------|
| `target_device_id` | Adresse MAC BLE du desktop cible | Phase 1 (GATT connect) |
| `pairing_identifier` | Identifiant cryptographique (`token`) | Phase 1 (calcul TOKEN) |
| `protocol_version` | `2` après un appairage v2 | Détection des appairages v1 à refaire |
| *(`PskStore`, prefs `aegislock_secure`)* | `psk` chiffrée par une clé AES AndroidKeyStore (`aegislock_psk_wrap`) | Phase 1 (TAG + sel HKDF), enrôlement Windows |
| `display_name` | Nom local du téléphone dans l'advertisement | Phase 2 (`localName`) |
| `desktop_payload_mode` | Format du plaintext Phase 2 | Phase 2 |

---

## Windows — enrôlement & unlock (challenge-response ECDSA)

**Déclencheur** : appairage d'un PC **Windows** (déverrouillage par signature).

**Modules** : mobile `lib/screens/pairing.dart` (enrôlement),
`lib/windows_unlock_service.dart` (unlock), `WindowsSigningClient.kt` (crypto) ↔
desktop `pubkey_enroll_server.py` + service Windows. La crypto desktop est décrite
dans `chiffrement_windows.md` / `cryptographie-mobile.md` (repo desktop) — ici on
ne décrit que le **transport mobile**.

> ⚠️ **L'appairage reste QR/PIN (Phase 0), identique à Linux.** L'enrôlement de la
> pubKey s'**ajoute après** le PIN (le PIN sert de garde). Décision 2026-06-04.

### Service GATT Windows (le PC est serveur, le téléphone client)

| UUID | Rôle | Sens | Op | Taille |
|------|------|------|----|--------|
| `…0fe9` | Service Windows | — | — | — |
| `…0fea` | Enrôlement pubKey | tel → PC | WRITE | 97 o |
| `…0feb` | Nonce (challenge) | PC → tel | NOTIFY | 32 o |
| `…0fec` | Signature | tel → PC | WRITE | 64 o (ok) / 0 o (refus) |

Payloads **bruts** (l'UUID identifie le type, pas de header).

### Enrôlement (après le PIN)
1. Phase 0 normale (QR/PIN sur `…0fe0`).
2. Le PC démarre le serveur `…0fe9` **après** le PIN (Windows uniquement).
3. Le téléphone re-découvre les services ; si `…0fe9` est présent → c'est un PC
   Windows → il provisionne (si besoin) sa paire ECDSA persistante
   (`aegislock_signing`, Keystore) et écrit sur `…0fea` (v2, 97 o) :
   `pubKey(65) || HMAC-SHA256(psk, "AegisLock-ENROLL-v1" || pubKey)(32)`.
   Sans ce TAG le PC ignore le write (un tiers à portée ne peut pas enrôler sa clé).
4. Persiste `target_os='windows'` + `windows_enrolled=true`. **Non bloquant** :
   l'absence de `…0fe9` (PC Linux) ou un échec n'empêche pas l'appairage.

### Unlock (challenge-response)
1. Le téléphone connecte le PC, découvre `…0fe9`, subscribe `…0feb`.
2. À l'écran de verrouillage, l'utilisateur déclenche l'unlock côté PC → le PC
   NOTIFY un nonce **32 o** sur `…0feb`.
3. Le téléphone signe `"AegisLock-UNLOCK-v1" || nonce` (ECDSA-SHA256, séparation
   de domaine v2) sous biométrie (clé Keystore) → **`r‖s` 64 o** écrit sur `…0fec`.
   Une signature sur le nonce brut est refusée par le PC. Refus/erreur biométrie →
   **write vide (0 o)**.
4. Règles dures : **toujours répondre** (64 o ou 0 o) ; ne jamais réutiliser un
   nonce (signer le plus récent en cas de rafale).

> ⚠️ Caveat Android : après l'ajout du service `…0fe9` côté PC (post-PIN), le
> cache GATT Android peut nécessiter une re-découverte ; le mobile boucle la
> découverte ~3 s. Le transport *live* côté desktop (`…0feb/…0fec` via WinRT)
> n'est pas encore implémenté → l'unlock n'est pas testable bout-en-bout.

---

## UUIDs — référence rapide

| UUID | Rôle | Phase |
|------|------|-------|
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe7` | Service advertisement + service auth | 0 + 2 |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe0` | Caractéristique auth (Write+Notify) | 0 |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe8` | Service ECIES | 1 |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe1` | Caractéristique ECIES (Write+Notify) | 1 |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fe9` | Service Windows (unlock) | Windows |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fea` | Char enrôlement pubKey (Write) | Windows |
| `bf27730d-860a-4e09-889c-2d8b6a9e0feb` | Char nonce (Notify) | Windows |
| `bf27730d-860a-4e09-889c-2d8b6a9e0fec` | Char signature (Write) | Windows |
