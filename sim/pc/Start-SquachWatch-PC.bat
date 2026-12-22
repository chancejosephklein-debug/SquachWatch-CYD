@echo off
setlocal
title SquachWatch PC
cd /d "%~dp0"
set "PY=python"
where py >nul 2>nul && set "PY=py -3"
%PY% squachwatch_pc.py %*
if errorlevel 1 (
  echo.
  echo SquachWatch PC stopped with an error. Read the message above.
  pause
)
