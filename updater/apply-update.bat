@echo off
rem OCR by Mori updater - shipped INSIDE the release payload (updater\apply-update.bat)
rem so the NEW version's updater runs, not the old running version's.
rem Args: %~1 payload dir  %~2 staging dir  %~3 install dir  %~4 log file
rem       %~5 app pid      %~6 backend pid  %~7 run id
chcp 65001 >nul
rem Never run with cwd inside the install folder: that locks the rename swap.
cd /d %TEMP%
set "PAYLOAD=%~1"
set "STAGING=%~2"
set "INSTALL=%~3"
set "LOG=%~4"
set "APP_PID=%~5"
set "BACKEND_PID=%~6"
set "RUN_ID=%~7"
rem First real action: prove we started (backend waits for this marker
rem before letting the UI exit).
echo %DATE% %TIME% updater started %RUN_ID% (payload updater) >> "%LOG%"
setlocal DisableDelayedExpansion
title OCR by Mori - update
for %%I in ("%INSTALL%") do set "PARENT=%%~dpI"
for %%I in ("%INSTALL%") do set "LEAF=%%~nxI"
set "INCOMING=%PARENT%%LEAF%.incoming"
set "BACKUP=%PARENT%%LEAF%.backup"
echo Updating OCR by Mori, please wait...
echo %DATE% %TIME% waiting for app exit >> "%LOG%"
call :wait_pid %APP_PID%
call :wait_pid %BACKEND_PID%
timeout /t 1 /nobreak >nul
rem App/backend PIDs may exit while a child/remnant still locks the
rem install folder. Force-kill remaining app/backend processes, then
rem wait until none remain before copying/swapping.
echo %DATE% %TIME% closing remaining app processes >> "%LOG%"
taskkill /IM "OCR by Mori.exe" /F >nul 2>&1
taskkill /IM "ocr-backend.exe" /F >nul 2>&1
set /a TRIES=0
:wait_none
tasklist /FI "IMAGENAME eq OCR by Mori.exe" /NH 2>nul | find /I "OCR by Mori.exe" >nul
if not errorlevel 1 goto still_running
tasklist /FI "IMAGENAME eq ocr-backend.exe" /NH 2>nul | find /I "ocr-backend.exe" >nul
if errorlevel 1 goto none_running
:still_running
set /a TRIES+=1
if %TRIES% GEQ 30 goto swap_failed
taskkill /IM "OCR by Mori.exe" /F >nul 2>&1
taskkill /IM "ocr-backend.exe" /F >nul 2>&1
timeout /t 1 /nobreak >nul
goto wait_none
:none_running
timeout /t 1 /nobreak >nul
echo %DATE% %TIME% copying new version >> "%LOG%"
if exist "%INCOMING%" rmdir /s /q "%INCOMING%"
robocopy "%PAYLOAD%" "%INCOMING%" /E /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto copy_failed
if not exist "%INCOMING%\OCR by Mori.exe" goto copy_failed
if exist "%BACKUP%" rmdir /s /q "%BACKUP%"
set /a TRIES=0
:swap_old
move "%INSTALL%" "%BACKUP%" >nul 2>&1
if not errorlevel 1 goto swapped_old
set /a TRIES+=1
if %TRIES% GEQ 30 goto swap_failed
timeout /t 1 /nobreak >nul
goto swap_old
:swapped_old
move "%INCOMING%" "%INSTALL%" >nul 2>&1
if not errorlevel 1 goto swapped_new
move "%BACKUP%" "%INSTALL%" >nul 2>&1
goto swap_failed
:swapped_new
echo %DATE% %TIME% update applied >> "%LOG%"
rem Strip Mark-of-the-Web so SmartScreen does not prompt.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath $env:INSTALL -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue" >nul 2>&1
start "" /D "%INSTALL%" "%INSTALL%\OCR by Mori.exe"
rmdir /s /q "%STAGING%" >nul 2>&1
goto cleanup
:copy_failed
echo %DATE% %TIME% update failed: copy >> "%LOG%"
echo Update failed while copying files. The old version will reopen.
goto relaunch_old
:swap_failed
echo %DATE% %TIME% update failed: swap >> "%LOG%"
tasklist /FI "IMAGENAME eq OCR by Mori.exe" >> "%LOG%" 2>&1
tasklist /FI "IMAGENAME eq ocr-backend.exe" >> "%LOG%" 2>&1
echo Update failed while replacing files. The old version will reopen.
:relaunch_old
if exist "%INSTALL%\OCR by Mori.exe" start "" /D "%INSTALL%" "%INSTALL%\OCR by Mori.exe"
pause
:cleanup
(goto) 2>nul & del "%~f0"
rem ---- subroutine: wait for one pid (0/empty = skip) ----
:wait_pid
if "%~1"=="" goto :eof
if "%~1"=="0" goto :eof
set /a WTRIES=0
:wait_pid_loop
tasklist /FI "PID eq %~1" /NH 2>nul | find "%~1" >nul
if errorlevel 1 goto :eof
set /a WTRIES+=1
if %WTRIES% GEQ 120 goto :eof
timeout /t 1 /nobreak >nul
goto wait_pid_loop
