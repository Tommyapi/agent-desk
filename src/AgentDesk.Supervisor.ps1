# Keeps the bridge alive inside the agent session: if the bridge exits or is killed,
# it is restarted within 3 seconds. No need to log the agent off (which would close its browser).
param(
  [Parameter(Mandatory)][int]$Port,
  [Parameter(Mandatory)][string]$TokenFile,
  [string]$ShotDir,
  [string]$LogFile,
  [switch]$AllowExec
)
$ErrorActionPreference = 'SilentlyContinue'
$mutex = New-Object Threading.Mutex($false, "Local\AgentDeskSupervisor$Port")
if (-not $mutex.WaitOne(0)) { exit 0 }
$bridge = Join-Path $PSScriptRoot 'AgentDesk.Bridge.ps1'
if (-not $ShotDir) { $ShotDir = Join-Path (Split-Path $TokenFile) 'shots' }
if (-not $LogFile) { $LogFile = Join-Path (Split-Path $TokenFile) 'bridge.log' }
$argList = @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',"`"$bridge`"",
             '-Port',"$Port",'-TokenFile',"`"$TokenFile`"",'-ShotDir',"`"$ShotDir`"",'-LogFile',"`"$LogFile`"")
if ($AllowExec) { $argList += '-AllowExec' }
while ($true) {
  $p = Start-Process powershell -ArgumentList $argList -WindowStyle Hidden -PassThru
  $p.WaitForExit()
  Add-Content $LogFile ('{0:yyyy-MM-dd HH:mm:ss} supervisor: bridge exited code={1}, restarting' -f (Get-Date), $p.ExitCode)
  Start-Sleep 3
}
