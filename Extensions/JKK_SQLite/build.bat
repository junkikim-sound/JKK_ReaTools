@echo off
rem Builds reaper_jkk_sqlite-x64.dll with the Visual Studio C++ toolchain.
rem If src\sqlite3.c (the SQLite amalgamation) exists it is compiled in;
rem otherwise the DLL links Windows' built-in winsqlite3.dll.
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
if exist src\sqlite3.c (
  cl /nologo /O2 /EHsc /MT /LD /utf-8 /W3 /DJKK_SQLITE_AMALGAMATION /DSQLITE_ENABLE_FTS5 /DSQLITE_THREADSAFE=1 /DSQLITE_DEFAULT_FOREIGN_KEYS=1 /DSQLITE_OMIT_LOAD_EXTENSION /DSQLITE_ENABLE_DBSTAT_VTAB /DSQLITE_ENABLE_MATH_FUNCTIONS src\jkk_sqlite.cpp src\sqlite3.c /Fo:bin\ /Fe:bin\reaper_jkk_sqlite-x64.dll /link /DLL
) else (
  cl /nologo /O2 /EHsc /MT /LD /utf-8 /W3 src\jkk_sqlite.cpp /Fo:bin\ /Fe:bin\reaper_jkk_sqlite-x64.dll /link /DLL
)
if errorlevel 1 exit /b 1
del /q bin\*.obj bin\*.exp bin\*.lib 2>nul
echo Built bin\reaper_jkk_sqlite-x64.dll
