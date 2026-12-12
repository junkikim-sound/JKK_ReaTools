param(
 [long]$WindowHandle=0,
 [int]$TargetProcessId=0,
 [Parameter(Mandatory=$true)][string]$OutputPath,
 [Parameter(Mandatory=$true)][string]$HeartbeatPath,
 [int]$MaxSamples=0
)
# One hidden, read-only sampler. It never launches a helper per UI frame.
# Heartbeat expiration also stops it after a forced ReaScript termination.
$ErrorActionPreference='Stop'
$culture=[Globalization.CultureInfo]::InvariantCulture
try {
 if($TargetProcessId -le 0 -and $WindowHandle -ne 0) {
  $matched=Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle.ToInt64() -eq $WindowHandle } | Select-Object -First 1
  if(-not $matched) {
   $matched=Get-Process -Name 'reaper' -ErrorAction SilentlyContinue | Select-Object -First 1
  }
  if($matched) { $TargetProcessId=[int]$matched.Id }
 }
 if($TargetProcessId -le 0){throw 'Cannot resolve REAPER process from its main window.'}
 $target=[Diagnostics.Process]::GetProcessById($TargetProcessId)
 $startTicks=$target.StartTime.ToUniversalTime().Ticks
 $cores=[Environment]::ProcessorCount
 $clock=[Diagnostics.Stopwatch]::StartNew()
 $previousCpu=$null; $previousTime=0; $samples=0
 while($true) {
  try {
   if(!(Test-Path -LiteralPath $HeartbeatPath)){break}
   if(([DateTime]::UtcNow-(Get-Item -LiteralPath $HeartbeatPath).LastWriteTimeUtc).TotalSeconds -gt 15){break}
   $target.Refresh()
   if($target.HasExited -or $target.StartTime.ToUniversalTime().Ticks -ne $startTicks){break}
   $now=$clock.Elapsed.TotalSeconds
   $cpuTime=$target.TotalProcessorTime.TotalSeconds
   $percent='NA'
   if($null -ne $previousCpu -and $now -gt $previousTime) {
    [double]$measured=100.0*($cpuTime-$previousCpu)/($now-$previousTime)/$cores
    [double]$bounded=[Math]::Min(100.0,[Math]::Max(0.0,$measured))
    $percent=$bounded.ToString('G17',$culture)
   }
   $line=@($TargetProcessId,$percent,$target.WorkingSet64,$target.PrivateMemorySize64,$cores,[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) -join '|'
   # Atomic replace with retries prevents transient Lua/AV file locks from killing the sampler.
   $tmpPath=$OutputPath+'.tmp'
   $written=$false
   for($attempt=0; $attempt -lt 5 -and -not $written; $attempt++) {
    try {
     [IO.File]::WriteAllText($tmpPath,$line,[Text.Encoding]::ASCII)
     if([IO.File]::Exists($OutputPath)) {[IO.File]::Replace($tmpPath,$OutputPath,[NullString]::Value)}
     else {[IO.File]::Move($tmpPath,$OutputPath)}
     $written=$true
    } catch {
     Start-Sleep -Milliseconds 40
    }
   }
   $previousCpu=$cpuTime; $previousTime=$now; $samples++
   if($MaxSamples -gt 0 -and $samples -ge $MaxSamples){break}
   Start-Sleep -Milliseconds 1000
  } catch {
   if($target -and $target.HasExited){break}
   Start-Sleep -Milliseconds 100
  }
 }
} catch {
 try { [IO.File]::WriteAllText($OutputPath,'ERROR|'+$_.Exception.Message,[Text.Encoding]::UTF8) } catch {}
} finally {
 if($target){$target.Dispose()}
 $expired=!(Test-Path -LiteralPath $HeartbeatPath)
 if(-not $expired) {$expired=([DateTime]::UtcNow-(Get-Item -LiteralPath $HeartbeatPath).LastWriteTimeUtc).TotalSeconds -gt 15}
 if($expired) {
  foreach($samplePath in @($OutputPath,($OutputPath+'.tmp'),$HeartbeatPath)) {
   if(Test-Path -LiteralPath $samplePath){Remove-Item -LiteralPath $samplePath -ErrorAction SilentlyContinue}
  }
 }
}
