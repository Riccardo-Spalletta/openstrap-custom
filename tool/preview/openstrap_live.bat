@echo off
title OpenStrap Live Preview
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0openstrap_live.ps1" %*
if errorlevel 1 (
    echo.
    pause
)
