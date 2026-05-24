# AegisLock - uninstall.ps1
# Desinstallation P2 du Credential Provider AegisLock.
#
# Prerequis : Powershell en mode Administrateur.

$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole] 'Administrator')) {
    throw "Ce script doit etre lance en tant qu'Administrateur."
}

$installDir = Join-Path $env:ProgramFiles 'AegisLock'
$dll = Join-Path $installDir 'AegisLockCredProv.dll'

if (Test-Path $dll) {
    & regsvr32.exe /u /s $dll
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "regsvr32 /u a echoue (code $LASTEXITCODE) — nettoyage manuel possible."
    } else {
        Write-Host "regsvr32 /u OK : $dll"
    }
    Remove-Item -Force $dll
    Write-Host "Supprime : $dll"
} else {
    Write-Host "DLL deja absente : $dll"
}

# Nettoyage HKLM\SOFTWARE\AegisLock (mot de passe de test).
if (Test-Path 'HKLM:\SOFTWARE\AegisLock') {
    Remove-Item -Recurse -Force 'HKLM:\SOFTWARE\AegisLock'
    Write-Host "Supprime : HKLM:\SOFTWARE\AegisLock"
}

# Sanity-check : retirer les cles manuelles si regsvr32 /u a echoue.
$clsidPath = 'HKLM:\SOFTWARE\Classes\CLSID\{F2FA1C3C-3680-4685-A466-D37A1B35181B}'
if (Test-Path $clsidPath) {
    Remove-Item -Recurse -Force $clsidPath
    Write-Host "Supprime : $clsidPath"
}

$cpPath = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\Credential Providers\{F2FA1C3C-3680-4685-A466-D37A1B35181B}'
if (Test-Path $cpPath) {
    Remove-Item -Recurse -Force $cpPath
    Write-Host "Supprime : $cpPath"
}

# Supprime le dossier si vide.
if ((Test-Path $installDir) -and -not (Get-ChildItem $installDir)) {
    Remove-Item -Force $installDir
    Write-Host "Supprime : $installDir"
}

Write-Host ""
Write-Host "Desinstallation P2 terminee."
