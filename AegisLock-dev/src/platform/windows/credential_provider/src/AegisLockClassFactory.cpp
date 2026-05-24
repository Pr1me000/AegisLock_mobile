// AegisLock - AegisLockClassFactory.cpp
// Implementation IClassFactory : instancie un AegisLockProvider.

#include <new>
#include "../include/AegisLockClassFactory.h"
#include "../include/AegisLockProvider.h"

extern void DllAddRef();
extern void DllRelease();

AegisLockClassFactory::AegisLockClassFactory() : _cRef(1)
{
    DllAddRef();
}

AegisLockClassFactory::~AegisLockClassFactory()
{
    DllRelease();
}

IFACEMETHODIMP AegisLockClassFactory::QueryInterface(REFIID riid, void** ppv)
{
    if (ppv == nullptr) return E_POINTER;
    if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IClassFactory))
    {
        *ppv = static_cast<IClassFactory*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

IFACEMETHODIMP_(ULONG) AegisLockClassFactory::AddRef()
{
    return InterlockedIncrement(&_cRef);
}

IFACEMETHODIMP_(ULONG) AegisLockClassFactory::Release()
{
    LONG c = InterlockedDecrement(&_cRef);
    if (c == 0) delete this;
    return c;
}

IFACEMETHODIMP AegisLockClassFactory::CreateInstance(
    IUnknown* pUnkOuter, REFIID riid, void** ppv)
{
    if (ppv == nullptr) return E_POINTER;
    *ppv = nullptr;
    if (pUnkOuter != nullptr) return CLASS_E_NOAGGREGATION;

    AegisLockProvider* pProvider = new (std::nothrow) AegisLockProvider();
    if (pProvider == nullptr) return E_OUTOFMEMORY;

    HRESULT hr = pProvider->QueryInterface(riid, ppv);
    pProvider->Release();
    return hr;
}

IFACEMETHODIMP AegisLockClassFactory::LockServer(BOOL fLock)
{
    if (fLock) DllAddRef();
    else       DllRelease();
    return S_OK;
}
