@echo off
python -X utf8 "%~dp0training_fire.py" emit
if errorlevel 1 pause
