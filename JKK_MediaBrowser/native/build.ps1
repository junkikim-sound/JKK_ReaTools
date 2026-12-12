$ErrorActionPreference = 'Stop'
$sourcePath = Join-Path $PSScriptRoot 'audio_batch.cpp'
$outputPath = Join-Path $PSScriptRoot 'jkk_audio_batch.exe'
$objectPath = Join-Path $PSScriptRoot 'audio_batch.obj'
if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
    throw 'Run this script in the x64 Visual Studio Developer PowerShell.'
}
try {
    & cl.exe /nologo /O2 /MT /EHsc /std:c++17 /utf-8 "/Fo$objectPath" "/Fe$outputPath" $sourcePath /link /SUBSYSTEM:WINDOWS /ENTRY:wmainCRTStartup
    if ($LASTEXITCODE -ne 0) { throw "Compiler failed ($LASTEXITCODE)." }
} finally {
    if (Test-Path -LiteralPath $objectPath) { Remove-Item -LiteralPath $objectPath }
}
