# Communication Windows — pipeline d'unlock

Spécification de la **mécanique de communication** entre les composants Windows
qui rendent possible le déverrouillage de session par téléphone. La crypto
elle-même (ECDSA challenge, ECIES sur le mot de passe, blobs DPAPI) est décrite
dans `docs/crypto/chiffrement_windows.md` et n'est pas redéveloppée ici.

État : 2026-05-21. Document conçu pour rester valable jusqu'au MVP unlock
Windows. À relire avant tout début d'implémentation côté `src/platform/windows/`.

---

## 1. Vue d'ensemble

### Ce que ce document couvre
- Architecture des composants Windows (Service + Credential Provider).
- Format du canal IPC (named pipe + protocole TLV).
- Cycle de vie du Credential Provider et intégration LSASS.
- Installation, désinstallation, durcissement, cas limites.
- Roadmap d'implémentation par jalons testables.

### Ce que ce document **ne** couvre **pas**
- Le détail cryptographique (clés, courbes, formats de signature, ECIES,
  DPAPI). Voir `chiffrement_windows.md`.
- Le protocole BLE (UUIDs, format des frames, anti-replay AES-GCM). Voir
  `appairage-et-chiffrement.md` (équivalent Linux ; le service Windows
  reproduit la logique).
- Le débat Option A/B/C sur l'alignement Linux ↔ Windows. Voir
  `protocole-linux-vs-windows.md`.

### Contraintes Windows non négociables
- Une session verrouillée tourne dans la **secure desktop** Winlogon. Aucun
  process user (session ≥ 1) n'y accède.
- Seul un **Credential Provider** (DLL COM enregistrée dans Winlogon) peut
  fournir des credentials à LSASS et déclencher un unlock.
- L'installation requiert les **droits Administrateur** (clés `HKLM`,
  enregistrement de service).
- Le Credential Provider tourne dans la session Winlogon (session 0,
  contexte LSA). Il **n'a pas** d'accès BLE simple → on délègue à un service.

---

## 2. Architecture des composants

```
┌──────────────┐ BLE GATT ┌─────────────────────┐ named pipe ┌────────────────────────┐
│ App mobile   │ ◄──────► │ AegisLockSvc        │ ◄────────► │ AegisLockCredProv      │
│ (Android)    │          │ Service LocalSystem │            │ DLL Credential Provider│
└──────────────┘          │ - Scanner BLE WinRT │            │ - ICredentialProvider  │
                          │ - ECIES Phase 1     │            │ - GetSerialization     │
                          │ - AES-GCM Phase 2   │            │ - KERB_INTERACTIVE_... │
                          │ - DPAPI / NCrypt    │            │                        │
                          └─────────────────────┘            └────────┬───────────────┘
                                                                      │ COM / LSASS
                                                                      ▼
                                                             ┌──────────────────┐
                                                             │ Winlogon / LSASS │
                                                             └──────────────────┘
```

| Composant            | Langage      | Contexte d'exécution                        | Dépendances clés                            |
|----------------------|--------------|---------------------------------------------|---------------------------------------------|
| `AegisLockSvc`       | C++17 / WinRT| Service Win32 — LocalSystem, session 0      | `bcrypt.lib`, `ncrypt.lib`, `crypt32.lib`, `windowsapp.lib` (WinRT BLE) |
| `AegisLockCredProv`  | C++17 / COM  | Chargée par LogonUI — SYSTEM, session 0     | `credentialprovider.h`, COM, `ntsecapi.h`   |
| Pont Python user     | Python       | App user (session ≥ 1)                      | `pywin32` pour ouvrir le pipe en client     |

Le pont Python n'intervient que lorsque l'app desktop AegisLock veut envoyer
un unlock côté session déjà ouverte (cas marginal). Le chemin nominal est
téléphone → service → CP → LSASS, sans passer par Python.

---

## 3. Flux end-to-end de l'unlock

Cas nominal : utilisateur loin de son PC, PC verrouillé, retour à proximité.

1. PC verrouillé. Winlogon affiche LogonUI. `AegisLockCredProv` est chargé
   par LogonUI (SetUsageScenario = `CPUS_UNLOCK_WORKSTATION`).
