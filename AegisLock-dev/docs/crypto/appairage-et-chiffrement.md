# Appairage & chiffrement AegisLock — spécification protocole

Ce document décrit **tout le flux cryptographique** entre le PC (AegisLock desktop)
et le téléphone Android, depuis le premier parrainage jusqu'aux commandes BLE
chiffrées. Il sert de contrat d'intégration entre les deux côtés.

---

## 1. Vue d'ensemble — trois phases distinctes

| Phase | Quand | Côté desktop | Chiffrement |
|-------|-------|--------------|-------------|
| **0. Parrainage** | Premier usage, QR code affiché | `src/gatt/gatt.py` | **Aucun** (clair) |
| **1. ECIES key exchange** | À chaque démarrage post-parrainage | `src/gatt/ecies_server.py` | ECDH P-256 + HKDF-SHA256 |
| **2. Canal de commandes** | En continu après Phase 1 | `src/ble/ble.py` | AES-256-GCM |

Les phases sont **strictement séquentielles** : Phase 2 refuse tout paquet tant
qu'aucune session ECIES n'a été établie par la Phase 1, et la Phase 1 refuse
tout TOKEN non issu d'un parrainage préalable.

---

## 2. Phase 0 — Parrainage initial (en clair)

### But
Lier de façon persistante un téléphone à ce PC, en partageant un identifiant
unique (`token`) qui servira ensuite de salt cryptographique en Phase 1.

### Côté desktop
- **Fichier** : `src/gatt/gatt.py`
- **Service GATT** : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
- **Caractéristique auth** : `bf27730d-860a-4e09-889c-2d8b6a9e0fe0`
  (Write + Read + Notify)
- L'UI génère et affiche un **QR code rotatif (15 s)** contenant un PIN à 6
  chiffres (`src/ble/qrcode.py`). La clé courante est exposée au serveur GATT
  via `get_current_key()`.
- Le serveur GATT attend une écriture sur la caractéristique auth.

### Côté téléphone — payload attendu
Le téléphone écrit en **clair** (aucun chiffrement BLE applicatif) sur la
caractéristique `bf27730d-860a-4e09-889c-2d8b6a9e0fe0`, une chaîne UTF-8 au
format :

```
{identifier}:{PIN}
```

Exemples acceptés (le serveur prend **toujours le dernier segment** comme PIN) :

| Payload envoyé          | `token` extrait | `PIN` extrait |
|-------------------------|-----------------|---------------|
| `monPhone:123456`       | `monPhone`      | `123456`      |
| `AegisLock-host:123456` | `AegisLock-host`| `123456`      |
| `123456`                | `telephone` *(défaut)* | `123456` |

Logique d'extraction (`gatt.py:60-64`) :
```python
parts = data.split(":")
received_pin = parts[-1]
token = parts[0] if len(parts) >= 2 else "telephone"
```

### Côté desktop — validation
1. Compare `received_pin` à la clé courante du QR code (égalité stricte).
2. **Un PIN incorrect échoue toujours**, même si le `token` est déjà connu : un
   token valide ne bypass jamais le PIN.
3. Si succès : `save_paired_device(token=token, name=token)` écrit
   `paired_device.json` :
   ```json
   { "token": "monPhone", "name": "monPhone", "address": "" }
   ```
4. Notifie l'UI, met la caractéristique à `b"Authenticated"`, puis stoppe le
   serveur de parrainage.

### Points sensibles
- Aucun chiffrement applicatif sur cette phase : c'est volontaire (le secret
  partagé est le PIN à usage unique du QR).
- Le `token` choisi par le téléphone devient l'identifiant cryptographique en
  Phase 1 — il **doit être stable** côté téléphone (rejoué identique à chaque
  reconnexion).
- Mono-appareil : un nouveau parrainage réussi **écrase** le précédent.

---

## 3. Phase 1 — Échange de clés ECIES

### But
Établir une clé AES-256 de session à chaque démarrage, sans jamais transmettre
de clé statique. Dérivée d'un ECDH éphémère.

### Côté desktop
- **Fichier** : `src/gatt/ecies_server.py`
- **Service GATT** : `bf27730d-860a-4e09-889c-2d8b6a9e0fe8`
- **Caractéristique ECIES** : `bf27730d-860a-4e09-889c-2d8b6a9e0fe1`
  (Write + Read + Notify)

### Côté téléphone — payload attendu (Write)
Le téléphone écrit **exactement 97 octets** :

```
TOKEN(32) || PK_phone(65)
```

