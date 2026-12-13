@echo off
setlocal
pushd "%~dp0" || exit /b 1
set "PYTHONUTF8=1"
set "PYTHONHOME="
set "PYTHONPATH="
set "QT_PLUGIN_PATH="
if not defined CPU21_PYTHON if exist "D:\Anaconda\python.exe" set "CPU21_PYTHON=D:\Anaconda\python.exe"
if not defined CPU21_PYTHON for /f "delims=" %%P in ('where python.exe 2^>nul') do if not defined CPU21_PYTHON set "CPU21_PYTHON=%%P"
if not defined CPU21_PYTHON goto py_error
for %%P in ("%CPU21_PYTHON%") do set "PY_DIR=%%~dpP"
set "PATH=%PY_DIR%;%PY_DIR%Library\bin;%PATH%"
"%CPU21_PYTHON%" -B -c "from PyQt5 import QtCore, QtWidgets, QtGui" || goto py_error
if /i "%~1"=="test" (
    "%CPU21_PYTHON%" -B saolei\desktop\check_mouse.py
    exit /b
)
if exist "%PY_DIR%pythonw.exe" (
    start "" "%PY_DIR%pythonw.exe" -B saolei\desktop\play.py
) else (
    "%CPU21_PYTHON%" -B saolei\desktop\play.py
)
popd
exit /b 0
:py_error
echo Python 3.9+ with PyQt5 is required. Set CPU21_PYTHON to a suitable python.exe.
echo See saolei\desktop\README.md for setup.
if /i not "%~1"=="test" pause
popd
exit /b 1
