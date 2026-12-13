@echo off
setlocal
pushd "%~dp0" || exit /b 1
if exist "mobile\build\web\main.dart.js" (
  python -X utf8 preview.py --skip-build
) else (
  python -X utf8 preview.py
)
if errorlevel 1 pause
popd
