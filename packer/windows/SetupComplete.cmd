@rem Run by Windows as SYSTEM once setup is done, before the first logon (autounattend.xml copies
@rem it here): setup.ps1, which opens WinRM, started as a SYSTEM task of its own and not waited for.
@rem Windows finishes setup only once this script returns: setup.ps1 run here, on VirtualBox, held
@rem it at "Finalizing your settings" for good, with no logon and no desktop to show how far it got.
@rem The task runs at startup too, until setup.ps1 deletes it, in case Windows restarts first.
schtasks /create /tn isoloom-setup /ru SYSTEM /rl HIGHEST /sc onstart /f /tr "powershell.exe -NoProfile -ExecutionPolicy Bypass -File %WINDIR%\Setup\Scripts\setup.ps1"
schtasks /run /tn isoloom-setup
