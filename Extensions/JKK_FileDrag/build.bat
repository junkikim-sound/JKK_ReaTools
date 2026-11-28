@echo off
rem Builds reaper_jkk_filedrag-x64.dll with the Visual Studio C++ toolchain.
setlocal
set "VCVARS="
for %%V in (18 2022 2019) do (
  for %%E in (Community Professional Enterprise BuildTools) do (
    if exist "%ProgramFiles%\Microsoft Visual Studio\%%V\%%E\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles%\Microsoft Visual Studio\%%V\%%E\VC\Auxiliary\Build\vcvars64.bat"
    if exist "%ProgramFiles(x86)%\Microsoft Visual Studio\%%V\%%E\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%ProgramFiles(x86)%\Microsoft Visual Studio\%%V\%%E\VC\Auxiliary\Build\vcvars64.bat"
  )
)
if "%VCVARS%"=="" (
  echo Visual Studio C++ build tools not found.
  exit /b 1
)
call "%VCVARS%" >nul
cd /d "%~dp0"
if not exist bin mkdir bin
cl /nologo /O2 /EHsc /MT /LD /utf-8 /W3 src\jkk_filedrag.cpp /Fo:bin\ /Fe:bin\reaper_jkk_filedrag-x64.dll /link /DLL ole32.lib shell32.lib user32.lib
if errorlevel 1 exit /b 1
del /q bin\*.obj bin\*.exp bin\*.lib 2>nul
echo Built bin\reaper_jkk_filedrag-x64.dll
