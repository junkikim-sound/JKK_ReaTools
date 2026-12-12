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
 if($WindowHandle -ne 0) {
  if(-not ('JKKProfilerWindow' -as [type])) { Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class JKKProfilerWindow {
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint processId);
}
'@
  }
  [uint32]$ownerId=0
  [void][JKKProfilerWindow]::GetWindowThreadProcessId([IntPtr]$WindowHandle,[ref]$ownerId)
  $TargetProcessId=[int]$ownerId
 }
 if($TargetProcessId -le 0){throw 'Cannot resolve REAPER process from its main window.'}
 $target=[Diagnostics.Process]::GetProcessById($TargetProcessId)
 $startTicks=$target.StartTime.ToUniversalTime().Ticks
 $cores=[Environment]::ProcessorCount
 $clock=[Diagnostics.Stopwatch]::StartNew()
 $previousCpu=$null; $previousTime=0; $samples=0
 while($true) {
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
  # Atomic replace prevents the UI from consuming a truncated measurement.
  [IO.File]::WriteAllText($OutputPath+'.tmp',$line,[Text.Encoding]::ASCII)
  if([IO.File]::Exists($OutputPath)) {[IO.File]::Replace($OutputPath+'.tmp',$OutputPath,[NullString]::Value)}
  else {[IO.File]::Move($OutputPath+'.tmp',$OutputPath)}
  $previousCpu=$cpuTime; $previousTime=$now; $samples++
  if($MaxSamples -gt 0 -and $samples -ge $MaxSamples){break}
  Start-Sleep -Milliseconds 1000
 }
} catch {
 [IO.File]::WriteAllText($OutputPath,'ERROR|'+$_.Exception.Message,[Text.Encoding]::UTF8)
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
