@echo off
echo ========================================================
echo Building Melody Unified Release APK
echo ========================================================

echo.
echo Building Release APK (com.melody.music)...
call flutter build apk --release
if %errorlevel% neq 0 (
    echo [ERROR] Failed to build release APK!
    exit /b %errorlevel%
)
copy /y build\app\outputs\flutter-apk\app-release.apk Melody-Release.apk >nul
echo [OK] Melody-Release.apk generated.

echo.
echo ========================================================
echo BUILD COMPLETE! APK ready for GitHub Releases:
echo.
echo  - Melody-Release.apk  - Package: com.melody.music - Label: Melody
echo ========================================================
