// AegisLock - AegisLockProvider.cpp
// Implementation ICredentialProvider.
//
// Comportement P2 (minimal) :
// - SetUsageScenario : accepte CPUS_UNLOCK_WORKSTATION uniquement.
// - GetFieldDescriptorCount : 2 (tile image + label).
// - GetCredentialCount : 1 (toujours, en P2 — pas de check pipe).
// - GetCredentialAt(0) : retourne l'unique AegisLockCredential.
//
// P3+ : GetCredentialCount sondera \\.\pipe\AegisLockUnlock pour decider
// d'exposer 0 ou 1 tile selon la dispo du service.

#include <new>
#include <strsafe.h>
#include "../include/AegisLockProvider.h"
#include "../include/AegisLockCredential.h"

extern void DllAddRef();
extern void DllRelease();

// Descripteurs des champs du tile, ordre fixe (AEGISLOCK_FIELD_ID).
static const CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR g_FieldDescriptors[AFI_NUM_FIELDS] = {
    { AFI_TILE_IMAGE, CPFT_TILE_IMAGE, const_cast<PWSTR>(L"Image"), CPFG_CREDENTIAL_PROVIDER_LOGO },
    { AFI_LARGE_TEXT, CPFT_LARGE_TEXT, const_cast<PWSTR>(L"Label") }
};

AegisLockProvider::AegisLockProvider()
    : _cRef(1), _cpus(CPUS_INVALID), _pCredential(nullptr)
{
    DllAddRef();
}

AegisLockProvider::~AegisLockProvider()
{
    if (_pCredential != nullptr)
    {
        _pCredential->Release();
        _pCredential = nullptr;
    }
    DllRelease();
}

IFACEMETHODIMP AegisLockProvider::QueryInterface(REFIID riid, void** ppv)
{
    if (ppv == nullptr) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_ICredentialProvider))
    {
        *ppv = static_cast<ICredentialProvider*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

IFACEMETHODIMP_(ULONG) AegisLockProvider::AddRef()
{
    return InterlockedIncrement(&_cRef);
}

IFACEMETHODIMP_(ULONG) AegisLockProvider::Release()
{
    LONG c = InterlockedDecrement(&_cRef);
    if (c == 0) delete this;
    return c;
}

IFACEMETHODIMP AegisLockProvider::SetUsageScenario(
    CREDENTIAL_PROVIDER_USAGE_SCENARIO cpus, DWORD /*dwFlags*/)
{
    // AegisLock = deverrouillage uniquement. On ne se substitue pas
    // au logon, au changement de mot de passe, ni a CredUI.
    if (cpus != CPUS_UNLOCK_WORKSTATION) return E_NOTIMPL;

    _cpus = cpus;

    if (_pCredential == nullptr)
    {
        _pCredential = new (std::nothrow) AegisLockCredential();
        if (_pCredential == nullptr) return E_OUTOFMEMORY;

        HRESULT hr = _pCredential->Initialize(
            _cpus, g_FieldDescriptors, AFI_NUM_FIELDS);
        if (FAILED(hr))
        {
            _pCredential->Release();
            _pCredential = nullptr;
            return hr;
        }
    }
    return S_OK;
}

IFACEMETHODIMP AegisLockProvider::SetSerialization(
    const CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION* /*pcpcs*/)
{
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockProvider::Advise(
    ICredentialProviderEvents* /*pcpe*/, UINT_PTR /*upAdviseContext*/)
{
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockProvider::UnAdvise()
{
    return E_NOTIMPL;
}

IFACEMETHODIMP AegisLockProvider::GetFieldDescriptorCount(DWORD* pdwCount)
{
    if (pdwCount == nullptr) return E_POINTER;
    *pdwCount = AFI_NUM_FIELDS;
    return S_OK;
}

IFACEMETHODIMP AegisLockProvider::GetFieldDescriptorAt(
    DWORD dwIndex, CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR** ppcpfd)
{
    if (ppcpfd == nullptr) return E_POINTER;
    *ppcpfd = nullptr;
    if (dwIndex >= AFI_NUM_FIELDS) return E_INVALIDARG;

    // CoTaskMemAlloc -> LogonUI prend ownership et le libere.
    CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR* pcpfd =
        static_cast<CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR*>(
            CoTaskMemAlloc(sizeof(CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR)));
    if (pcpfd == nullptr) return E_OUTOFMEMORY;

    *pcpfd = g_FieldDescriptors[dwIndex];

    // pszLabel doit etre alloue separement via CoTaskMemAlloc / SHStrDupW.
    if (g_FieldDescriptors[dwIndex].pszLabel != nullptr)
    {
        HRESULT hr = SHStrDupW(g_FieldDescriptors[dwIndex].pszLabel, &pcpfd->pszLabel);
        if (FAILED(hr))
        {
            CoTaskMemFree(pcpfd);
            return hr;
        }
    }
    else
    {
        pcpfd->pszLabel = nullptr;
    }
    *ppcpfd = pcpfd;
    return S_OK;
}

IFACEMETHODIMP AegisLockProvider::GetCredentialCount(
    DWORD* pdwCount, DWORD* pdwDefault, BOOL* pbAutoLogonWithDefault)
{
    if (pdwCount == nullptr || pdwDefault == nullptr || pbAutoLogonWithDefault == nullptr)
        return E_POINTER;

    // P2 : un tile toujours, mdp en dur. P3+ : 0 si pipe AegisLockUnlock down.
    *pdwCount = 1;
    *pdwDefault = CREDENTIAL_PROVIDER_NO_DEFAULT;
    *pbAutoLogonWithDefault = FALSE;
    return S_OK;
}

IFACEMETHODIMP AegisLockProvider::GetCredentialAt(
    DWORD dwIndex, ICredentialProviderCredential** ppcpc)
{
    if (ppcpc == nullptr) return E_POINTER;
    *ppcpc = nullptr;
    if (dwIndex != 0 || _pCredential == nullptr) return E_INVALIDARG;

    return _pCredential->QueryInterface(IID_PPV_ARGS(ppcpc));
}
