// AegisLock - guids.h
// CLSID immuable du Credential Provider AegisLock.
//
// ATTENTION : cette valeur est gravee dans le registre Windows
// (HKLM\SOFTWARE\Classes\CLSID\{...} et
//  HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\
//   Credential Providers\{...}). La changer apres un deploiement casse
// l'enregistrement et l'utilisateur ne verra plus le tile AegisLock.
//
// Generee une fois pour toutes le 2026-05-22 via uuid4.
#pragma once

#include <initguid.h>

// {F2FA1C3C-3680-4685-A466-D37A1B35181B}
DEFINE_GUID(CLSID_AegisLockCredProv,
    0xF2FA1C3C, 0x3680, 0x4685,
    0xA4, 0x66, 0xD3, 0x7A, 0x1B, 0x35, 0x18, 0x1B);

#define CLSID_AEGISLOCK_CREDPROV_STR L"{F2FA1C3C-3680-4685-A466-D37A1B35181B}"
#define AEGISLOCK_CREDPROV_DISPLAY_NAME L"AegisLock"
