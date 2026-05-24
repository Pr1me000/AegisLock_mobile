// AegisLock - AegisLockClassFactory.h
// IClassFactory pour creer des instances d'AegisLockProvider.
#pragma once

#include <unknwn.h>
#include <Windows.h>

class AegisLockClassFactory : public IClassFactory
{
public:
    AegisLockClassFactory();

    // IUnknown
    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    IFACEMETHODIMP_(ULONG) AddRef() override;
    IFACEMETHODIMP_(ULONG) Release() override;

    // IClassFactory
    IFACEMETHODIMP CreateInstance(IUnknown* pUnkOuter, REFIID riid, void** ppv) override;
    IFACEMETHODIMP LockServer(BOOL fLock) override;

private:
    virtual ~AegisLockClassFactory();
    LONG _cRef;
};