| Champ      | Taille    | Contenu                                                        |
|------------|-----------|----------------------------------------------------------------|
| `TOKEN`    | 32 octets | `SHA-256(identifier)` où `identifier` est l'UTF-8 du `token` du parrainage |
| `PK_phone` | 65 octets | Clé publique éphémère P-256 au format non compressé `0x04 \|\| X(32) \|\| Y(32)` |

**Important** : `identifier` côté téléphone doit être **strictement identique**
à `parts[0]` envoyé en Phase 0 (sinon le `SHA-256` ne matchera pas le token
stocké dans `paired_device.json`).

### Côté desktop — séquence
1. Reçoit 97 octets, refuse silencieusement si la taille diffère.
2. Calcule `stored_token = SHA-256(paired_device.json::token)`.
3. **Comparaison en temps constant** (`hmac.compare_digest`) avec le TOKEN reçu
   → rejet silencieux si différent (anti-timing).
4. Génère une paire éphémère P-256 (`sk_dev`, `PK_dev`).
5. Charge `PK_phone` depuis le format non compressé.
6. ECDH : `shared_secret = sk_dev.exchange(ECDH, PK_phone)`.
7. **HKDF-SHA256** :
   - `ikm`   = `shared_secret`
   - `salt`  = `TOKEN reçu` (32 octets)
   - `info`  = `PK_phone || PK_dev` (130 octets)
   - `length` = 32 → `aes_key` (256 bits)
8. Stocke `(aes_key, token, counter=-1)` sous lock pour la Phase 2.
9. Détruit `sk_dev` et `shared_secret` (zeroize).

### Côté desktop — réponse (Notify)
Notifie sur la même caractéristique `0fe1` :

```
PK_dev(65)   # 0x04 || X(32) || Y(32)
```

