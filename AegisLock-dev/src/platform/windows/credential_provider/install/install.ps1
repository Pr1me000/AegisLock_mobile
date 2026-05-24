# AegisLock - install.ps1
# Installation P2 du Credential Provider AegisLock.
#
# Prerequis :
# - Powershell en mode Administrateur.
# - La DLL doit etre buildee : ../build/Release/AegisLockCredProv.dll
# - Parametre -TestPassword : mot de passe Windows de l'utilisateur courant.
#
# Usage :
#   .\install.ps1 -TestPassword 'MonMotDePasse'

param(
    [Parameter(Mandatory = $true)]
    [string] $TestPassword
)

$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal] `
    [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole] 'Administrator')) {
    throw "Ce script doit etre lance en tant qu'Administrateur."
}

$root = Split-Path -Parent $PSScriptRoot
$dll  = Join-Path $root 'build\Release\AegisLockCredProv.dll'
if (-not (Test-Path $dll)) {
    throw "DLL introuvable : $dll. Construire d'abord avec cmake --build."
}

$installDir = Join-Path $env:ProgramFiles 'AegisLock'
New-Item -ItemType Directory -Force -Path $installDir | Out-Null
Copy-Item -Force -Path $dll -Destination $installDir
Write-Host "Copie : $dll -> $installDir"

# Enregistrement de la DLL (DllRegisterServer).
$installedDll = Join-Path $installDir 'AegisLockCredProv.dll'
& regsvr32.exe /s $installedDll
if ($LASTEXITCODE -ne 0) {
    throw "regsvr32 a echoue (code $LASTEXITCODE)"
}
Write-Host "regsvr32 OK : $installedDll"

# Mot de passe de test (HKLM\SOFTWARE\AegisLock\TestPassword).
New-Item -Force -Path 'HKLM:\SOFTWARE\AegisLock' | Out-Null
Set-ItemProperty -Path 'HKLM:\SOFTWARE\AegisLock' `
    -Name 'TestPassword' -Value $TestPassword
Write-Host "HKLM:\SOFTWARE\AegisLock\TestPassword ecrit (REG_SZ)."

Write-Host ""
Write-Host "Installation P2 terminee."
Write-Host "Test : Win+L puis cliquer le tile AegisLock."
