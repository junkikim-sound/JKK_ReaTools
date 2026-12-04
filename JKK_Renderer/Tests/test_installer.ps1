# Offline guards only: no download, no writes to the real REAPER resource path.
$ErrorActionPreference='Stop'
$worker=Join-Path $PSScriptRoot '../Modules/install_ffmpeg_windows.ps1'
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('JKK_FFmpeg_Test_'+[guid]::NewGuid().ToString('N'))
$plugins=Join-Path $testRoot 'UserPlugins'
$record=Join-Path $plugins 'JKK_FFmpeg'
New-Item -ItemType Directory -Path $record -Force | Out-Null
try {
    $dll=Join-Path $plugins 'avcodec-63.dll'
    [IO.File]::WriteAllText($dll,'existing-user-file')
    & $worker -ResourcePath $testRoot -ReaperMajor 7 -ReaperMinor 86
    $status=Get-Content -LiteralPath (Join-Path $record 'state.txt') -Raw
    if ($status -notmatch '^ERROR' -or $status -notmatch 'Existing FFmpeg DLLs') { throw 'Existing DLL guard did not stop before download.' }
    if ([IO.File]::ReadAllText($dll) -ne 'existing-user-file') { throw 'Existing DLL was changed.' }
    Remove-Item -LiteralPath $dll
    $otherDll=Join-Path $plugins 'avcodec-62.dll'
    [IO.File]::WriteAllText($otherDll,'different-version-user-file')
    & $worker -ResourcePath $testRoot -ReaperMajor 7 -ReaperMinor 86 -Reinstall
    $status=Get-Content -LiteralPath (Join-Path $record 'state.txt') -Raw
    if ($status -notmatch '^ERROR' -or $status -notmatch 'different FFmpeg version') { throw 'Reinstall did not block a conflicting version.' }
    if ([IO.File]::ReadAllText($otherDll) -ne 'different-version-user-file') { throw 'Conflicting DLL was changed.' }
    Remove-Item -LiteralPath $otherDll
    $journal=Join-Path $record 'journal.json'
    [IO.File]::WriteAllText($journal,'{"status":"committing","owned_files":[]}')
    & $worker -ResourcePath $testRoot -ReaperMajor 7 -ReaperMinor 86
    $status=Get-Content -LiteralPath (Join-Path $record 'state.txt') -Raw
    if ($status -notmatch '^ERROR' -or $status -notmatch 'interrupted install') { throw 'Recovery journal was ignored.' }
    if (-not (Test-Path -LiteralPath $journal)) { throw 'An unresolved journal was deleted.' }
    $tokens=$null;$errors=$null
    [Management.Automation.Language.Parser]::ParseFile([IO.Path]::GetFullPath($worker),[ref]$tokens,[ref]$errors) | Out-Null
    if ($errors.Count) { throw ($errors | Out-String) }
    'PASS installer: PowerShell syntax, existing DLL preservation, interrupted-install guard (offline)'
} finally {
    $absolute=[IO.Path]::GetFullPath($testRoot)
    $parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
    if ([IO.Path]::GetDirectoryName($absolute) -ne $parent -or [IO.Path]::GetFileName($absolute) -notmatch '^JKK_FFmpeg_Test_[0-9a-f]{32}$') { throw 'Unsafe test cleanup path.' }
    Remove-Item -LiteralPath $absolute -Recurse -Force
}
