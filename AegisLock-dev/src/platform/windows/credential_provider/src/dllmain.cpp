// AegisLock - dllmain.cpp
// Entry points COM de la DLL Credential Provider.
//
// - DllMain               : init/teardown DLL.
// - DllGetClassObject     : retourne l'IClassFactory pour notre CLSID.
// - DllCanUnloadNow       : permet a COM de decharger la DLL si plus d'objets.
// - DllRegisterServer     : enregistre HKLM\SOFTWARE\Classes\CLSID\{...} +
//                            HKLM\...\Credential Providers\{...}.
// - DllUnregisterServer   : retire les memes cles.
//
// L'enregistrement est fait sans ATL (RegCreateKeyExW direct) pour
// minimiser les dependances de build.

#include <Windows.h>
#include <new>

#include "../include/guids.h"
#include "../include/AegisLockClassFactory.h"

static LONG g_cRef = 0;
static HINSTANCE g_hinstDll = nullptr;

void DllAddRef()  { InterlockedIncrement(&g_cRef); }
void DllRelease() { InterlockedDecrement(&g_cRef); }

BOOL WINAPI DllMain(HINSTANCE hinstDll, DWORD dwReason, LPVOID /*lpvReserved*/)
{
    if (dwReason == DLL_PROCESS_ATTACH)
    {
        g_hinstDll = hinstDll;
        DisableThreadLibraryCalls(hinstDll);
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, void** ppv)
{
    if (ppv == nullptr) return E_POINTER;
    *ppv = nullptr;

    if (!IsEqualCLSID(rclsid, CLSID_AegisLockCredProv))
        return CLASS_E_CLASSNOTAVAILABLE;

    AegisLockClassFactory* pFactory = new (std::nothrow) AegisLockClassFactory();
    if (pFactory == nullptr) return E_OUTOFMEMORY;

    HRESULT hr = pFactory->QueryInterface(riid, ppv);
    pFactory->Release();
    return hr;
}

STDAPI DllCanUnloadNow()
{
    return (g_cRef == 0) ? S_OK : S_FALSE;
}

// --------------------------------------------------------------------------
// Enregistrement registre
// --------------------------------------------------------------------------

static HRESULT WriteRegStringW(HKEY hRoot, LPCWSTR subKey, LPCWSTR valueName, LPCWSTR data)
{
    HKEY hKey = nullptr;
    LONG lr = RegCreateKeyExW(
        hRoot, subKey, 0, nullptr, REG_OPTION_NON_VOLATILE,
        KEY_WRITE | KEY_WOW64_64KEY, nullptr, &hKey, nullptr);
    if (lr != ERROR_SUCCESS) return HRESULT_FROM_WIN32(lr);

    DWORD cbData = static_cast<DWORD>((wcslen(data) + 1) * sizeof(wchar_t));
    lr = RegSetValueExW(
        hKey, valueName, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(data), cbData);
    RegCloseKey(hKey);
    return (lr == ERROR_SUCCESS) ? S_OK : HRESULT_FROM_WIN32(lr);
}

static HRESULT DeleteRegTreeW(HKEY hRoot, LPCWSTR subKey)
{
    LONG lr = RegDeleteTreeW(hRoot, subKey);
    if (lr == ERROR_SUCCESS || lr == ERROR_FILE_NOT_FOUND) return S_OK;
    return HRESULT_FROM_WIN32(lr);
}

STDAPI DllRegisterServer()
{
    if (g_hinstDll == nullptr) return E_UNEXPECTED;

    wchar_t dllPath[MAX_PATH] = {};
    if (GetModuleFileNameW(g_hinstDll, dllPath, MAX_PATH) == 0)
        return HRESULT_FROM_WIN32(GetLastError());

    // 1. HKLM\SOFTWARE\Classes\CLSID\{CLSID}\InprocServer32 -> dllPath
    //    ThreadingModel -> "Apartment"
    HRESULT hr = WriteRegStringW(
        HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Classes\\CLSID\\" CLSID_AEGISLOCK_CREDPROV_STR,
        nullptr,
        AEGISLOCK_CREDPROV_DISPLAY_NAME);
    if (FAILED(hr)) return hr;

    hr = WriteRegStringW(
        HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Classes\\CLSID\\" CLSID_AEGISLOCK_CREDPROV_STR L"\\InprocServer32",
        nullptr, dllPath);
    if (FAILED(hr)) return hr;

    hr = WriteRegStringW(
        HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Classes\\CLSID\\" CLSID_AEGISLOCK_CREDPROV_STR L"\\InprocServer32",
        L"ThreadingModel", L"Apartment");
    if (FAILED(hr)) return hr;

    // 2. HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Authentication\
    //     Credential Providers\{CLSID} -> "AegisLock"
    hr = WriteRegStringW(
        HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Authentication\\"
        L"Credential Providers\\" CLSID_AEGISLOCK_CREDPROV_STR,
        nullptr, AEGISLOCK_CREDPROV_DISPLAY_NAME);
    return hr;
}

STDAPI DllUnregisterServer()
{
    HRESULT hr = DeleteRegTreeW(
        HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Classes\\CLSID\\" CLSID_AEGISLOCK_CREDPROV_STR);
    HRESULT hr2 = DeleteRegTreeW(
        HKEY_LOCAL_MACHINE,
        L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Authentication\\"
        L"Credential Providers\\" CLSID_AEGISLOCK_CREDPROV_STR);
    return FAILED(hr) ? hr : hr2;
}
