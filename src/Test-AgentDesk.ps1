<#
.SYNOPSIS
  Pre-flight check before an agent touches its desk. Read-only: no input, no screenshots, no window changes.

.DESCRIPTION
  inputReady is true only when ALL of these hold:
    - the bridge answers /health with the right token
    - the bridge runs as the desk's own user, in its own session (not your console session)
    - the desk's RDP client window is minimized or hidden (if you opened it to watch, the agent waits)
  Exit code 0 = ready, 3 = not ready. Agents should stop on anything but 0.
#>
param(
  [Parameter(Mandatory)][string]$Name,
  [string]$Root = 'C:\AgentDesk',
  [int]$TimeoutSec = 5
)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content -Raw (Join-Path (Join-Path $Root $Name) 'desk.json') | ConvertFrom-Json
if (-not ('AgentDeskView' -as [type])) {
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class AgentDeskView {
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr w);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr w);
  [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
}
'@
}
$console = [AgentDeskView]::WTSGetActiveConsoleSessionId()
$result = [ordered]@{ desk = $Name; console = $console; user = $null; session = $null; identityOK = $false; view = 'no-client'; inputReady = $false; error = $null }
try {
  $token = (Get-Content -Raw $cfg.token_file).Trim()
  $h = Invoke-RestMethod -Method Post -Uri "http://127.0.0.1:$($cfg.port)/health" -Headers @{ 'X-Token' = $token } -Body '{}' -ContentType 'application/json' -TimeoutSec $TimeoutSec
  $result.user = $h.user; $result.session = $h.session
  $result.identityOK = ($h.ok -eq $true -and $h.user -eq $cfg.user -and $h.session -gt 0 -and $h.session -ne $console)
  $rx = [regex]::Escape($cfg.rdp)
  $clients = @(Get-CimInstance Win32_Process -Filter "Name='mstsc.exe'" | Where-Object { $_.CommandLine -match $rx })
  if ($clients.Count -gt 1) { throw 'more than one client for this desk' }
  if ($clients.Count -eq 1) {
    $p = Get-Process -Id $clients[0].ProcessId
    $w = $p.MainWindowHandle
    $result.view = if ($w -eq [IntPtr]::Zero -or -not [AgentDeskView]::IsWindowVisible($w)) { 'hidden' } elseif ([AgentDeskView]::IsIconic($w)) { 'minimized' } else { 'visible' }
  }
  $result.inputReady = $result.identityOK -and $result.view -in 'hidden','minimized'
} catch { $result.error = $_.Exception.Message }
$result | ConvertTo-Json -Compress
if (-not $result.inputReady) { exit 3 }
