param([Parameter(Mandatory=$true)][string]$ResourcePath,
      [Parameter(Mandatory=$true)][int]$ReaperMajor,
      [Parameter(Mandatory=$true)][int]$ReaperMinor,
      [switch]$Reinstall)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'ffmpeg_manifest.json') -Raw | ConvertFrom-Json
$resource = [IO.Path]::GetFullPath($ResourcePath)
$plugins = Join-Path $resource 'UserPlugins'
$record = Join-Path $plugins 'JKK_FFmpeg'
$stateFile = Join-Path $record 'state.txt'
$cancelFile = Join-Path $record 'cancel'
$journalFile = Join-Path $record 'journal.json'
$work = $null; $owned = @(); $lock = $null; $finished = $false; $journalCreated = $false
function State([string]$status, [string]$message, [bool]$log = $true) {
    $line = $status + "`n" + ($message -replace "[`r`n]", ' ') + "`n" + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $tmp = Join-Path $record 'state.tmp'
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            [IO.File]::WriteAllText($tmp,$line,[Text.UTF8Encoding]::new($false))
            Move-Item -LiteralPath $tmp -Destination $stateFile -Force
            break
        } catch [IO.IOException] {
            if ($attempt -ge 4) {
                if ($log) { throw }
                break
            }
            Start-Sleep -Milliseconds 30
        }
    }
    if ($log) {
        try {
            [IO.File]::AppendAllText((Join-Path $record 'setup.log'),([DateTime]::UtcNow.ToString('o')+' '+$status+' '+$message+"`n"),[Text.UTF8Encoding]::new($false))
        } catch {}
    }
}
function Cancelled { if (Test-Path -LiteralPath $cancelFile) { throw 'Cancelled by user.' } }
function Sha([string]$path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant() }
function Plain([string]$path) {
    $item = Get-Item -LiteralPath $path -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Link/reparse point refused: $path" }
}
function JsonFile([string]$path,$data) {
    $tmp = $path + '.tmp'
    [IO.File]::WriteAllText($tmp,($data | ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmp -Destination $path -Force
}
try {
    if (-not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'Windows x64 is required.' }
    if ($ReaperMajor -lt 7 -or ($ReaperMajor -eq 7 -and $ReaperMinor -lt 80)) { throw 'FFmpeg 9.1 requires REAPER 7.80 or later.' }
    New-Item -ItemType Directory -Path $record -Force | Out-Null
    Plain $resource; Plain $plugins; Plain $record
    try { $lock = [IO.File]::Open((Join-Path $record 'setup.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
    catch { exit 2 } # Another worker owns the status file.
    if (Test-Path -LiteralPath $journalFile) { throw 'An interrupted install needs review. See journal.json; existing files were not changed.' }
    Cancelled
    State 'CHECKING' 'Checking existing libraries...'
    # Never replace a manual installation, a different ABI, or a partial set.
    $existing = @(Get-ChildItem -LiteralPath $plugins -File | Where-Object { $_.Name -match '^(avcodec|avdevice|avfilter|avformat|avutil|swresample|swscale)-\d+\.dll$' })
    if ($existing.Count -and -not $Reinstall) { throw 'Existing FFmpeg DLLs found. Automatic overwrite is disabled.' }
    if ($Reinstall -and @($existing | Where-Object { $_.Name -notin $manifest.dlls }).Count) { throw 'A different FFmpeg version is present. Automatic replacement is disabled.' }
    $tar = Join-Path $env:SystemRoot 'System32/tar.exe'
    if (-not (Test-Path -LiteralPath $tar)) { throw 'Windows tar.exe is unavailable. Install the Full Shared DLLs manually.' }
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
    $drive = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($tempRoot))
    if ($drive.AvailableFreeSpace -lt 600MB) { throw 'At least 600 MiB of temporary free space is required.' }
    $work = Join-Path $tempRoot ('JKK_FFmpeg_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work | Out-Null
    $archive = Join-Path $work 'ffmpeg.7z'
    State 'DOWNLOADING' 'Downloading FFmpeg 9.1 Full Shared (59.8 MiB)...'
    # Ensure Windows PowerShell 5.1 (.NET Framework) negotiates TLS 1.2+ with GitHub Releases.
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 12288 } catch {}
    Add-Type -AssemblyName System.Net.Http
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    try { $handler.DefaultProxyCredentials = [Net.CredentialCache]::DefaultCredentials } catch {}
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(10)
    try { $client.DefaultRequestHeaders.UserAgent.ParseAdd('JKK-FFmpeg-Installer/1.0') } catch {}
    $response = $null; $stream = $null; $output = $null
    try {
        $uri = [Uri]$manifest.url
        for ($redirect=0; $redirect -lt 6; $redirect++) {
            if ($uri.Scheme -ne 'https' -or $uri.DnsSafeHost -notin @('github.com','release-assets.githubusercontent.com','objects.githubusercontent.com','github-releases.githubusercontent.com')) { throw 'Unexpected download host.' }
            $requestTask = $client.GetAsync($uri,[Net.Http.HttpCompletionOption]::ResponseHeadersRead)
            $waitWatch = [Diagnostics.Stopwatch]::StartNew()
            while (-not $requestTask.Wait(200)) { Cancelled; if ($waitWatch.Elapsed.TotalSeconds -gt 120) { throw 'Download connection timed out.' } }
            $response = $requestTask.GetAwaiter().GetResult()
            if ([int]$response.StatusCode -notin @(301,302,303,307,308)) { break }
            $next = $response.Headers.Location
            $uri = [Uri]::new($uri,$next)
            $response.Dispose(); $response = $null
        }
        if (-not $response) { throw 'Too many download redirects.' }
        $response.EnsureSuccessStatusCode() | Out-Null
        $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $output = [IO.File]::Create($archive + '.part')
        $buffer = New-Object byte[] 1048576
        $total = 0L
        $progressWatch = [Diagnostics.Stopwatch]::StartNew()
        $lastReportedBytes = 0L
        while ($true) {
            Cancelled
            $readTask = $stream.ReadAsync($buffer,0,$buffer.Length)
            $waitWatch = [Diagnostics.Stopwatch]::StartNew()
            while (-not $readTask.Wait(200)) { Cancelled; if ($waitWatch.Elapsed.TotalSeconds -gt 120) { throw 'Download stalled.' } }
            $n = $readTask.GetAwaiter().GetResult()
            if ($n -eq 0) { break }
            $total += $n
            if ($total -gt [long]$manifest.archive_size) { throw 'Archive exceeds expected size.' }
            $output.Write($buffer,0,$n)
            if ($progressWatch.ElapsedMilliseconds -ge 250 -or ($total - $lastReportedBytes) -ge 1048576) {
                $progressWatch.Restart()
                $lastReportedBytes = $total
                State 'DOWNLOADING' ("Downloading: {0:N1} / 59.8 MiB" -f ($total/1MB)) $false
            }
        }
        State 'DOWNLOADING' ("Downloading: {0:N1} / 59.8 MiB" -f ($total/1MB)) $false
        if ($total -ne [long]$manifest.archive_size) { throw 'Incomplete download.' }
    } finally {
        if ($output) { $output.Dispose() }; if ($stream) { $stream.Dispose() }
        if ($response) { $response.Dispose() }; $client.Dispose(); $handler.Dispose()
    }
    Move-Item -LiteralPath ($archive + '.part') -Destination $archive
    State 'VERIFYING' 'Verifying publisher SHA-256...'; Cancelled
    if ((Sha $archive) -ne $manifest.sha256) { throw 'Archive SHA-256 mismatch.' }
    State 'EXTRACTING' 'Extracting DLLs and license only...'
    $entries = @(& $tar -tf $archive)
    if ($LASTEXITCODE -ne 0) { throw 'This Windows tar cannot read 7z archives.' }
    foreach ($entry in $entries) {
        if ($entry -match '(^[/\\]|:|(^|[/\\])\.\.([/\\]|$))') { throw 'Unsafe archive path.' }
    }
    if (@($entries | Group-Object | Where-Object Count -gt 1).Count) { throw 'Duplicate archive entries refused.' }
    $wanted = @($manifest.dlls | ForEach-Object { $manifest.root + '/bin/' + $_ })
    $license = $manifest.root + '/LICENSE'
    $wanted += $license
    foreach ($entry in $wanted) { if ($entry -cnotin $entries) { throw "Required archive entry missing: $entry" } }
    & $tar -xf $archive -C $work -- @wanted
    if ($LASTEXITCODE -ne 0) { throw 'DLL extraction failed.' }
    Plain (Join-Path $work $manifest.root); Plain (Join-Path $work ($manifest.root + '/bin'))
    $plan = @()
    foreach ($dll in $manifest.dlls) {
        $source = Join-Path $work ($manifest.root + '/bin/' + $dll)
        Plain $source
        $bytes = [IO.File]::ReadAllBytes($source)
        if ($bytes.Length -lt 256 -or $bytes[0] -ne 77 -or $bytes[1] -ne 90) { throw 'Invalid DLL.' }
        $pe = [BitConverter]::ToInt32($bytes,60)
        if ($pe -lt 64 -or $pe+6 -gt $bytes.Length -or [BitConverter]::ToUInt32($bytes,$pe) -ne 17744 -or [BitConverter]::ToUInt16($bytes,$pe+4) -ne 34404) { throw 'DLL is not Windows x64 PE.' }
        $target = Join-Path $plugins $dll
        $sourceHash = Sha $source
        if (Test-Path -LiteralPath $target) {
            Plain $target
            if (-not $Reinstall -or (Sha $target) -ne $sourceHash) { throw "DLL conflict: $dll. Existing file was preserved." }
            continue # Identical DLL: retain original ownership and avoid writing a loaded library.
        }
        $plan += [pscustomobject]@{name=$dll; source=$source; target=$target; sha256=$sourceHash}
    }
    $licenseSource = Join-Path $work $license; Plain $licenseSource
    Cancelled
    JsonFile $journalFile @{status='committing'; planned_files=@($plan | Select-Object name,sha256); owned_files=@()}
    $journalCreated = $true
    State 'INSTALLING' 'Installing libraries (do not close REAPER)...'
    foreach ($file in $plan) {
        # Exclusive create; retain ownership before writing so partial copies can be removed.
        $dest = [IO.File]::Open($file.target,'CreateNew','Write','None')
        $owned += $file
        try { $src = [IO.File]::OpenRead($file.source); try { $src.CopyTo($dest) } finally { $src.Dispose() } }
        finally { $dest.Dispose() }
        if ((Sha $file.target) -ne $file.sha256) { throw 'Installed DLL hash mismatch.' }
        JsonFile $journalFile @{status='committing'; planned_files=@($plan | Select-Object name,sha256); owned_files=@($owned | Select-Object name,sha256)}
    }
    Copy-Item -LiteralPath $licenseSource -Destination (Join-Path $record 'LICENSE')
    $priorOwned = @()
    $installManifest = Join-Path $record 'manifest.json'
    if ($Reinstall -and (Test-Path -LiteralPath $installManifest)) {
        $prior = Get-Content -LiteralPath $installManifest -Raw | ConvertFrom-Json
        $priorOwned = @($prior.owned_files | Where-Object { $_.name -in $manifest.dlls -and (Test-Path -LiteralPath (Join-Path $plugins $_.name)) -and (Sha (Join-Path $plugins $_.name)) -eq $_.sha256 })
    }
    JsonFile $installManifest @{schema_version=1;status='restart_required';ffmpeg_version=$manifest.version;platform='Win64';reaper_version_at_install="$ReaperMajor.$ReaperMinor";download_url=$manifest.url;source_url=$manifest.source_url;archive_sha256=$manifest.sha256;installed_at=[DateTime]::UtcNow.ToString('o');owned_files=@($priorOwned)+@($owned | Select-Object name,sha256)}
    Remove-Item -LiteralPath $journalFile
    $finished = $true
    State 'INSTALLING' 'Libraries installed. Cleaning temporary files...'
} catch {
    $message = $_.Exception.Message
    $recovery = $false
    foreach ($file in $owned) {
        try {
            # Only remove files whose contents still match what this job installed.
            if ((Sha $file.target) -eq $file.sha256) { Remove-Item -LiteralPath $file.target }
            else { $recovery=$true }
        } catch { $recovery=$true }
    }
    if ($lock) {
        if (-not $recovery -and $journalCreated -and (Test-Path -LiteralPath $journalFile)) { Remove-Item -LiteralPath $journalFile }
        if ($recovery) { $message += ' Recovery required: see journal.json. No existing DLL was overwritten.' }
        State 'ERROR' $message
    }
} finally {
    if ($work -and (Test-Path -LiteralPath $work)) {
        try {
            $absolute = [IO.Path]::GetFullPath($work)
            $parent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
            if ([IO.Path]::GetDirectoryName($absolute) -ne $parent -or [IO.Path]::GetFileName($absolute) -notmatch '^JKK_FFmpeg_[0-9a-f]{32}$') { throw 'Unsafe cleanup path.' }
            Plain $absolute
            # Selective extraction produced only ordinary files. Refuse recursive cleanup if links appeared.
            $links = @(Get-ChildItem -LiteralPath $absolute -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint })
            if ($links.Count) { throw 'Cleanup refused a link.' }
            Remove-Item -LiteralPath $absolute -Recurse -Force
        } catch {
            $finished = $false
            if ($lock) { State 'ERROR' ('Temporary cleanup failed: '+$_.Exception.Message+' Files: '+$work) }
        }
    }
    if ($finished -and $lock) { State 'RESTART_REQUIRED' 'Installation complete. Temporary files removed. Save your projects and restart REAPER.' }
    if ($lock) { $lock.Dispose() }
}
