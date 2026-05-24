"""
AegisLock — platform/windows/service/winservice.py
Enveloppe Windows Service Framework pour AegisLockSvc.

Module **Windows-only** : importe pywin32. Sur Linux, l'import echouera.

Hierite de win32serviceutil.ServiceFramework. SvcDoRun lance la boucle accept
du pipe (pipe_server.serve_forever) dans le thread principal du service.
SvcStop signale stop_event puis debloque l'accept en cours.

Installation cote Windows :
    python -m src.platform.windows.service install
    python -m src.platform.windows.service start
    python -m src.platform.windows.service stop
    python -m src.platform.windows.service remove

Le service tournera sous l'identite LocalService par defaut — a changer en
LocalSystem via `sc config AegisLockSvc obj= LocalSystem` apres install,
necessaire pour : (1) BLE WinRT, (2) la SDDL stricte du pipe.
"""
from __future__ import annotations

import threading

import servicemanager  # type: ignore[import-not-found]
import win32event  # type: ignore[import-not-found]
import win32service  # type: ignore[import-not-found]
import win32serviceutil  # type: ignore[import-not-found]

from . import pipe_server


class AegisLockService(win32serviceutil.ServiceFramework):
    """Service Windows AegisLockSvc — relais BLE pour deverrouillage."""

    _svc_name_ = "AegisLockSvc"
    _svc_display_name_ = "AegisLock Unlock Service"
    _svc_description_ = (
        "Service AegisLock : relais BLE pour deverrouillage de session par telephone. "
        "Heberge le pipe \\\\.\\pipe\\AegisLockUnlock utilise par le Credential Provider."
    )

    def __init__(self, args: list[str]) -> None:
        win32serviceutil.ServiceFramework.__init__(self, args)
        self._wait_stop = win32event.CreateEvent(None, 0, 0, None)
        self._stop_event = threading.Event()

    def SvcStop(self) -> None:
        self.ReportServiceStatus(win32service.SERVICE_STOP_PENDING)
        self._stop_event.set()
        # Debloque le ConnectNamedPipe en cours en se connectant nous-memes.
        try:
            pipe_server.stop_blocking_accept()
        except Exception as exc:
            servicemanager.LogErrorMsg(f"stop_blocking_accept a echoue : {exc}")
        win32event.SetEvent(self._wait_stop)

    def SvcDoRun(self) -> None:
        servicemanager.LogMsg(
            servicemanager.EVENTLOG_INFORMATION_TYPE,
            servicemanager.PYS_SERVICE_STARTED,
            (self._svc_name_, ""),
        )
        try:
            pipe_server.serve_forever(self._stop_event)
        except Exception as exc:
            servicemanager.LogErrorMsg(f"serve_forever a leve : {exc}")
        finally:
            servicemanager.LogMsg(
                servicemanager.EVENTLOG_INFORMATION_TYPE,
                servicemanager.PYS_SERVICE_STOPPED,
                (self._svc_name_, ""),
            )


__all__ = ["AegisLockService"]