### Côté téléphone — dérivation locale
Le téléphone doit **dériver la même `aes_key`** :
- ECDH : `shared_secret = sk_phone.exchange(PK_dev)`
- HKDF-SHA256 avec **strictement les mêmes paramètres** :
  - `salt` = TOKEN (le même qu'envoyé)
  - `info` = `PK_phone || PK_dev` (dans cet ordre — `PK_phone` en premier)
  - `length` = 32

Toute divergence d'un seul octet sur `salt` ou `info` → clés différentes → tous
les paquets Phase 2 seront rejetés silencieusement.

### Points sensibles connus
- **Aucune authentification de `PK_phone`** : un attaquant qui connaît le TOKEN
  (déjà rare) pourrait forger un message Phase 1 — mais sans PIN il ne peut pas
  obtenir le TOKEN initialement. Une signature mobile longue durée est en
  roadmap.
- Les secrets (`sk_dev`, `shared_secret`, `aes_key`) sont stockés en
  `bytearray` et zeroisés à `ecies_stop()`.

---

## 4. Phase 2 — Canal de commandes AES-GCM

### But
Recevoir des commandes `lock` / `unlock` du téléphone via BLE advertisement,
chiffrées et authentifiées, avec anti-replay.

### Côté desktop
- **Fichier** : `src/ble/ble.py`
- **Mode** : écoute passive (`BleakScanner`) des advertisements contenant le
  service UUID `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`.
- Lit `manufacturer_data` (premier item).

### Côté téléphone — format du paquet
Inséré dans `manufacturer_data` de l'advertisement BLE :

```
counter(4 octets, big-endian) || AES-GCM(plaintext=cmd)
```

| Champ        | Taille     | Notes                                              |
|--------------|------------|----------------------------------------------------|
| `counter`    | 4 octets BE| Compteur strictement croissant à chaque commande   |
| ciphertext   | N octets   | Le plaintext chiffré (`"lock"` ou `"unlock"` UTF-8)|
| tag GCM      | 16 octets  | Concaténé automatiquement par AES-GCM standard     |

Total pour `"unlock"` : 4 + 6 + 16 = **26 octets**.

### Paramètres AES-256-GCM — contrat strict
| Paramètre | Valeur                                                    |
|-----------|-----------------------------------------------------------|
| Clé       | `aes_key` (32 octets) dérivée en Phase 1                  |
| Nonce     | `counter(4) \|\| 0x00 * 8` (12 octets)                    |
| Plaintext | `b"lock"` ou `b"unlock"` (UTF-8, minuscule)               |
| **AAD**   | **`None`** côté desktop (`ble.py:89` → `decrypt(..., None)`) |

⚠️ **Contrainte critique côté téléphone** : ne **pas** passer d'AAD à
`Cipher.updateAAD()`. Tout AAD non vide côté chiffrement provoque un échec
d'authentification au déchiffrement (`InvalidTag`) et un rejet silencieux.

### Côté desktop — validation
1. Vérifie qu'une session ECIES existe (`get_ecies_session()`).
2. Reconstruit le nonce, déchiffre avec la clé de session.
3. Anti-replay : `verify_and_update_counter(counter)` n'accepte que les
   compteurs **strictement supérieurs** au dernier accepté.
4. Parse `unlock` **avant** `lock` (sinon `"lock" in "unlock"` matche).
5. Exécute la commande système (chaîne de fallback `loginctl` → `gnome-screensaver`
   → `dm-tool` → `xdg-screensaver`).

### Anti-replay
- Compteur stocké : `_ecies_rx_counter` (int, initialisé à `-1`).
- Réinitialisé à `-1` à chaque nouvelle session Phase 1.
- Côté téléphone : doit incrémenter le compteur **à chaque commande**, jamais
  rejouer une valeur antérieure (même après redémarrage de l'app mobile).
  Recommandation : persister le compteur localement et le reprendre au boot.

---

## 5. Récapitulatif — ce qu'on attend du téléphone

### Au parrainage (Phase 0)
- Scanner le QR code → en extraire le PIN.
- Choisir un `identifier` stable et unique (UTF-8, sans `:`).
- Écrire `{identifier}:{PIN}` sur la caractéristique `…0fe0`.
- Mémoriser `identifier` localement (servira pour toutes les futures Phase 1).

### À chaque connexion (Phase 1)
- Calculer `TOKEN = SHA-256(identifier UTF-8)`.
- Générer une paire P-256 éphémère.
- Écrire `TOKEN(32) || PK_phone(65)` (97 octets) sur la caractéristique `…0fe1`.
- Recevoir `PK_dev(65)` via Notify.
- Dériver `aes_key` via HKDF-SHA256 (`salt=TOKEN`, `info=PK_phone||PK_dev`, `len=32`).

### Pour chaque commande (Phase 2)
- Incrémenter le compteur (strictement monotone).
- Construire `nonce = counter(4 BE) || 0x00 * 8`.
- Chiffrer en AES-256-GCM **sans AAD** (`updateAAD` interdit / `aad=None`).
- Émettre l'advertisement BLE avec :
  - Service UUID : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
  - `manufacturer_data` : `counter(4) || ciphertext || tag(16)`

---

## 6. Récapitulatif — ce qu'on fait côté desktop

| Étape | Module | Responsabilité |
|-------|--------|----------------|
| QR rotatif + serveur GATT auth | `ui/setup.py` + `gatt/gatt.py` | Valider PIN, écrire `paired_device.json` |
| Persistance mono-appareil | `persistence.py` | `paired_device.json` (`token`, `name`, `address`) |
| Serveur ECIES Phase 1 | `gatt/ecies_server.py` | Vérifier TOKEN, ECDH, dériver `aes_key`, exposer la session |
| Scanner BLE Phase 2 | `ble/ble.py` | Déchiffrer AES-GCM, anti-replay, exécuter lock/unlock |
| Lifecycle | `main.py`, `ui/setup.py` | Démarrer ECIES + BLE après parrainage ou restauration |

---

## 7. Pièges & non-négociables

1. **`identifier` Phase 0 ≡ `identifier` Phase 1** : tout drift → mismatch
   SHA-256 → rejet silencieux.
2. **HKDF** : `info` est `PK_phone || PK_dev` **dans cet ordre** ; `salt` est le
   TOKEN brut (32 octets, pas une chaîne hex).
3. **AAD AES-GCM = vide** : ne **rien** passer à `updateAAD` côté téléphone.
4. **Nonce 12 octets** : `counter(4) || 0x00 * 8`, jamais 16, jamais aléatoire.
5. **Compteur monotone** : un compteur réutilisé → rejet ; un compteur réutilisé
   avec la **même clé** = catastrophe cryptographique (rupture GCM).
6. **`unlock` avant `lock`** dans le parsing (sous-chaîne).
7. Les rejets sont **silencieux** (pas de message d'erreur réseau) — le
   diagnostic se fait uniquement via les logs `[ECIES]` / `[BLE]` du desktop.

---

## 8. UUIDs (référence rapide)

| Rôle                              | UUID                                       |
|-----------------------------------|--------------------------------------------|
| Service post-auth (Phase 2 advert)| `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`     |
| Caractéristique auth (Phase 0)    | `bf27730d-860a-4e09-889c-2d8b6a9e0fe0`     |
| Caractéristique ECIES (Phase 1)   | `bf27730d-860a-4e09-889c-2d8b6a9e0fe1`     |
| Service ECIES (Phase 1)           | `bf27730d-860a-4e09-889c-2d8b6a9e0fe8`     |
