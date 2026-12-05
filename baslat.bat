@echo off
setlocal
chcp 65001 >nul

set "ROOT_DIR=%~dp0"
set "BACKEND_DIR=%ROOT_DIR%backend"
set "FRONTEND_DIR=%ROOT_DIR%frontend"
if "%PHOTOMYNE_PORT%"=="" set "PHOTOMYNE_PORT=8742"

if exist "%ROOT_DIR%PhotoMyne.exe" (
    start "" "%ROOT_DIR%PhotoMyne.exe"
    exit /b 0
)

echo ==================================================
echo   PhotoMyne AI - Baslatiliyor...
echo ==================================================

if exist "%BACKEND_DIR%\.venv\Scripts\python.exe" (
    set "PYTHON_EXE=%BACKEND_DIR%\.venv\Scripts\python.exe"
) else (
    set "PYTHON_EXE=python"
)

echo [1/2] FastAPI Backend baslatiliyor (http://127.0.0.1:%PHOTOMYNE_PORT%)...
start "PhotoMyne Backend (FastAPI)" /D "%BACKEND_DIR%" "%PYTHON_EXE%" -m uvicorn app.main:app --reload --host 0.0.0.0 --port %PHOTOMYNE_PORT%

timeout /t 3 /nobreak >nul

echo [2/2] Flutter Masaustu Uygulamasi baslatiliyor...
cd /d "%FRONTEND_DIR%"
flutter run -d windows

endlocal
