# Cryptographie côté téléphone — contrat d'intégration mobile

Ce document décrit **tout ce que l'application mobile (Android, iOS à venir)
doit implémenter côté crypto** pour parler à AegisLock desktop. C'est le
miroir mobile des trois specs côté PC :

- `appairage-et-chiffrement.md` — protocole Linux actuel (Phase 0/1/2).
- `chiffrement_windows.md` — protocole Windows souhaité (ECDSA + ECIES sur
  mdp).
- `communication-windows-unlock.md` — IPC Windows (hors scope mobile).

État : 2026-05-21. Doc opérationnel pour le dev mobile : tout ce qui suit
est un contrat strict. Une dérive d'un octet → rejet silencieux côté PC.

---

## 1. Vue d'ensemble

### Surfaces crypto côté téléphone

| Surface              | Quand                          | Algos / formats                              |
|----------------------|--------------------------------|----------------------------------------------|
| Phase 0 — parrainage | Premier usage, scan QR         | Aucun chiffrement applicatif (PIN clair sur GATT) |
| Phase 1 — ECIES      | Chaque démarrage post-parrainage | ECDH P-256 (paire éphémère) + HKDF-SHA256 |
| Phase 2 — AES-GCM    | Chaque commande lock/unlock    | AES-256-GCM, nonce dérivé d'un compteur      |
| Windows unlock (futur) | Sur challenge PC verrouillé   | ECDSA P-256 (paire persistante, Keystore)    |

### Deux protocoles coexistent

- **Linux (actuel)** : `identifier` UTF-8 stable + paire ECDH **éphémère**
  par session. La sécurité repose sur le PIN initial pour bootstrapper le
  TOKEN, puis sur l'ECDH/AES-GCM pour les commandes.
- **Windows (à venir)** : paire ECDSA **persistante** stockée en Keystore /
  Secure Enclave + challenge-response sur nonce.

Tant que le mobile sert d'abord Linux : implémenter §3, §4, §5 d'abord.
La §6 (Windows) viendra en parallèle du portage Windows et requiert le
provisionnement de la paire ECDSA persistante dès le parrainage.

### Bibliothèques recommandées

| Plateforme | Crypto / Keystore                                  | BLE                                    |
|------------|-----------------------------------------------------|----------------------------------------|
| Android    | `javax.crypto` + `android.security.keystore`        | `androidx.bluetooth` (preferred) ou `BluetoothLeAdvertiser` |
| iOS        | `CryptoKit` + `Security.framework` (Secure Enclave) | `CoreBluetooth`                        |

Sur Android, **utiliser exclusivement** `AndroidKeyStore` comme provider
pour stocker la clé privée long terme (Windows). `BouncyCastle` est
acceptable côté éphémère mais éviter pour les secrets persistants.

---

## 2. Stockage des clés et secrets

