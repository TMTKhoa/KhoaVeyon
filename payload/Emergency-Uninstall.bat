@echo off
setlocal EnableDelayedExpansion
REM ============================================================================
REM  Emergency-Uninstall.bat - cong tac khan cap tren MAY HOC SINH (khong can may giao vien, khong can Agent)
REM    Emergency-Uninstall.bat soft    tat moi han che va dung Agent (giu lai de bat lai)
REM    Emergency-Uninstall.bat hard    go han KhoaVeyon (Veyon van con)
REM    Emergency-Uninstall.bat resume  bat lai Agent sau khi "soft" (khong can ma)
REM  Can chay bang quyen quan tri. soft/hard hoi MA CUU HO: giao vien tao o trang Tu dong > "Ma cuu ho".
REM  Ma rieng cho tung may va tung che do, co hieu luc trong ngay. Hoc sinh khong tu tinh duoc vi ma
REM  dua tren khoa Agent (chi SYSTEM/Admin doc duoc agent.cfg).
REM ============================================================================
set "WHAT=%~1"
if /i not "%WHAT%"=="soft" if /i not "%WHAT%"=="hard" if /i not "%WHAT%"=="resume" (
  echo Cach dung: Emergency-Uninstall.bat soft^|hard^|resume
  exit /b 1
)
fltmc >nul 2>&1
if errorlevel 1 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%WHAT%' -Verb RunAs"
  exit /b
)
set "KVLOG=C:\cmd\KhoaVeyonUninstall.log"
set "SVC=C:\cmd\KhoaVeyonServices.bat"
if /i "%WHAT%"=="resume" (
  sc config KhoaVeyonAutoLog start= auto >nul 2>&1
  sc start KhoaVeyonAutoLog >nul 2>&1
  echo %DATE% %TIME% %COMPUTERNAME% emergency resume>> "%KVLOG%"
  echo Da bat lai Agent. May giao vien se dieu khien lai.
  pause
  exit /b 0
)
REM --- kiem tra ma cuu ho ---
set "KVCFG=%ProgramFiles%\KhoaVeyon\agent.cfg"
set "KV_WHAT=%WHAT%"
set "KV_TRY=0"
if not exist "%KVCFG%" (
  echo Khong thay agent.cfg nen khong co khoa de kiem tra ma: cho phep chay khong can ma.
  goto CODEOK
)
:ASK
set "KV_CODE="
set /p "KV_CODE=Nhap ma cuu ho (dang 1234-5678): "
powershell -NoProfile -ExecutionPolicy Bypass -Command "$c=@{}; Get-Content -LiteralPath $env:KVCFG | ForEach-Object { $p=$_.Split('=',2); if($p.Length -eq 2){$c[$p[0].Trim()]=$p[1].Trim()} }; $tok=$c['token']; if(-not $tok){ exit 3 }; $in=($env:KV_CODE -replace '[^0-9]',''); foreach($d in 0,-1){ $day=(Get-Date).AddDays($d).ToString('yyyyMMdd'); $h=New-Object Security.Cryptography.HMACSHA256 (,[Text.Encoding]::ASCII.GetBytes($tok)); $m=$h.ComputeHash([Text.Encoding]::UTF8.GetBytes(($env:COMPUTERNAME.ToLower()+'|'+$day+'|'+$env:KV_WHAT))); $n=([uint64]$m[0]*16777216+[uint64]$m[1]*65536+[uint64]$m[2]*256+[uint64]$m[3]) %% 100000000; if(('{0:D8}' -f [int64]$n) -eq $in){ exit 0 } }; exit 1"
if not errorlevel 1 goto CODEOK
echo %DATE% %TIME% %COMPUTERNAME% emergency %WHAT% WRONG CODE>> "%KVLOG%"
set /a KV_TRY+=1
echo Ma khong dung.
if %KV_TRY% GEQ 5 (
  echo Sai qua nhieu lan.
  pause
  exit /b 1
)
timeout /t 3 /nobreak >nul
goto ASK
:CODEOK
echo %DATE% %TIME% %COMPUTERNAME% emergency %WHAT% START>> "%KVLOG%"
if /i "%WHAT%"=="hard" goto HARD
REM --- soft: go han che, dung Agent, khong tu bat lai khi khoi dong ---
if exist "%SVC%" (
  for %%M in (allowall weboff unblockapp activitylog-stop lockapp-stop lockall-stop allowai desklock-stop lockrun-stop unlock unmute) do call "%SVC%" -%%M >nul 2>&1
)
sc config KhoaVeyonAutoLog start= demand >nul 2>&1
sc stop KhoaVeyonAutoLog >nul 2>&1
echo %DATE% %TIME% %COMPUTERNAME% emergency soft DONE>> "%KVLOG%"
echo Da tat han che va dung Agent. Bat lai: Emergency-Uninstall.bat resume
echo Neu mot so han che theo tai khoan hoc sinh con (Task Manager...), chay file nay khi dang dang nhap bang tai khoan hoc sinh.
pause
exit /b 0
:HARD
if exist "%SVC%" (
  call "%SVC%" -uninstall -quiet
  set "RC=!errorlevel!"
) else (
  REM Khong con KhoaVeyonServices.bat: go thu cong nhung gi con thay
  set "RC=0"
  sc stop KhoaVeyonAutoLog >nul 2>&1
  taskkill /f /im KhoaVeyonAutoLog.exe >nul 2>&1
  sc delete KhoaVeyonAutoLog >nul 2>&1
  for %%M in (blockall allowpage allowall webonly weboff blockapp unblockapp blockai allowai desklock-start desklock-stop) do (sc stop KhoaVeyonService_%%M >nul 2>&1 & sc delete KhoaVeyonService_%%M >nul 2>&1)
  for %%T in (KhoaVeyonAutoLog KhoaVeyonLogon KhoaVeyonWatch KhoaVeyonWatchLogon KhoaVeyonClip) do schtasks /delete /tn "%%T" /f >nul 2>&1
  for %%R in (KhoaVeyonBlock KhoaVeyonBlock6) do netsh advfirewall firewall delete rule name="%%R" >nul 2>&1
  powershell -NoProfile -Command "Remove-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' -Name DisableCMD -ErrorAction SilentlyContinue" >nul 2>&1
  rd /s /q "%ProgramFiles%\KhoaVeyon" >nul 2>&1
  rd /s /q "%ProgramData%\KhoaVeyon" >nul 2>&1
  rd /s /q "C:\cmd\vcfg" >nul 2>&1
)
echo %DATE% %TIME% %COMPUTERNAME% emergency hard DONE rc=!RC!>> "%KVLOG%"
if not "!RC!"=="0" (echo CON SOT, xem %KVLOG% & pause & exit /b !RC!)
echo Da go KhoaVeyon. Veyon khong bi go.
pause
if exist "%~f0" (goto) 2>nul & del /f /q "%~f0" & exit /b 0
exit /b 0
