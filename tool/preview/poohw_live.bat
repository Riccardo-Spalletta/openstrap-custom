@echo off
title Poohw Live Preview
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0poohw_live.ps1" %*
if errorlevel 1 (
    echo.
    pause
)
