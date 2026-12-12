param([Parameter(Mandatory=$true)][string]$EngineRoot)
$ErrorActionPreference='Stop'
$engine=Get-Item -LiteralPath $EngineRoot
$runtime=Join-Path $engine.FullName 'Source\Runtime'
$wav=Join-Path $runtime 'UEWavComp'
$oodle=Get-ChildItem -LiteralPath (Join-Path $runtime 'OodleDataCompression\Sdks') -Directory |
  Sort-Object {[version]$_.Name} -Descending | Select-Object -First 1
if (-not $oodle) { throw 'The Unreal Oodle SDK was not found.' }
$oodleLib=Join-Path $oodle.FullName 'lib\Win64\oo2core_win64.lib'
$wavLib=Join-Path $wav 'Lib\uewav_w64.lib'
foreach ($file in @($oodleLib,$wavLib)) { if (-not (Test-Path -LiteralPath $file)) { throw "Missing codec library: $file" } }
$vswhere=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs=(& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)
if (-not $vs) { throw 'Visual Studio C++ build tools were not found.' }
$vcvars=Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
$build=Join-Path $env:TEMP ('jkk_unreal_build_'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $build | Out-Null
$bootstrap=Join-Path $build 'environment.cmd'
@('@echo off',('call "{0}" >nul' -f $vcvars),'if errorlevel 1 exit /b 1','set') |
  Set-Content -LiteralPath $bootstrap -Encoding ascii
$environment=& $env:ComSpec /d /c $bootstrap
if ($LASTEXITCODE -ne 0) { throw 'Could not initialize the C++ compiler.' }
foreach ($line in $environment) {
  if ($line -match '^([^=]+)=(.*)$') { Set-Item -LiteralPath ('Env:'+ $matches[1]) -Value $matches[2] }
}
$source=Join-Path $PSScriptRoot 'unreal_extract.cpp'
$target=Join-Path $PSScriptRoot 'jkk_unreal_extract.exe'
$argsList=@('/nologo','/O2','/MT','/EHsc','/std:c++17',('/I'+(Join-Path $oodle.FullName 'include')),
  ('/I'+(Join-Path $wav 'Source')),('/Fo'+(Join-Path $build 'unreal_extract.obj')),('/Fe'+$target),
  $source,$oodleLib,$wavLib,'/link','/INCREMENTAL:NO','/NODEFAULTLIB:MSVCRT')
& cl.exe @argsList
if ($LASTEXITCODE -ne 0) { throw 'Unreal WAV extractor build failed.' }
Write-Output "Built: $target"
