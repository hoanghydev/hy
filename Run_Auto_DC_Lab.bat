@echo off
chcp 65001 >nul
setlocal EnableExtensions
cd /d "%~dp0"
set "AUTO_DC_APP_DIR=%~dp0"
set "PYTHONUTF8=1"
set "PYTHONIOENCODING=utf-8"

echo ============================================================================
echo   KHOI CHAY AUTO DOMAIN CONTROLLER LAB TOOL
echo ============================================================================

:: 1. Uu tien tim Python chinh thuc da cai san (co tkinter, khong phai Windows Store stub)
set "PY_CMD="
call :try_python "%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
call :try_python "%LOCALAPPDATA%\Programs\Python\Python313\python.exe"
call :try_python "%LOCALAPPDATA%\Programs\Python\Python311\python.exe"
call :try_python "%ProgramFiles%\Python312\python.exe"
call :try_python "%ProgramFiles%\Python313\python.exe"
call :try_python "python3.14"
call :try_python "python"
call :try_python "python3"
call :try_python "%USERPROFILE%\.local\bin\python3.14.exe"

if not defined PY_CMD (
    py -3 -c "import sys, tkinter; sys.exit(0)" >nul 2>&1
    if %errorlevel%==0 set "PY_CMD=py -3"
)

if defined PY_CMD (
    echo [OK] Phat hien Python: %PY_CMD%
    goto :run_py
)

:: 2. Tu dong cai dat Python 3.12 chinh thuc (co chu ky so Python Software Foundation, khong can Admin)
echo [THONG BAO] May tinh chua cai Python. Dang tu dong cai Python 3.12 chinh thuc...

where winget >nul 2>&1
if %errorlevel%==0 (
    echo [1/2] Dang cai Python 3.12 qua winget ^(khong can quyen Admin^)...
    winget install -e --id Python.Python.3.12 --scope user --silent --accept-package-agreements --accept-source-agreements
)

call :try_python "%LOCALAPPDATA%\Programs\Python\Python3.12\python.exe"
call :try_python "python"
if defined PY_CMD goto :run_py

echo [2/2] Dang tai bo cai chinh thuc Python 3.12.8 tu python.org...
set "PY_INSTALLER=%TEMP%\python-3.12.8-amd64.exe"
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12; (New-Object Net.WebClient).DownloadFile('https://www.python.org/ftp/python/3.12.8/python-3.12.8-amd64.exe', '%PY_INSTALLER%')"
if exist "%PY_INSTALLER%" (
    "%PY_INSTALLER%" /quiet InstallAllUsers=0 PrependPath=1 Include_test=0 Include_tcltk=1
    del /q "%PY_INSTALLER%" >nul 2>&1
)

call :try_python "%LOCALAPPDATA%\Programs\Python\Python312\python.exe"
if defined PY_CMD goto :run_py

echo [LOI] Khong the tu dong cai dat Python (kiem tra ket noi mang hoac cai thu cong tu python.org).
pause
exit /b 1

:try_python
if defined PY_CMD exit /b 0
%~1 -c "import sys, tkinter; sys.exit(0)" >nul 2>&1
if %errorlevel%==0 set "PY_CMD=%~1"
exit /b 0

:run_py
echo [OK] Dang mo Auto_DC_Lab.py...
%PY_CMD% "%~dp0Auto_DC_Lab.py" %*

endlocal
