# AegisLock — Credential Provider (Windows)

DLL Credential Provider C++/COM chargee par LogonUI sur l'ecran de
verrouillage Windows. Expose un tile « Deverrouiller via telephone » qui,
en P2, lit un mot de passe en dur depuis le registre et le soumet a LSASS.

**Jalon courant : P2** — aucun pipe, aucun BLE, aucun crypto. Le but est de
prouver que la pipeline LogonUI → CP → KERB_INTERACTIVE_UNLOCK_LOGON →
LSASS fonctionne. Le pipeline BLE bout-a-bout arrive en P3 et au-dela.

CLSID **immuable** : `{F2FA1C3C-3680-4685-A466-D37A1B35181B}`. Ne **jamais**
le changer apres un deploiement, sous peine de casser tous les
enregistrements registre. Voir `include/guids.h`.

---

## Prerequis (machine Windows)

- Windows 10 22H2 ou Windows 11.
- Visual Studio 2022 (Community ou superieur) avec le workload
  **« Developpement Desktop en C++ »**.
- Windows SDK 10.0.22000 ou superieur (livre avec le workload ci-dessus).
- CMake 3.20+ (livre avec VS 2022 ou via `winget install Kitware.CMake`).
- Droits Administrateur pour l'installation (regsvr32, ecriture HKLM).

> Le build n'a aucune dependance externe (pas de vcpkg, pas de NuGet).
> Tout est dans le SDK Windows.

---

## Build

Depuis un terminal **VS Developer Command Prompt for VS 2022** (sinon
CMake ne trouvera pas `cl.exe`) :

```cmd
cd src\platform\windows\credential_provider
cmake -S . -B build -A x64
cmake --build build --config Release
```

Sortie : `build\Release\AegisLockCredProv.dll`.

---

## Installation (test P2)

1. **Copier la DLL** dans son emplacement final :
   ```cmd
   mkdir "%ProgramFiles%\AegisLock"
   copy /Y build\Release\AegisLockCredProv.dll "%ProgramFiles%\AegisLock\"
   ```

2. **Configurer le mot de passe de test** (le mot de passe Windows de
   l'utilisateur actuel) :
   ```cmd
   reg add "HKLM\SOFTWARE\AegisLock" /v TestPassword /t REG_SZ /d "MonMotDePasse" /f
   ```

3. **Enregistrer la DLL** dans LogonUI :
   ```cmd
   regsvr32 "%ProgramFiles%\AegisLock\AegisLockCredProv.dll"
   ```
   Cela appelle `DllRegisterServer` qui ecrit :
   - `HKLM\SOFTWARE\Classes\CLSID\{F2FA1C3C-...}\InprocServer32` -> chemin DLL
   - `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{F2FA1C3C-...}` -> "AegisLock"

4. **Tester** : Win+L pour verrouiller la session. L'ecran de verrouillage
   doit afficher un tile supplementaire « AegisLock » (icone par defaut
   en P2) a cote du tile natif. Cliquer dessus → cliquer sur le bouton
   submit → la session se deverrouille en utilisant le mot de passe
   stocke dans le registre.

> Le script `install\install.ps1` automatise les etapes 1, 2, 3.

---

## Desinstallation

```cmd
regsvr32 /u "%ProgramFiles%\AegisLock\AegisLockCredProv.dll"
reg delete "HKLM\SOFTWARE\AegisLock" /f
del "%ProgramFiles%\AegisLock\AegisLockCredProv.dll"
```

ou :

```powershell
.\install\uninstall.ps1
```

---

## Architecture (resume)

| Fichier                                | Role                                                     |
|----------------------------------------|----------------------------------------------------------|
| `include/guids.h`                      | CLSID immuable + display name.                           |
| `include/AegisLockClassFactory.h/.cpp` | `IClassFactory` -> instancie `AegisLockProvider`.        |
| `include/AegisLockProvider.h/.cpp`     | `ICredentialProvider` 8 methodes. 1 tile pour UNLOCK.    |
| `include/AegisLockCredential.h/.cpp`   | `ICredentialProviderCredential` 11 methodes + KIUL pack. |
| `src/dllmain.cpp`                      | DllMain + DllGetClassObject + Dll(Un)RegisterServer.     |
| `AegisLockCredProv.def`                | Exports COM.                                             |
| `res/AegisLockCredProv.rc`             | Version info (+ slot pour bitmap tile en P3).            |
| `CMakeLists.txt`                       | Build MSVC x64.                                          |

L'enregistrement utilise des appels `RegCreateKeyExW` directs (pas d'ATL,
pas de `.rgs`) pour eviter d'embarquer ATL juste pour `regsvr32`.

---

## Limitations P2 (a corriger en P3+)

- Mot de passe lu en clair dans HKLM (`reg.exe` le voit). En P3, le mot de
  passe vient du service AegisLockSvc via le named pipe et reste en RAM.
- Pas de bitmap custom — icone par defaut (`CPFG_CREDENTIAL_PROVIDER_LOGO`).
  Voir `res/AegisLockCredProv.rc` pour le slot prepare.
- `GetCredentialCount` retourne toujours 1, meme si le service n'existe pas.
  En P3, on sondera `\\.\pipe\AegisLockUnlock` et on renverra 0 si KO.
- `ReportResult` ne fait rien.
- Pas de `Negotiate` package explicite -> LSASS choisit (suffit pour
  comptes locaux et AD).

## Debug

- Eventlog -> Applications -> rien (P2 ne logue pas vers eventlog, voir
  `OutputDebugStringW` capturables avec **DebugView** de Sysinternals).
- Si le tile n'apparait pas : verifier que la DLL est bien dans
  `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{F2FA1C3C-...}` et que `regsvr32` n'a pas retourne d'erreur.
- Si le tile apparait mais le clic ne fait rien : verifier la valeur
  `TestPassword` et regarder DebugView pour le message
  `[AegisLockCP] _ReadTestPassword a echoue`.
- Si le tile apparait, le clic fonctionne, mais l'unlock echoue :
  c'est probablement un mauvais mot de passe (LSASS rejette). Verifier
  la valeur de `TestPassword` (REG_SZ, sans guillemets superflus).

## Liens vers la spec

- `docs/crypto/communication-windows-unlock.md` — protocole IPC complet.
- `docs/crypto/chiffrement_windows.md` — crypto Windows (P5+).
- `docs/2026-05-21-context.md` — journal P1+P2.