| Élément                       | Stockage Android                       | Stockage iOS                  | Durée de vie       |
|-------------------------------|----------------------------------------|-------------------------------|--------------------|
| `identifier` (UTF-8)          | `EncryptedSharedPreferences`           | Keychain `kSecAttrAccessible` | Persistant         |
| Paire ECDH P-256 (Phase 1)    | Mémoire process uniquement             | Mémoire process uniquement    | Une session BLE    |
| `aes_key` (Phase 2)           | Mémoire process uniquement             | Mémoire process uniquement    | Une session BLE    |
| Compteur Phase 2 (counter)    | `EncryptedSharedPreferences`           | Keychain                      | Persistant (cf. §5)|
| Paire ECDSA P-256 (Windows)   | `AndroidKeyStore` (alias `aegislock_signing`) | Secure Enclave (kSecAttrTokenIDSecureEnclave) | Permanent (jusqu'au reset) |
| `pubKey_PC` (Windows ECIES)   | `EncryptedSharedPreferences`           | Keychain                      | Persistant         |

### Règles strictes

1. **Aucune clé privée n'est exportée**. La clé ECDSA persistante (§6) doit
   être créée avec `setKeyAttestation` (Android, si dispo) et
   `setUserAuthenticationRequired(true)` pour exiger biométrie à chaque
   signature.
2. **Aucun secret en clair sur disque non chiffré**. `SharedPreferences`
   standard est **interdit**. Utiliser `EncryptedSharedPreferences`
   (androidx) qui dérive sa clé du Keystore.
3. **Zeroize après usage**. Toute clé symétrique (`aes_key`) ou
   intermédiaire (`shared_secret`) en `ByteArray` doit être `fill(0)` après
   utilisation. Côté Java/Kotlin, ça ne libère pas la mémoire mais empêche
   un dump suite à un compromis ultérieur du heap.
4. **Pas de log de secret**. `Log.d(..., key.toHexString())` est un bug
   bloquant. Le QA doit grep `aes_key`, `shared`, `private` dans les logs
   release.

---

## 3. Phase 0 — Parrainage (PIN scanné)

### But

Établir un lien persistant avec un PC en validant un PIN à usage unique
issu d'un QR code.

### Procédure

1. L'utilisateur scanne le QR affiché par le desktop. Le QR contient une
   chaîne UTF-8 :
   ```
   AegisLock-<hostname>:<pin>
   ```
   - `<hostname>` : nom de la machine, terminé par `:`.
   - `<pin>` : 6 chiffres décimaux.
2. Le téléphone choisit un `identifier` **stable, unique, UTF-8, sans
   caractère `:`**. Suggestion : `Device.MODEL + "-" + UUID.randomUUID()`
   tronqué (16 chars hex), stocké au parrainage et **jamais** régénéré.
3. Connexion GATT sur le PC :
   - Service UUID : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
   - Caractéristique cible : `bf27730d-860a-4e09-889c-2d8b6a9e0fe0` (write).
4. Écrire en clair, en UTF-8 :
   ```
   {identifier}:{pin}
   ```
   Exemples acceptés par le PC :
   - `monPhone:123456`
   - `pixel7-a1b2c3d4:481726`
5. Lire la valeur de la même caractéristique après quelques ms. Si elle
   vaut `b"Authenticated"` → succès. Sinon → échec (PIN expiré ou faux).
6. Sur succès : **persister `identifier` localement** (cf. §2). C'est
   l'identifiant qui servira en Phase 1.

### Erreurs côté téléphone

- PIN refusé 3 fois consécutives → afficher à l'utilisateur de regarder un
  nouveau QR (le PC tourne le PIN toutes les 15 s).
- Connexion GATT impossible → vérifier que le PC affiche bien le QR (le
  serveur GATT n'est actif **que pendant** le wizard de parrainage).

### Ce que le téléphone **ne** doit **pas** faire

- Stocker le PIN. Il est éphémère et inutile après succès.
- Réutiliser l'`identifier` d'un autre PC. Un PC = un `identifier` propre
  recommandé (sinon collision si le tel parraine plusieurs machines).

---

## 4. Phase 1 — Échange de clés ECIES

### But

Dériver une clé AES-256 de session à chaque démarrage, sans transmettre
de secret long terme. Une nouvelle paire ECDH est générée à chaque session.

### Étapes côté téléphone

1. **Calculer TOKEN** :
   ```
   TOKEN = SHA-256(identifier.toByteArray(Charsets.UTF_8))
   ```
   - 32 octets bruts (pas hex).
   - `identifier` est exactement celui persisté en Phase 0.

2. **Générer une paire éphémère P-256** :
   ```kotlin
   val kpg = KeyPairGenerator.getInstance("EC")
   kpg.initialize(ECGenParameterSpec("secp256r1"))
   val ephemeral = kpg.generateKeyPair()
   ```

3. **Sérialiser `PK_phone`** au format **non compressé** SEC1 :
   ```
   0x04 || X(32) || Y(32)    // 65 octets
   ```
   - Sur Android : `ECPublicKey.getW()` donne X, Y en `BigInteger`. Padder à
     32 octets via `BigIntegerToBytes32`.
   - **Pas de format compressé** (0x02/0x03). **Pas de DER**. **Pas de PEM**.

4. **Écrire 97 octets exacts** sur la caractéristique
   `bf27730d-860a-4e09-889c-2d8b6a9e0fe1` (service ECIES
   `bf27730d-860a-4e09-889c-2d8b6a9e0fe8`) :
   ```
   TOKEN(32) || PK_phone(65)
   ```
   Toute taille ≠ 97 → rejet silencieux côté PC.

5. **Lire la notification** sur la même caractéristique :
   ```
   PK_dev(65)   // 0x04 || X(32) || Y(32)
   ```
   Refuser tout payload ≠ 65 octets ou ne commençant pas par `0x04`.

6. **ECDH** :
   ```kotlin
   val ka = KeyAgreement.getInstance("ECDH")
   ka.init(ephemeral.private)
   ka.doPhase(PK_dev_publicKey, true)
   val shared_secret = ka.generateSecret()    // 32 octets
   ```

7. **HKDF-SHA256 — paramètres stricts** :

   | Paramètre | Valeur                                                |
   |-----------|-------------------------------------------------------|
   | IKM       | `shared_secret` (32 octets bruts de l'étape 6)        |
   | salt      | `TOKEN` (les 32 octets de l'étape 1)                  |
   | info      | `PK_phone(65) \|\| PK_dev(65)` — **dans cet ordre**   |
   | length    | 32 octets                                             |

   Implémentation Android :
   ```kotlin
   // Avec org.bouncycastle.crypto.generators.HKDFBytesGenerator
   val hkdf = HKDFBytesGenerator(SHA256Digest())
   hkdf.init(HKDFParameters(shared_secret, token, pk_phone + pk_dev))
   val aes_key = ByteArray(32)
   hkdf.generateBytes(aes_key, 0, 32)
   ```

   **Erreurs courantes qui produisent des `aes_key` divergentes** :
   - `salt = identifier.toUtf8()` au lieu de `SHA-256(identifier)`.
   - `info = pk_dev || pk_phone` (mauvais ordre).
   - `info` en hex string au lieu de bytes bruts.
   - Padding insuffisant sur X ou Y (31 octets au lieu de 32).

8. **Zeroize** `ephemeral.private`, `shared_secret`. Garder `aes_key` en
   mémoire pour Phase 2.

### Vérification d'intégrité côté tel

Avant Phase 2, faire un chiffrement local de `b"test"` puis
déchiffrement avec la même clé : doit roundtripper. Sinon, c'est une
erreur d'implémentation locale (la dérivation est divergente du PC).

---

## 5. Phase 2 — Commandes AES-256-GCM

### But

Émettre `lock` / `unlock` au PC via advertisement BLE, chiffrées et
authentifiées, anti-replay.

### Format du paquet

```
counter(4 octets, big-endian) || AES-GCM(plaintext, nonce, key=aes_key, aad=none)
```

| Champ        | Taille            | Notes                                                  |
|--------------|-------------------|--------------------------------------------------------|
| `counter`    | 4 octets BE       | Strictement croissant, persisté localement (cf. plus bas) |
| ciphertext   | N octets          | Plaintext `b"lock"` ou `b"unlock"` (UTF-8 minuscule)   |
| tag GCM      | 16 octets         | Concaténé automatiquement par `AES-GCM`                |

Pour `"unlock"` : 4 + 6 + 16 = **26 octets** au total.
Pour `"lock"` : 4 + 4 + 16 = **24 octets** au total.

### Paramètres AES-256-GCM

| Paramètre | Valeur                                                  |
|-----------|---------------------------------------------------------|
| Clé       | `aes_key` (32 octets dérivés en Phase 1)                |
| Nonce     | `counter(4) || 0x00 * 8` → **12 octets**                |
| Plaintext | `b"lock"` ou `b"unlock"` (UTF-8, minuscule, sans \n)    |
| AAD       | **`null` / vide** — ne **jamais** appeler `updateAAD()` |
| Tag size  | 128 bits (par défaut)                                   |

Code Android :
```kotlin
val cipher = Cipher.getInstance("AES/GCM/NoPadding")
val spec = GCMParameterSpec(128, nonce)        // 12 octets nonce
cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(aes_key, "AES"), spec)
// SURTOUT PAS : cipher.updateAAD(...)
val ciphertext = cipher.doFinal(plaintext)     // tag GCM inclus
```

### Émission BLE

Encapsuler dans `manufacturer_data` de l'advertisement :
- Service UUID : `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`
- `manufacturer_data` (premier item) : `counter(4) || ciphertext || tag(16)`

L'advertisement peut être émis 3–5 fois avec le même `counter` pour
fiabilité réseau (le PC accepte le premier reçu, les suivants sont
rejetés par l'anti-replay sans effet de bord).

### Compteur — règles non négociables

- **Persisté localement** dans `EncryptedSharedPreferences` (ou Keychain
  iOS). Mis à jour **avant** émission.
- **Strictement monotone**. Réutiliser un `counter` avec la même
  `aes_key` = **catastrophe cryptographique** (rupture GCM, leak de la
  clé de stream).
- Au démarrage de l'app, relire le compteur et incrémenter de **+10**
  par sécurité (couvre les writes perdus).
- À chaque nouvelle session Phase 1, le PC remet son compteur à `-1` →
  côté tel, on peut conserver le compteur (le PC accepte tout `counter`
  strictement croissant côté lui). Mais **ne pas remettre à 0** côté tel,
  jamais.

### Erreurs courantes côté tel

- Nonce 16 octets au lieu de 12 → tag invalide.
- Nonce aléatoire au lieu de dérivé du counter → le PC ne reconstruit pas
  le nonce, déchiffrement échoue.
- `aad = identifier` ou `aad = "AegisLock"` → tag invalide.
- Plaintext `"LOCK"` (majuscule) → le PC strip + lowercase mais ne le
  fait pas avant la comparaison de l'enveloppe. Émettre **minuscule**.
- Plaintext `"unlock\n"` → match `"unlock" in data` côté Linux mais
  pollue la trace. Émettre sans saut de ligne.

---

## 6. Protocole Windows (à venir) — ECDSA persistant

> Section indicative : pas encore en prod. Implémentation côté mobile à
> coupler avec le démarrage du portage Windows (cf.
> `chiffrement_windows.md`).

### Provisionnement de la paire ECDSA

À implémenter dès le parrainage Windows (un nouveau type de wizard
distinct du parrainage Linux, ou en amont de Phase 0 si Option B
retenue) :

```kotlin
val kpg = KeyPairGenerator.getInstance(
    KeyProperties.KEY_ALGORITHM_EC,
    "AndroidKeyStore"
)
kpg.initialize(
    KeyGenParameterSpec.Builder(
        "aegislock_signing",
        KeyProperties.PURPOSE_SIGN
    )
    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
    .setDigests(KeyProperties.DIGEST_SHA256)
    .setUserAuthenticationRequired(true)
    .setUserAuthenticationParameters(
        0,
        KeyProperties.AUTH_BIOMETRIC_STRONG
    )
    .setInvalidatedByBiometricEnrollment(true)
    .build()
)
val keyPair = kpg.generateKeyPair()
```

Propriétés clés :
- **Privée non exportable**, jamais hors du Keystore.
- **`setUserAuthenticationRequired(true)`** → exige biométrie à chaque
  `Signature.sign()`.
- **`setInvalidatedByBiometricEnrollment(true)`** → si l'utilisateur
  ajoute une nouvelle empreinte, la clé est invalidée (sécurité forte
  contre un voleur qui ajouterait son empreinte).

### Export de la pubKey vers le PC

Au moment de l'enrôlement Windows :

```kotlin
val pubKey = keyPair.public as ECPublicKey
val pubBytes = byteArrayOf(0x04) +
    pubKey.w.affineX.toBytes32() +
    pubKey.w.affineY.toBytes32()
// pubBytes = 65 octets non compressés
// → envoyer au PC via BLE (caractéristique d'enrôlement à définir)
```

### Challenge-response côté tel

Le PC envoie un nonce 32 octets via la caractéristique de challenge
(UUID à finaliser dans `chiffrement_windows.md`). Le téléphone signe :

```kotlin
val sig = Signature.getInstance("SHA256withECDSA")
sig.initSign(keyStore.getKey("aegislock_signing", null) as PrivateKey)
sig.update(nonce)
val derSig = sig.sign()                  // format DER
val rs = derToRawRS(derSig)              // → 64 octets r||s
```

Format attendu par le PC : **r || s, 64 octets bruts**. Pas de DER, pas
de séquence ASN.1. Implémenter `derToRawRS` manuellement (ou utiliser
BouncyCastle `ASN1Sequence`).

### Stockage de `pubKey_PC`

Pour le chiffrement ECIES du mot de passe Windows (côté PC) : le
téléphone doit recevoir `pubKey_PC` lors du parrainage Windows et la
stocker. Mais comme le chiffrement ECIES du mdp Windows se fait
**uniquement côté PC** (au moment de `EnrollTool`), le téléphone n'en a
pas besoin pour l'unlock courant. À conserver uniquement si une roadmap
ultérieure prévoit un envoi de payload chiffré du tel vers le PC.

### Biométrie obligatoire

Avant chaque `sign()`, présenter à l'utilisateur :
```kotlin
val biometricPrompt = BiometricPrompt(activity, executor, callback)
val info = BiometricPrompt.PromptInfo.Builder()
    .setTitle("Déverrouillage AegisLock")
    .setSubtitle("Validez pour autoriser le déverrouillage")
    .setAllowedAuthenticators(BIOMETRIC_STRONG)
    .build()
biometricPrompt.authenticate(info, BiometricPrompt.CryptoObject(sig))
```

Le `CryptoObject` lie l'autorisation biométrique à un usage unique de la
clé : on **ne peut pas** réutiliser la session biométrique pour une
autre signature.

---

## 7. État persistant côté téléphone

Récap des éléments à survivre redémarrage / mise à jour :

| Élément             | Format                          | Réinit                          |
|---------------------|----------------------------------|---------------------------------|
| `identifier`        | String UTF-8 sans `:`            | Seulement en cas de re-parrainage Phase 0 |
| `counter` Phase 2   | Int64 (mais 32 bits suffisent jusqu'à 4 Md commandes) | Jamais remis à 0 |
| Paire ECDSA Windows | Alias AndroidKeyStore            | Régénération = perte parrainage Windows |
| `pubKey_PC`         | 65 octets bruts (si stocké)      | Re-parrainage Windows           |

Stratégie de migration : pour Android, encapsuler dans `EncryptedSharedPreferences`
qui survit aux upgrades. Pour iOS, Keychain group `dev.aegislock.shared`.

---

## 8. Biométrie et UX

| Action                                | Biométrie ?  | Justification                                |
|---------------------------------------|--------------|----------------------------------------------|
| Phase 0 — saisie PIN                  | Optionnelle  | Le PIN est déjà un facteur                   |
| Phase 1 — ECDH éphémère               | Non          | Pas de clé persistante en jeu                |
| Phase 2 — émission `lock`             | Non          | Action passive (verrouiller son PC)          |
| Phase 2 — émission `unlock` (Linux)   | **Oui**      | Action sensible : protéger même si tel volé |
| Phase 6 — signature challenge Windows | **Oui, forcée par Keystore** | `setUserAuthenticationRequired(true)` |

Pour Android, utiliser `BiometricPrompt` avec `BIOMETRIC_STRONG` minimum.
Pour iOS, `LAContext.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)`
ou `kSecAccessControlBiometryCurrentSet` au niveau Secure Enclave.

L'utilisateur peut désactiver la biométrie pour `unlock` dans les réglages
mobile (équivalent au switch desktop `biometric_required`), mais le
**défaut doit être ON**.

---

## 9. Non-négociables — récap rouge

| # | Règle                                                                              | Conséquence si violée                              |
|---|------------------------------------------------------------------------------------|----------------------------------------------------|
| 1 | `identifier` Phase 0 ≡ `identifier` Phase 1 (drift = mismatch TOKEN)               | Rejet silencieux Phase 1                           |
| 2 | `salt` HKDF = `SHA-256(identifier)` octets bruts (pas hex)                          | `aes_key` divergente                               |
| 3 | `info` HKDF = `PK_phone || PK_dev` dans cet ordre                                   | `aes_key` divergente                               |
| 4 | `PK_phone` et `PK_dev` au format SEC1 non compressé (0x04 || X || Y), 65 octets    | Parsing impossible côté PC                         |
| 5 | Nonce AES-GCM = `counter(4 BE) || 0x00 * 8`, 12 octets                              | Tag invalide                                       |
| 6 | AAD AES-GCM = vide / null                                                           | Tag invalide                                       |
| 7 | Plaintext = `"lock"` ou `"unlock"` UTF-8 minuscule, sans \n                         | Commande non reconnue ou pollution log             |
| 8 | Compteur strictement monotone, persisté, jamais remis à 0                           | **Rupture GCM** si réutilisé avec même `aes_key`   |
| 9 | Clé privée ECDSA Windows en Keystore avec biométrie                                 | Vol de tel déverrouillé → unlock arbitraire        |
|10 | Signature ECDSA Windows = `r || s` raw 64 octets (pas DER)                          | Vérif `BCryptVerifySignature` échoue               |
|11 | Aucun secret en log release                                                         | Compromission post-mortem                          |
|12 | Zeroize après usage (clés sym + secrets intermédiaires)                             | Surface d'attaque post-compromission élargie       |

---

## 10. Annexes

### 10.1 UUIDs (référence rapide, mobile)

| Rôle                              | UUID                                       |
|-----------------------------------|--------------------------------------------|
| Service post-auth (Phase 2 advert)| `bf27730d-860a-4e09-889c-2d8b6a9e0fe7`     |
| Caractéristique auth (Phase 0)    | `bf27730d-860a-4e09-889c-2d8b6a9e0fe0`     |
| Service ECIES (Phase 1)           | `bf27730d-860a-4e09-889c-2d8b6a9e0fe8`     |
| Caractéristique ECIES (Phase 1)   | `bf27730d-860a-4e09-889c-2d8b6a9e0fe1`     |
| Service / car. Windows challenge  | À définir (cf. `chiffrement_windows.md`)   |

### 10.2 Helpers indispensables

#### `BigIntegerToBytes32` (Android)
```kotlin
fun BigInteger.toBytes32(): ByteArray {
    val raw = this.toByteArray()
    return when {
        raw.size == 32 -> raw
        raw.size == 33 && raw[0] == 0.toByte() -> raw.copyOfRange(1, 33)
        raw.size <  32 -> ByteArray(32 - raw.size) + raw
        else -> throw IllegalStateException("BigInteger > 256 bits")
    }
}
```

#### `derToRawRS` (Android, ECDSA)
```kotlin
fun derToRawRS(der: ByteArray): ByteArray {
    val seq = ASN1Sequence.getInstance(der)
    val r = (seq.getObjectAt(0) as ASN1Integer).value.toBytes32()
    val s = (seq.getObjectAt(1) as ASN1Integer).value.toBytes32()
    return r + s    // 64 octets
}
```

### 10.3 Glossaire

| Sigle        | Sens                                                          |
|--------------|---------------------------------------------------------------|
| ECDH         | Elliptic Curve Diffie-Hellman                                 |
| ECDSA        | Elliptic Curve Digital Signature Algorithm                    |
| ECIES        | Elliptic Curve Integrated Encryption Scheme                   |
| HKDF         | HMAC-based Key Derivation Function (RFC 5869)                 |
| GCM          | Galois/Counter Mode (mode AES authentifié)                    |
| SEC1         | Standard format de sérialisation EC (non compressé 0x04 X Y)  |
| TOKEN        | `SHA-256(identifier)`, 32 octets, salt de HKDF                |
| PK_phone     | Clé publique éphémère du téléphone (Phase 1)                  |
| PK_dev       | Clé publique éphémère du PC (Phase 1)                         |

### 10.4 Liens

- `appairage-et-chiffrement.md` — vue PC du protocole Linux.
- `chiffrement_windows.md` — vue PC du protocole Windows (ECDSA, ECIES, DPAPI).
- `communication-windows-unlock.md` — IPC interne Windows (hors mobile).
- `protocole-linux-vs-windows.md` — décision A/B/C.
