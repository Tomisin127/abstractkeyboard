@echo off
rem ---------------------------------------------------------------------------
rem  One-time setup for the optional AI ranking (llama.cpp via llama-cpp-python).
rem  Creates llm\venv and installs the packages.  Optional argument: a URL of a
rem  .gguf model to download into llm\models, e.g.
rem      setup_llm.bat https://example.com/path/model-q4_k_m.gguf
rem  GPU users: replace "cpu" in the --extra-index-url below with your CUDA tag
rem  (see https://github.com/abetlen/llama-cpp-python#supported-backends).
rem ---------------------------------------------------------------------------
setlocal
cd /d "%~dp0"

where py >nul 2>nul
if %errorlevel%==0 ( set "PY=py -3" ) else ( set "PY=python" )
%PY% --version >nul 2>nul
if errorlevel 1 (
  echo Python 3.9 or newer is required. Install it from https://www.python.org/downloads/ ^(tick "Add python.exe to PATH"^) and run this again.
  pause & exit /b 1
)

if not exist venv (
  echo Creating virtual environment...
  %PY% -m venv venv || ( echo Could not create the virtual environment. & pause & exit /b 1 )
)
echo Installing packages ^(a prebuilt CPU build of llama.cpp, no compiler needed^)...
venv\Scripts\python.exe -m pip install --upgrade pip
venv\Scripts\python.exe -m pip install numpy
venv\Scripts\python.exe -m pip install llama-cpp-python --only-binary=llama-cpp-python --extra-index-url https://abetlen.github.io/llama-cpp-python/whl/cpu
if errorlevel 1 (
  echo.
  echo No prebuilt llama-cpp-python wheel was found for this Python version.
  echo Try Python 3.11 or 3.12, or install the "Desktop development with C++" build tools and run:
  echo     venv\Scripts\python.exe -m pip install llama-cpp-python
  pause & exit /b 1
)

if not exist models mkdir models
if not "%~1"=="" (
  echo Downloading model...
  powershell -NoProfile -Command "Invoke-WebRequest -Uri '%~1' -OutFile 'models\%~n1.gguf'"
)

echo.
echo Self-test with a generated toy model...
venv\Scripts\python.exe tests\test_llm.py
echo.
echo Done.  Put a .gguf model in llm\models ^(see models\README.txt^), then enable
echo Options ^> AI ranking ^> "Use a local language model" in the keyboard.
pause
