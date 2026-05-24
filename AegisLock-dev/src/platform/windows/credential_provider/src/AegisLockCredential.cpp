// AegisLock - AegisLockCredential.cpp
// Implementation ICredentialProviderCredential.
//
// P2 (jalon courant) :
// - GetSerialization lit le mot de passe depuis HKLM\SOFTWARE\AegisLock
//   valeur "TestPassword" (REG_SZ), recupere user/domain via WTS,
//   construit un KERB_INTERACTIVE_UNLOCK_LOGON et le serialise pour LSASS.
// - SecureZeroMemory applique au buffer mdp immediatement apres le pack.
//
// P3+ : remplacer _ReadTestPassword par un appel client TLV vers
// \\.\pipe\AegisLockUnlock (NONCE_REQUEST -> AUTH_OK(password)).

#include <Windows.h>
#include <ntsecapi.h>
#include <wtsapi32.h>
#include <strsafe.h>
#include <new>

#include "../include/AegisLockCredential.h"

extern void DllAddRef();
extern void DllRelease();

namespace
{
    // Texte affiche sous l'icone du tile.
    constexpr PCWSTR kTileLabel = L"Deverrouiller via telephone";

    // Cle/valeur registre lue en P2 (mdp en dur).
    constexpr PCWSTR kRegSubKey = L"SOFTWARE\\AegisLock";
    constexpr PCWSTR kRegValueName = L"TestPassword";

    // Init de UNICODE_STRING a partir d'un PWSTR (sans realloc).
    void InitUnicodeString(UNICODE_STRING* dst, PWSTR src)
    {
        const size_t len = (src != nullptr) ? wcslen(src) : 0;
        dst->Length = static_cast<USHORT>(len * sizeof(wchar_t));
        dst->MaximumLength = dst->Length;
        dst->Buffer = src;
    }

    // Reproduit KerbInteractiveUnlockLogonInit du SDK sample.
    HRESULT KerbInteractiveUnlockLogonInit(
        PWSTR pwzDomain, PWSTR pwzUser, PWSTR pwzPassword,
        CREDENTIAL_PROVIDER_USAGE_SCENARIO cpus,
        KERB_INTERACTIVE_UNLOCK_LOGON* pkiul)
    {
        KERB_INTERACTIVE_UNLOCK_LOGON kiul = {};
        KERB_INTERACTIVE_LOGON* pkil = &kiul.Logon;

        pkil->MessageType = (cpus == CPUS_UNLOCK_WORKSTATION)
            ? KerbWorkstationUnlockLogon
            : KerbInteractiveLogon;

        InitUnicodeString(&pkil->LogonDomainName, pwzDomain);
        InitUnicodeString(&pkil->UserName, pwzUser);
        InitUnicodeString(&pkil->Password, pwzPassword);

        *pkiul = kiul;
        return S_OK;
    }

    // Reproduit KerbInteractiveUnlockLogonPack du SDK sample.
    // Pointeurs internes stockes comme offsets relatifs au debut du buffer
    // (LSASS les rebase a la lecture).
    HRESULT KerbInteractiveUnlockLogonPack(
        const KERB_INTERACTIVE_UNLOCK_LOGON& kiulIn,
        BYTE** ppbPacked, DWORD* pcbPacked)
    {
        const KERB_INTERACTIVE_LOGON& kil = kiulIn.Logon;
        const DWORD cbDomain = kil.LogonDomainName.Length;
        const DWORD cbUser   = kil.UserName.Length;
        const DWORD cbPwd    = kil.Password.Length;
        const DWORD cbTotal =
            sizeof(KERB_INTERACTIVE_UNLOCK_LOGON) + cbDomain + cbUser + cbPwd;

        BYTE* pb = static_cast<BYTE*>(CoTaskMemAlloc(cbTotal));
        if (pb == nullptr) return E_OUTOFMEMORY;

        KERB_INTERACTIVE_UNLOCK_LOGON* pkiul =
            reinterpret_cast<KERB_INTERACTIVE_UNLOCK_LOGON*>(pb);
        *pkiul = kiulIn;

        BYTE* pbCursor = pb + sizeof(KERB_INTERACTIVE_UNLOCK_LOGON);

        if (cbDomain > 0)
            memcpy(pbCursor, kil.LogonDomainName.Buffer, cbDomain);
        pkiul->Logon.LogonDomainName.Buffer =
            reinterpret_cast<PWSTR>(pbCursor - pb);
        pbCursor += cbDomain;

        if (cbUser > 0)
            memcpy(pbCursor, kil.UserName.Buffer, cbUser);
        pkiul->Logon.UserName.Buffer = reinterpret_cast<PWSTR>(pbCursor - pb);
        pbCursor += cbUser;

        if (cbPwd > 0)
            memcpy(pbCursor, kil.Password.Buffer, cbPwd);
        pkiul->Logon.Password.Buffer = reinterpret_cast<PWSTR>(pbCursor - pb);

        *ppbPacked = pb;
        *pcbPacked = cbTotal;
        return S_OK;
    }
}