2. Le CP ouvre le pipe `\\.\pipe\AegisLockUnlock` en client. Envoie `HELLO`.
   Le service répond `HELLO_ACK(status=0)` si BLE et état crypto sont prêts,
   sinon `HELLO_ACK(status≠0)` → le CP retourne `GetCredentialCount = 0` et
   disparaît de l'écran de verrouillage.
3. Utilisateur clique sur le tile AegisLock (MVP — auto-trigger = v2).
4. CP envoie `NONCE_REQUEST`.
5. Service génère un nonce 32 octets via `BCryptGenRandom` et le pousse au
   téléphone via la caractéristique GATT dédiée (cf. `chiffrement_windows.md`
   §"Flux déverrouillage"). Renvoie le nonce au CP via `NONCE_RESPONSE`
   (purement informatif pour le CP — le service est l'autorité sur le nonce).
6. Téléphone signe `SHA-256(nonce)` avec sa clé privée P-256 (Keystore /
   Secure Enclave) et renvoie `r || s` (64 octets bruts) via BLE.
7. Service vérifie la signature (`BCryptVerifySignature`) contre la clé
   publique téléphone stockée à l'enrôlement. Si KO → `AUTH_FAIL(0x01)`.
8. Service lit `credential.blob` (DPAPI(ECIES(pubKey_phone, mot_de_passe))),
   déchiffre la couche DPAPI puis la couche ECIES. Obtient le mot de passe
   en clair dans un buffer dédié.
9. Service envoie `AUTH_OK(password_utf16_le)` au CP. Zeroize son buffer
   immédiatement (`SecureZeroMemory`).
10. CP reçoit le mdp, construit `KERB_INTERACTIVE_UNLOCK_LOGON` via
    `KerbInteractiveUnlockLogonPack`, le retourne dans `GetSerialization`.
11. Winlogon transmet à LSASS. Session déverrouillée.
12. CP `SecureZeroMemory` sur sa copie du mdp, ferme le pipe.
13. Service ferme l'instance pipe, en rouvre une neuve (cycle suivant).

> Bascule de responsabilité : étapes 5–8 = crypto (`chiffrement_windows.md`).
> Étapes 1–4, 9–13 = IPC (ce document).

---

## 4. Spec du named pipe

| Propriété            | Valeur                                                            |
|----------------------|-------------------------------------------------------------------|
| Chemin               | `\\.\pipe\AegisLockUnlock`                                        |
| Créateur             | Service (`CreateNamedPipeW`)                                      |
| Mode                 | `PIPE_TYPE_MESSAGE \| PIPE_READMODE_MESSAGE`, full duplex         |
| Flags                | `FILE_FLAG_OVERLAPPED` (I/O asynchrone côté service)              |
| Buffers              | 4096 octets in, 4096 octets out                                   |
| Default timeout      | 0 (utiliser `WaitNamedPipe` côté client)                          |
| Instances max        | 1 (PIPE_UNLIMITED_INSTANCES interdit pour MVP)                    |
| ACL (SDDL)           | `D:(A;;GA;;;SY)(D;;GA;;;WD)(D;;GA;;;AU)`                          |

### Décodage SDDL

- `D:` — DACL qui suit.
- `(A;;GA;;;SY)` — Allow, GenericAll, SID `SY` (LocalSystem).
- `(D;;GA;;;WD)` — Deny, GenericAll, SID `WD` (Everyone).
- `(D;;GA;;;AU)` — Deny, GenericAll, SID `AU` (AuthenticatedUsers).

Les entrées Deny sont placées avant Allow par Windows automatiquement ; on
les liste pour expliciter l'intent. Le seul SID qui doit pouvoir
ouvrir/écrire/lire est `S-1-5-18` (LocalSystem). Winlogon et LSASS s'exécutent
sous LocalSystem → couvre le Credential Provider.

### Anti-spoofing côté service

À chaque `ConnectNamedPipe` :

1. `ImpersonateNamedPipeClient(hPipe)`.
2. `OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, TRUE, &hToken)`.
3. `GetTokenInformation(hToken, TokenUser, ...)`.
4. Comparer le SID au SID `S-1-5-18` (construit via
   `CreateWellKnownSid(WinLocalSystemSid)`).
5. `RevertToSelf()` immédiatement.
6. Si mismatch : `DisconnectNamedPipe`, log eventlog severity ERROR avec
   le SID observé, refuser.

L'ACL seule ne suffit pas : un attaquant local peut faire `OpenProcessToken`
sur un process SYSTEM s'il a `SeDebugPrivilege`. La double vérification ACL
+ impersonation rend le chemin de l'attaque concret beaucoup plus étroit.

---

## 5. Protocole de messages TLV

### Format de trame

```
+--------+----------------+-------------------+
| type   | length (BE)    | payload           |
| 1 oct. | 4 octets       | length octets     |
+--------+----------------+-------------------+
```

- `length` est non signé, big-endian, ≤ 4096. Toute valeur > 4096 → l'autre
  bout envoie `ERROR(0x0002)` puis ferme.
- Pas de checksum applicatif : le pipe en mode message garantit l'intégrité
  intra-trame. Le canal lui-même est local, hors réseau.

### Table des types

| Type   | Nom              | Direction     | Payload                                    |
|--------|------------------|---------------|--------------------------------------------|
| `0x01` | `HELLO`          | CP → Svc      | `version (1B)` + `reserved (1B, 0x00)`     |
| `0x02` | `HELLO_ACK`      | Svc → CP      | `version (1B)` + `status (1B)`             |
| `0x10` | `NONCE_REQUEST`  | CP → Svc      | vide                                       |
| `0x11` | `NONCE_RESPONSE` | Svc → CP      | `nonce (32B)`                              |
| `0x20` | `SIGNATURE_INFO` | Svc → CP      | `r‖s (64B)` + `pubkey_thumbprint (8B)`     |
| `0x30` | `AUTH_OK`        | Svc → CP      | `password_len (2B BE)` + `password_utf16le`|
| `0x31` | `AUTH_FAIL`      | Svc → CP      | `reason_code (1B)`                         |
| `0x40` | `ERROR`          | Bidirectionnel| `code (2B BE)` + `msg_utf8 (≤ 256)`        |
| `0x50` | `HEARTBEAT`      | CP → Svc      | vide                                       |
| `0x51` | `HEARTBEAT_ACK`  | Svc → CP      | vide                                       |

### Versionnement

Le champ `version` de `HELLO`/`HELLO_ACK` vaut `0x01` pour le MVP. Tout
changement de format de trame ou de sémantique → incrémenter, et le service
refuse les versions inconnues (`HELLO_ACK(status=0xFF)`).

### Codes `status` (HELLO_ACK)

| Code   | Signification                                       |
|--------|-----------------------------------------------------|
| `0x00` | Prêt                                                |
| `0x01` | BLE indisponible (driver, adapter, autorisations)   |
| `0x02` | Aucun téléphone enrôlé (`pubkey.bin` absent)        |
| `0x03` | Session crypto en cours de rekey                    |
| `0xFF` | Version protocole incompatible                       |

### Codes `reason_code` (AUTH_FAIL)

| Code   | Signification                                       |
|--------|-----------------------------------------------------|
| `0x01` | Signature ECDSA invalide                            |
| `0x02` | Session console mismatch (cf. §10)                  |
| `0x03` | BLE down après start (timeout adapter)              |
| `0x04` | Téléphone hors portée (timeout signature 8 s)       |
| `0x05` | Re-pairing en cours                                 |
| `0x06` | Déchiffrement DPAPI ou ECIES échoué (blob corrompu) |

### Sémantique de `AUTH_OK`

- Le mot de passe est encodé en **UTF-16 LE**, sans BOM, sans terminateur.
- `password_len` est en **octets** (UTF-16 LE → toujours pair).
- Limite stricte : 256 caractères UTF-16 (= 512 octets). Au-delà → service
  refuse à l'enrôlement (couvre 100 % des mots de passe Windows réels).
- Le CP **doit** `SecureZeroMemory(buffer, length)` immédiatement après
  `KerbInteractiveUnlockLogonPack`. Idem côté service après envoi.

### Message non listé / corrompu

Si l'un des deux bouts reçoit un type inconnu ou un message qui dépasse la
limite : `ERROR(code, msg)` puis `DisconnectNamedPipe`. Codes ERROR :

| Code     | Signification                          |
|----------|----------------------------------------|
| `0x0001` | Type de message inconnu                |
| `0x0002` | Longueur invalide (> 4096 ou ≠ attendu)|
| `0x0003` | État protocole invalide (séquencement) |
| `0x0004` | Timeout interne                        |

---

## 6. Credential Provider — Lifecycle

### Scénario unique : `CPUS_UNLOCK_WORKSTATION`

Dans `ICredentialProvider::SetUsageScenario`, retourner `S_OK` uniquement
pour `CPUS_UNLOCK_WORKSTATION`. Pour `LOGON`, `CREDUI`, `CHANGE_PASSWORD` :
retourner `E_NOTIMPL`. Ce CP ne se substitue pas au mot de passe local, il
le complète sur l'écran de verrouillage uniquement.

### Interfaces COM implémentées

| Interface                          | Méthodes obligatoires                                                                 |
|------------------------------------|----------------------------------------------------------------------------------------|
| `ICredentialProvider`              | `SetUsageScenario`, `SetSerialization`, `Advise`, `UnAdvise`, `GetFieldDescriptorCount`, `GetFieldDescriptorAt`, `GetCredentialCount`, `GetCredentialAt` |
| `ICredentialProviderCredential`    | `Advise`, `UnAdvise`, `SetSelected`, `SetDeselected`, `GetFieldState`, `GetStringValue`, `GetBitmapValue`, `GetSubmitButtonValue`, `GetSerialization`, `ReportResult` |

### `GetCredentialCount`

- Tentative `WaitNamedPipe(\\.\pipe\AegisLockUnlock, 200 ms)`.
- Si OK + `HELLO_ACK(status=0x00)` reçu en < 1 s → retourner **1** tile.
- Sinon → retourner **0** tile (l'utilisateur ne voit pas AegisLock, retombe
  sur la pile native). Pas d'écran cassé.

### `GetSerialization`

Séquence sur clic du tile :

1. Envoyer `NONCE_REQUEST`.
2. Attendre `NONCE_RESPONSE` (timeout 10 s).
3. Attendre `AUTH_OK` ou `AUTH_FAIL` (timeout 10 s après NONCE_RESPONSE).
4. Sur `AUTH_OK` : extraire le mdp, appeler `KerbInteractiveUnlockLogonInit`
   + `KerbInteractiveUnlockLogonPack`, remplir `CREDENTIAL_PROVIDER_GET_SERIALIZATION_RESPONSE` :
   - `cpgsr = CPGSR_RETURN_CREDENTIAL_FINISHED`
   - `cs.ulAuthenticationPackage = NegoExtenderPackage` (ou `NTLMSSP`)
   - `cs.clsidCredentialProvider = CLSID_AegisLockCredProv`
   - `cs.cbSerialization` + `cs.rgbSerialization` ← blob `KIUL`
5. Sur `AUTH_FAIL` : remplir un `cpgsr = CPGSR_NO_CREDENTIAL_FINISHED` avec
   un message d'erreur. Le tile se désactive jusqu'au prochain
   `SetSelected`.

### CLSID

À fixer **avant** l'écriture du C++ (immutable une fois en prod). Générer
via `guidgen` ou `New-Guid`, puis le verrouiller dans :

- Le `.rgs` du projet COM.
- `HKLM\SOFTWARE\Classes\CLSID\{CLSID}\InprocServer32`.
- `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{CLSID}`.

### Tile UX

- Icône AegisLock (PNG 128x128 embarqué en ressource).
- Label : `"Déverrouiller via téléphone"`.
- Pas de champ texte visible. Pas de bouton "soumettre" (le `GetSerialization`
  est déclenché par sélection si la séquence est automatique côté MVP).

### Auto-trigger vs clic

- **MVP** : l'utilisateur clique sur le tile → `GetSerialization` part.
- **v2** : sur `SetUsageScenario(CPUS_UNLOCK_WORKSTATION)`, le CP lance la
  séquence en arrière-plan ; si signature OK, il appelle
  `ICredentialProviderEvents::CredentialsChanged` pour pousser le résultat.
  À valider UX (risque : unlock involontaire si téléphone à portée).

---

## 7. Service Windows (AegisLockSvc)

### Caractéristiques

| Propriété             | Valeur                                                    |
|-----------------------|-----------------------------------------------------------|
| Nom Service           | `AegisLockSvc`                                            |
| Type                  | Service Win32 (`SERVICE_WIN32_OWN_PROCESS`)               |
| Start                 | `SERVICE_AUTO_START`                                      |
| Compte                | `LocalSystem` (BLE WinRT + ACL pipe restreint)            |
| Dépendances service   | `BFE` (Base Filtering Engine — pas obligatoire mais ok)   |
| Recovery              | Restart 60 s × 3 sur les 3 premiers échecs / 24 h         |

### Responsabilités

- Maintenir l'état BLE (scanner / advertiser selon protocole final).
- Tenir l'état crypto (clés ECIES dérivées à chaque connexion phone,
  compteur anti-replay AES-GCM, etc.).
