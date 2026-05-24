# Contexte projet — BLE PC Unlock (Windows)

## Ce qui existe déjà
- App mobile (Android/iOS) + app desktop Windows
- **Lock** du PC via BLE : fonctionnel
- Chiffrement de la communication : **ECIES** déjà implémenté côté lock

## Ce qu'il faut implémenter : le **Unlock**

### Objectif
Déverrouiller une session Windows verrouillée depuis l'app mobile via BLE, sans taper le mot de passe.

### Architecture cible

```
[App mobile] ──BLE──► [Service Windows BLE] ──NamedPipe──► [Credential Provider DLL] ──► [LSASS]
```

Deux couches :
1. **Auth** : ECDSA challenge-response (le téléphone prouve son identité)
2. **Déchiffrement** : ECIES (le mot de passe Windows est stocké chiffré, déchiffré au moment du unlock)

### Flux déverrouillage

```
PC génère nonce 32 oct. (BCryptGenRandom)
  → envoie nonce au téléphone via BLE
Téléphone signe le nonce : ECDSA(privKey, SHA256(nonce))
  → renvoie signature via BLE
PC vérifie signature ECDSA avec pubKey enregistrée
  → si OK : lit blob DPAPI → déchiffre ECIES → mot de passe en clair → LSASS → unlock
  → si KO : refus
```

### Stockage (enrôlement préalable, à implémenter aussi)
- `privKey_phone` → Keystore Android / Secure Enclave iOS (ne sort jamais)
- `pubKey_phone` → fichier sur PC (`%LOCALAPPDATA%\BLEUnlock\pubkey.bin`, 65 octets bruts)
- `blob_dpapi` → DPAPI(ECIES(pubKey_phone, mot_de_passe_windows)) → `%LOCALAPPDATA%\BLEUnlock\credential.blob`
- `privKey_PC` → TPM via NCrypt si dispo, sinon fichier DPAPI SYSTEM

### Ce qu'il faut créer

1. **`CredentialProvider/`** — DLL COM C++ enregistrée dans LogonUI
   - Implémente `ICredentialProvider` + `ICredentialProviderCredential`
   - Scénario : `CPUS_UNLOCK_WORKSTATION` uniquement
   - Génère nonce → pipe → attend signature → vérifie ECDSA → déchiffre ECIES+DPAPI → sérialise pour LSASS (`KERB_INTERACTIVE_UNLOCK_LOGON`)
   - `SecureZeroMemory` sur le mot de passe immédiatement après usage

2. **`BLEService/`** — Windows Service C++
   - Écoute named pipe `\\.\pipe\BLEUnlockPipe` (messages TLV : type 1 octet + len 4 oct. + data)
   - Relaie nonce → BLE → signature → pipe
   - BLE via WinRT (`Windows.Devices.Bluetooth.GenericAttributeProfile`)
   - GATT custom service, 2 caractéristiques : WRITE (nonce PC→phone), NOTIFY (signature phone→PC)

3. **`CryptoHelper/`** — helpers BCrypt/CNG partagés
   - `VerifyECDSA(pubKey, nonce, signature)` → bool
   - `ECIESDecrypt(privKey_PC, blob)` → plaintext  
     Format blob : `[65B ephPubKey][12B IV][NB ciphertext][16B GCM tag]`  
     Pipeline : ECDH → HKDF-SHA256 → AES-256-GCM decrypt
   - Toute la crypto via Windows CNG uniquement (bcrypt.lib + ncrypt.lib), zéro dépendance externe

4. **`EnrollTool/`** — outil CLI C++ pour l'enrôlement
   - Reçoit pubKey du téléphone via BLE
   - Demande le mot de passe Windows
   - Chiffre avec ECIES(pubKey_phone) → protège avec DPAPI → écrit credential.blob
   - Stocke pubKey_phone dans pubkey.bin

### Stack
- C++17, MSVC, Windows SDK 10.0.22000+
- Libs Windows uniquement : `bcrypt.lib`, `ncrypt.lib`, `crypt32.lib`, `windowsapp.lib`
- Courbe : **P-256 (secp256r1)**
- Signature format : **raw r||s, 64 octets**

### Ce qui est déjà cohérent avec l'existant
- Le chiffrement ECIES existant (côté lock) utilise déjà P-256 — utiliser la même courbe
- Le canal BLE est déjà sécurisé (BLE Secure Connections) — ne pas le recréer, brancher dessus