// --------------------------------------------------------------------------
// Construction
// --------------------------------------------------------------------------

AegisLockCredential::AegisLockCredential() : _cRef(1), _cpus(CPUS_INVALID)
{
    DllAddRef();
}

AegisLockCredential::~AegisLockCredential()
{
    DllRelease();
}

HRESULT AegisLockCredential::Initialize(
    CREDENTIAL_PROVIDER_USAGE_SCENARIO cpus,
    const CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR* /*rgcpfd*/,
    DWORD /*dwFieldCount*/)
{
    _cpus = cpus;
    return S_OK;
}

// --------------------------------------------------------------------------
// IUnknown
// --------------------------------------------------------------------------

IFACEMETHODIMP AegisLockCredential::QueryInterface(REFIID riid, void** ppv)
{
    if (ppv == nullptr) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) ||
        IsEqualIID(riid, IID_ICredentialProviderCredential))
    {
        *ppv = static_cast<ICredentialProviderCredential*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

IFACEMETHODIMP_(ULONG) AegisLockCredential::AddRef()
{
    return InterlockedIncrement(&_cRef);
}

IFACEMETHODIMP_(ULONG) AegisLockCredential::Release()
{
    LONG c = InterlockedDecrement(&_cRef);
    if (c == 0) delete this;
    return c;
}

// --------------------------------------------------------------------------
// ICredentialProviderCredential
// --------------------------------------------------------------------------

IFACEMETHODIMP AegisLockCredential::Advise(
    ICredentialProviderCredentialEvents* /*pcpce*/) { return S_OK; }

IFACEMETHODIMP AegisLockCredential::UnAdvise() { return S_OK; }

IFACEMETHODIMP AegisLockCredential::SetSelected(BOOL* pbAutoLogon)
{
    // En P2 : pas d'auto-logon, l'utilisateur clique le tile puis le bouton
    // submit. P3+ : passer a TRUE quand le service confirme AUTH_OK.
    if (pbAutoLogon != nullptr) *pbAutoLogon = FALSE;
    return S_OK;
}

IFACEMETHODIMP AegisLockCredential::SetDeselected() { return S_OK; }

IFACEMETHODIMP AegisLockCredential::GetFieldState(
    DWORD dwFieldID,
    CREDENTIAL_PROVIDER_FIELD_STATE* pcpfs,
    CREDENTIAL_PROVIDER_FIELD_INTERACTIVE_STATE* pcpfis)
{
    if (pcpfs == nullptr || pcpfis == nullptr) return E_POINTER;

    switch (dwFieldID)
    {
    case AFI_TILE_IMAGE:
        *pcpfs = CPFS_DISPLAY_IN_BOTH;
        *pcpfis = CPFIS_NONE;
        return S_OK;
    case AFI_LARGE_TEXT:
        *pcpfs = CPFS_DISPLAY_IN_BOTH;
        *pcpfis = CPFIS_NONE;
        return S_OK;
    default:
        return E_INVALIDARG;
    }
}

IFACEMETHODIMP AegisLockCredential::GetStringValue(DWORD dwFieldID, PWSTR* ppwsz)
{
    if (ppwsz == nullptr) return E_POINTER;
    *ppwsz = nullptr;
    if (dwFieldID == AFI_LARGE_TEXT)
        return SHStrDupW(kTileLabel, ppwsz);
    return E_INVALIDARG;
}

IFACEMETHODIMP AegisLockCredential::GetBitmapValue(DWORD dwFieldID, HBITMAP* phbmp)
{
    if (phbmp == nullptr) return E_POINTER;
    *phbmp = nullptr;
    if (dwFieldID != AFI_TILE_IMAGE) return E_INVALIDARG;

    // P2 : pas de bitmap custom — LogonUI affichera l'icone par defaut
    // (CPFG_CREDENTIAL_PROVIDER_LOGO). P3+ : LoadImage depuis IDB_TILE.
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockCredential::GetCheckboxValue(
    DWORD /*dwFieldID*/, BOOL* /*pbChecked*/, PWSTR* /*ppwszLabel*/)
{
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockCredential::GetSubmitButtonValue(
    DWORD /*dwFieldID*/, DWORD* /*pdwAdjacentTo*/) { return E_NOTIMPL; }

IFACEMETHODIMP AegisLockCredential::GetComboBoxValueCount(
    DWORD /*dwFieldID*/, DWORD* /*pcItems*/, DWORD* /*pdwSelectedItem*/) { return E_NOTIMPL; }

IFACEMETHODIMP AegisLockCredential::GetComboBoxValueAt(
    DWORD /*dwFieldID*/, DWORD /*dwItem*/, PWSTR* /*ppwszItem*/) { return E_NOTIMPL; }

IFACEMETHODIMP AegisLockCredential::SetStringValue(DWORD /*dwFieldID*/, PCWSTR /*pwz*/)
{
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockCredential::SetCheckboxValue(DWORD /*dwFieldID*/, BOOL /*bChecked*/)
{
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockCredential::SetComboBoxSelectedValue(
    DWORD /*dwFieldID*/, DWORD /*dwSelectedItem*/) { return E_NOTIMPL; }

IFACEMETHODIMP AegisLockCredential::CommandLinkClicked(DWORD /*dwFieldID*/) { return E_NOTIMPL; }

// --------------------------------------------------------------------------
// GetSerialization — cœur du jalon P2
// --------------------------------------------------------------------------

HRESULT AegisLockCredential::_ReadTestPassword(PWSTR* ppwszPassword)
{
    if (ppwszPassword == nullptr) return E_POINTER;
    *ppwszPassword = nullptr;

    DWORD cbData = 0;
    LONG lr = RegGetValueW(
        HKEY_LOCAL_MACHINE, kRegSubKey, kRegValueName,
        RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
        nullptr, nullptr, &cbData);
    if (lr != ERROR_SUCCESS) return HRESULT_FROM_WIN32(lr);

    PWSTR pwz = static_cast<PWSTR>(CoTaskMemAlloc(cbData));
    if (pwz == nullptr) return E_OUTOFMEMORY;

    lr = RegGetValueW(
        HKEY_LOCAL_MACHINE, kRegSubKey, kRegValueName,
        RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY,
        nullptr, pwz, &cbData);
    if (lr != ERROR_SUCCESS)
    {
        CoTaskMemFree(pwz);
        return HRESULT_FROM_WIN32(lr);
    }

    *ppwszPassword = pwz;
    return S_OK;
}

HRESULT AegisLockCredential::_GetCurrentUserAndDomain(
    PWSTR* ppwszDomain, PWSTR* ppwszUser)
{
    if (ppwszDomain == nullptr || ppwszUser == nullptr) return E_POINTER;
    *ppwszDomain = nullptr;
    *ppwszUser = nullptr;

    DWORD sessionId = WTSGetActiveConsoleSessionId();
    if (sessionId == 0xFFFFFFFF) return HRESULT_FROM_WIN32(ERROR_NO_TOKEN);

    LPWSTR pwzUser = nullptr;
    DWORD cbUser = 0;
    if (!WTSQuerySessionInformationW(
            WTS_CURRENT_SERVER_HANDLE, sessionId, WTSUserName,
            &pwzUser, &cbUser))
        return HRESULT_FROM_WIN32(GetLastError());

    LPWSTR pwzDomain = nullptr;
    DWORD cbDomain = 0;
    if (!WTSQuerySessionInformationW(
            WTS_CURRENT_SERVER_HANDLE, sessionId, WTSDomainName,
            &pwzDomain, &cbDomain))
    {
        DWORD err = GetLastError();
        WTSFreeMemory(pwzUser);
        return HRESULT_FROM_WIN32(err);
    }

    HRESULT hr = SHStrDupW(pwzUser, ppwszUser);
    if (SUCCEEDED(hr))
        hr = SHStrDupW(pwzDomain, ppwszDomain);

    WTSFreeMemory(pwzUser);
    WTSFreeMemory(pwzDomain);

    if (FAILED(hr))
    {
        if (*ppwszUser   != nullptr) { CoTaskMemFree(*ppwszUser);   *ppwszUser = nullptr; }
        if (*ppwszDomain != nullptr) { CoTaskMemFree(*ppwszDomain); *ppwszDomain = nullptr; }
    }
    return hr;
}

IFACEMETHODIMP AegisLockCredential::GetSerialization(
    CREDENTIAL_PROVIDER_GET_SERIALIZATION_RESPONSE* pcpgsr,
    CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION* pcpcs,
    PWSTR* ppwszOptionalStatusText,
    CREDENTIAL_PROVIDER_STATUS_ICON* pcpsiOptionalStatusIcon)
{
    if (pcpgsr == nullptr || pcpcs == nullptr) return E_POINTER;
    if (ppwszOptionalStatusText != nullptr)     *ppwszOptionalStatusText = nullptr;
    if (pcpsiOptionalStatusIcon != nullptr)     *pcpsiOptionalStatusIcon = CPSI_NONE;

    // Toutes les ressources declarees au debut pour permettre un cleanup
    // unique en fin de fonction (sans goto qui traverserait une init C++).
    PWSTR pwzPassword = nullptr;
    PWSTR pwzDomain = nullptr;
    PWSTR pwzUser = nullptr;
    BYTE* pbPacked = nullptr;
    DWORD cbPacked = 0;
    KERB_INTERACTIVE_UNLOCK_LOGON kiul = {};
    HRESULT hr = S_OK;

    do
    {
        hr = _ReadTestPassword(&pwzPassword);
        if (FAILED(hr))
        {
            OutputDebugStringW(
                L"[AegisLockCP] _ReadTestPassword a echoue "
                L"(HKLM\\SOFTWARE\\AegisLock\\TestPassword manquant ?)\n");
            *pcpgsr = CPGSR_NO_CREDENTIAL_FINISHED;
            hr = S_OK;
            break;
        }

        hr = _GetCurrentUserAndDomain(&pwzDomain, &pwzUser);
        if (FAILED(hr)) break;

        hr = KerbInteractiveUnlockLogonInit(
            pwzDomain, pwzUser, pwzPassword, _cpus, &kiul);
        if (FAILED(hr)) break;

        hr = KerbInteractiveUnlockLogonPack(kiul, &pbPacked, &cbPacked);
        if (FAILED(hr)) break;

        // ulAuthenticationPackage = 0 -> LogonUI laisse LSASS choisir
        // entre Negotiate / Kerberos / NTLM. Suffisant pour MVP.
        pcpcs->ulAuthenticationPackage = 0;
        pcpcs->clsidCredentialProvider = CLSID_AegisLockCredProv;
        pcpcs->cbSerialization = cbPacked;
        pcpcs->rgbSerialization = pbPacked;
        pbPacked = nullptr;  // ownership transfere a LogonUI

        *pcpgsr = CPGSR_RETURN_CREDENTIAL_FINISHED;
        hr = S_OK;
    } while (false);

    if (pwzPassword != nullptr)
    {
        SecureZeroMemory(pwzPassword, wcslen(pwzPassword) * sizeof(wchar_t));
        CoTaskMemFree(pwzPassword);
    }
    if (pwzDomain != nullptr) CoTaskMemFree(pwzDomain);
    if (pwzUser   != nullptr) CoTaskMemFree(pwzUser);
    if (pbPacked  != nullptr)
    {
        SecureZeroMemory(pbPacked, cbPacked);
        CoTaskMemFree(pbPacked);
    }
    return hr;
}

IFACEMETHODIMP AegisLockCredential::ReportResult(
    NTSTATUS /*ntsStatus*/,
    NTSTATUS /*ntsSubstatus*/,
    PWSTR* ppwszOptionalStatusText,
    CREDENTIAL_PROVIDER_STATUS_ICON* pcpsiOptionalStatusIcon)
{
    if (ppwszOptionalStatusText != nullptr) *ppwszOptionalStatusText = nullptr;
    if (pcpsiOptionalStatusIcon != nullptr) *pcpsiOptionalStatusIcon = CPSI_NONE;
    return E_NOTIMPL;
}