- Héberger le pipe `\\.\pipe\AegisLockUnlock` en boucle accept.
- Sur `NONCE_REQUEST` du CP :
  - Générer le nonce.
  - L'envoyer au téléphone via la pile BLE.
  - Attendre la signature (timeout 8 s).
  - Vérifier `BCryptVerifySignature`.
  - Déchiffrer le credential blob (NCrypt + ECIES helpers).
  - Émettre `AUTH_OK` ou `AUTH_FAIL`.

### Diagnostics

- Source eventlog dédiée : `AegisLockSvc`, enregistrée à l'install via
  `EvtRegisterPublisher` (manifest) ou clé legacy
  `HKLM\SYSTEM\CurrentControlSet\Services\EventLog\Application\AegisLockSvc`.
- Niveaux : INFO (start/stop, ACK), WARN (timeout BLE), ERROR (signature
  invalide, blob corrompu, SID mismatch sur le pipe).
- Pas de log du mdp, pas de log de la pubkey en clair. Le thumbprint
  (8 octets de `SHA-256(pubkey)`) suffit pour corréler.

### Recovery

```cmd
sc failure AegisLockSvc reset= 86400 actions= restart/60000/restart/60000/restart/60000
```

Réinit du compteur d'échecs au bout de 24 h. Trois redémarrages espacés de
60 s. Au-delà, abandon : eventlog FATAL, ne bloque pas la session.

