@echo off
setlocal EnableDelayedExpansion

REM ============================================================================
REM  run-tests.bat  -  Run horse-sse conformance tests (Delphi)
REM
REM  Usage:
REM    scripts\run-tests.bat [Win64|Win32] [Release|Debug]
REM
REM  Defaults: Win64 Release
REM
REM  The test binary is self-contained (no server): it prints one PASS/FAIL
REM  line per assertion and exits with:
REM    0  = all tests passed
REM    1  = one or more failures
REM
REM  Run scripts\build.bat first if the binary is missing.
REM ============================================================================

set TARGETPLAT=%~1
set CONFIG=%~2
if "%TARGETPLAT%"=="" set TARGETPLAT=Win64
if "%CONFIG%"==""     set CONFIG=Release

set "REPO=%~dp0.."
set "EXE=%REPO%\tests\bin\%TARGETPLAT%\%CONFIG%\HorseSSETests.exe"

echo.
echo ============================================================
echo  horse-sse conformance tests  (%CONFIG% %TARGETPLAT%)
echo ============================================================
echo.

if not exist "%EXE%" (
    echo [ERROR] Binary not found: %EXE%
    echo         Run scripts\build.bat first.
    exit /b 1
)

"%EXE%"
set TEST_EXIT=%ERRORLEVEL%

echo.
if "%TEST_EXIT%"=="0" (
    echo ============================================================
    echo  All tests PASSED
    echo ============================================================
) else (
    echo ============================================================
    echo  FAILED  ^(exit code %TEST_EXIT%^)
    echo ============================================================
)

exit /b %TEST_EXIT%
