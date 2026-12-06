@rem Run by Windows as SYSTEM once setup is done, before the first logon (autounattend.xml copies
@rem it here): setup.ps1, which opens WinRM.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File %WINDIR%\Setup\Scripts\setup.ps1