---

## 8. Installation / enregistrement

Ordre obligatoire (failure = rollback) :

1. Copier les binaires :
   - `AegisLockSvc.exe` → `%ProgramFiles%\AegisLock\`
   - `AegisLockCredProv.dll` → `%ProgramFiles%\AegisLock\`
2. Enregistrer la DLL CP :
   ```cmd
   regsvr32 /s "%ProgramFiles%\AegisLock\AegisLockCredProv.dll"
   ```
   Ce qui crée :
   - `HKLM\SOFTWARE\Classes\CLSID\{CLSID}\InprocServer32` → path DLL
   - `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{CLSID}` → display name
3. Enregistrer la source eventlog (manifest .man ou clé registre legacy).
4. Créer le service :
   ```cmd
   sc create AegisLockSvc binPath= "\"%ProgramFiles%\AegisLock\AegisLockSvc.exe\"" start= auto obj= LocalSystem DisplayName= "AegisLock Unlock Service"
   sc description AegisLockSvc "Service AegisLock — relais BLE pour deverrouillage par telephone."
   sc failure AegisLockSvc reset= 86400 actions= restart/60000/restart/60000/restart/60000
   ```
5. Démarrer :
   ```cmd
   sc start AegisLockSvc
   ```
6. Optionnel : lancer `EnrollTool.exe` pour stocker `pubkey.bin` et
   `credential.blob` (cf. `chiffrement_windows.md` §"EnrollTool").

### Désinstallation

```cmd
sc stop AegisLockSvc
sc delete AegisLockSvc
regsvr32 /s /u "%ProgramFiles%\AegisLock\AegisLockCredProv.dll"
```

Nettoyer :
- `HKLM\SOFTWARE\Classes\CLSID\{CLSID}`
- `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{CLSID}`
- `HKLM\SYSTEM\CurrentControlSet\Services\EventLog\Application\AegisLockSvc`
- `%LOCALAPPDATA%\AegisLock\` (par utilisateur enrôlé)
- `%ProgramFiles%\AegisLock\`

---

## 9. Sécurité du pipe — durcissement

| Mesure                                      | Effet                                                    |
|---------------------------------------------|----------------------------------------------------------|
| ACL SDDL stricte (§4)                       | Empêche tout client non-SYSTEM d'ouvrir le pipe          |
| `ImpersonateNamedPipeClient` + check SID    | Empêche un binaire SYSTEM compromis non-Winlogon         |
| `PIPE_REJECT_REMOTE_CLIENTS` à la création  | Refuse toute connexion depuis une autre machine          |
| `SecureZeroMemory` systématique sur le mdp  | Évite le résidu mémoire après envoi/réception            |
| Mdp transite en UTF-16 LE binaire           | Évite les artefacts d'encoding/log                       |
| Aucun cache CP du mdp entre deux `Auth_OK`  | Une connexion pipe = un succès, jamais réutilisable      |
| Pas de log applicatif du mdp ni de pubkey   | Eventlog audit-safe                                      |
| `pubkey.bin` lu en `O_READONLY` au start    | Charge en RAM dès le boot, détecte une suppression       |
| `credential.blob` reste DPAPI au repos      | Confidentialité au repos (cf. `chiffrement_windows.md`)  |

### Anti-debugger côté CP (optionnel v2)

- `CheckRemoteDebuggerPresent` avant `KerbInteractiveUnlockLogonPack` → si
  attaché : `AUTH_FAIL` interne, eventlog. À pondérer (tooling légitime).

### Threat model résumé

| Attaquant local                                       | Impact                                  |
|-------------------------------------------------------|-----------------------------------------|
| User non-admin                                        | Aucun accès pipe, aucun accès `pubkey.bin` `LOCALAPPDATA\AegisLock` du voisin |
| Admin local **non SYSTEM**                            | Peut élever via `SeDebugPrivilege` ; mitigé par check SID = `S-1-5-18` strict |
| Téléphone volé non déverrouillé                       | Clé privée inutilisable (Keystore + biométrie)              |
| Téléphone volé déverrouillé                           | **Peut déverrouiller le PC.** Mitigation = biométrie côté app mobile, hors scope IPC |
| Attaquant BLE à portée                                | Capte les commandes chiffrées AES-GCM → inutilisables ; anti-replay sur compteur |

---

## 10. Cas limites

### Multi-session (RDP, Fast User Switching)

- MVP : le service ne sert que la **session console active**.
  - À l'arrivée d'une `NONCE_REQUEST`, le service appelle
    `WTSGetActiveConsoleSessionId`.
  - Il interroge `ProcessIdToSessionId(client_pid)` pour le pipe client.
  - Si mismatch → `AUTH_FAIL(0x02)`.
- v2 : pipe par session console, instances multiples.

### Service crash / pipe disconnect

- CP voit `ReadFile` retourner avec `ERROR_BROKEN_PIPE`.
- CP renvoie `GetCredentialCount = 0`. Le tile disparaît sans bruit. La pile
  native Windows reprend la main → utilisateur tape son mot de passe à la
  main.
- Service redémarre via la policy SCM (§7 Recovery).

### CP appelé hors `CPUS_UNLOCK_WORKSTATION`

- `SetUsageScenario` retourne `E_NOTIMPL`. LogonUI ne charge pas plus loin.

### BLE indisponible

- Au démarrage : `HELLO_ACK(status=0x01)`. CP n'expose pas de tile.
- Pendant un unlock en cours : `AUTH_FAIL(0x03)`. CP affiche message
  d'erreur, désactive le tile pour cette session locked, puis ré-évalue au
  prochain `SetSelected`.

### Téléphone hors portée pendant un challenge

- Timeout 8 s côté service → `AUTH_FAIL(0x04)`.
- CP autorise un re-clic immédiat (pas de cool-down).

### Re-pairing en cours

- Si un nouvel enrôlement tourne (Phase 0 + ECIES Phase 1 simultanés) :
  service répond `AUTH_FAIL(0x05)` jusqu'à fin du rekey.

### Profil itinérant / utilisateur non enrôlé

- Si `pubkey.bin` n'existe pas pour le user courant : `HELLO_ACK(status=0x02)`,
  tile absent. Pas d'erreur visible.

---

## 11. Gestion d'erreurs & timeouts

| Étape                  | Timeout    | Côté qui timeout      | Action                                              |
|------------------------|------------|------------------------|-----------------------------------------------------|
| `WaitNamedPipe`        | 200 ms     | CP                     | `GetCredentialCount = 0`                            |
| `HELLO` → `HELLO_ACK`  | 1 s        | CP                     | `GetCredentialCount = 0`                            |
| `NONCE_RESPONSE`       | 10 s       | CP                     | `ERROR(0x0004)` + ferme + `cpgsr = NO_CREDENTIAL`  |
| Signature BLE          | 8 s        | Service                | `AUTH_FAIL(0x04)`                                   |
| `AUTH_OK/FAIL`         | 10 s       | CP                     | `ERROR(0x0004)` + ferme                             |
| Heartbeat sans réponse | 5 s × 2    | CP                     | Ferme + ré-essaie une fois                          |

Une reconnexion CP est tolérée **une seule fois** (couvre la race
service-start ↔ CP-load au boot). Au-delà, fallback total sur la pile
native.

---

## 12. Roadmap d'implémentation (POC → MVP)

| Étape | Objectif                                                    | Critère de validation                                     |
|-------|-------------------------------------------------------------|-----------------------------------------------------------|
| **P1** | Squelette service C++ qui crée le pipe et logue les accept | Un script `pywin32` côté SYSTEM se connecte et déclenche un log INFO |
| **P2** | CP minimal `GetCredentialCount=1`, mdp en dur dans `GetSerialization` | Unlock manuel d'une VM de test à partir d'un mot de passe codé en dur |
| **P3** | Pipe TLV complet, service répond `AUTH_OK(mdp)` lu d'une clé registre | CP unlock via le pipe au lieu du hardcoded ; eventlog OK  |
| **P4** | Brancher BLE WinRT côté service (scanner + GATT)            | Signature ECDSA réelle vérifiée, capturée Wireshark BLE   |
| **P5** | Brancher ECIES + DPAPI sur la `credential.blob`             | Unlock e2e depuis téléphone, blob jamais en clair sur disque |
| **P6** | Durcissement ACL pipe + impersonation + check SID strict    | Test : compte user limité → refus journalisé              |
| **P7** | Cas limites multi-session, BLE down, timeouts (§10)         | Suite de tests manuelle couvrant chaque code AUTH_FAIL    |
| **P8** | Installer MSI signé (binaires + service + CP + manifest)    | `msiexec /i AegisLock.msi` installe + démarre tout, /uninstall nettoie |

Chaque étape doit livrer un binaire installable et testable indépendamment.
P4 est le jalon le plus risqué (validation `bless`/WinRT et ses limites GATT
côté serveur).

---

## 13. Annexes

### 13.1 Liens internes

- `docs/crypto/chiffrement_windows.md` — crypto Windows (ECDSA, ECIES,
  DPAPI, formats de blobs).
- `docs/crypto/appairage-et-chiffrement.md` — protocole Linux actuel ; sert
  de référence pour la logique BLE Phase 1/2 que le service doit reproduire.
- `docs/crypto/protocole-linux-vs-windows.md` — décision A/B/C non tranchée
  ; ce document ne dépend pas du résultat.
- `src/platform/windows/unlock.py` — pont Python côté app user. À réécrire
  pour qu'il agisse en client du pipe `\\.\pipe\AegisLockUnlock` quand
  l'app user déclenche un unlock (cas marginal, hors écran de
  verrouillage).
- `src/platform/windows/lock.py`, `session.py` — primitives Win32 déjà en
  place côté Python.

### 13.2 Liens externes (à valider avant copie dans le `.md`)

Toujours vérifier les URLs Microsoft Learn avant de les linker (elles bougent).

- `ICredentialProvider` — interface principale (msdn / learn.microsoft.com).
- `KERB_INTERACTIVE_UNLOCK_LOGON` / `KerbInteractiveUnlockLogonPack`.
- `SDDL String Format`.
- `Named Pipe Security and Access Rights`.
- `WTSGetActiveConsoleSessionId`.
- `BCryptVerifySignature`, `BCryptGenRandom`.
- `NCryptOpenStorageProvider` / `NCryptDecrypt`.

### 13.3 Glossaire

| Sigle             | Sens                                                       |
|-------------------|------------------------------------------------------------|
| CP                | Credential Provider (DLL COM côté Winlogon)                |
| LSASS             | Local Security Authority Subsystem Service                 |
| KIUL              | `KERB_INTERACTIVE_UNLOCK_LOGON`                            |
| SDDL              | Security Descriptor Definition Language                    |
| SID `S-1-5-18`    | LocalSystem                                                |
| FUS               | Fast User Switching                                        |
| TLV               | Type-Length-Value (encodage de trame)                      |
