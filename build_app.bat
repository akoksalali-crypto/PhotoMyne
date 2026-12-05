@echo off
setlocal
chcp 65001 >nul

set "ROOT_DIR=%~dp0"
set "FRONTEND_DIR=%ROOT_DIR%frontend"
set "CSC_EXE=C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe"

echo ==================================================
echo   PhotoMyne AI - Tek Tikla Derleme
echo ==================================================

echo [1/2] Flutter Windows Release derleniyor...
cd /d "%FRONTEND_DIR%"
call flutter build windows --release
if errorlevel 1 (
    echo [HATA] Flutter Windows derlemesi basarisiz oldu.
    exit /b 1
)

echo [2/2] PhotoMyne.exe baslaticisi derleniyor...
if not exist "%CSC_EXE%" (
    echo [HATA] csc.exe bulunamadi: %CSC_EXE%
    exit /b 1
)

"%CSC_EXE%" /nologo /target:winexe /optimize+ /win32icon:"%FRONTEND_DIR%\windows\runner\resources\app_icon.ico" /reference:System.Windows.Forms.dll /out:"%ROOT_DIR%PhotoMyne.exe" "%ROOT_DIR%launcher\PhotoMyneLauncher.cs"
if errorlevel 1 (
    echo [HATA] PhotoMyne.exe derlemesi basarisiz oldu.
    exit /b 1
)

echo ==================================================
echo   Tamamlandi! Baslatmak icin PhotoMyne.exe'ye tiklayin.
echo ==================================================
endlocal
