<#
.SYNOPSIS
  Connect an AgentDesk (loopback RDP) and keep its window minimized without taking focus.
  Never sends keys or activates windows on your desktop.
#>
param(
  [Parameter(Mandatory)][string]$Name,
  [string]$Root = 'C:\AgentDesk',
  [switch]$Restart,
  [int]$WaitSeconds = 30
)
$ErrorActionPreference = 'Stop'
$cfg = Get-Content -Raw (Join-Path (Join-Path $Root $Name) 'desk.json') | ConvertFrom-Json
if (-not ('AgentDeskWin' -as [type])) {
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class AgentDeskWin {
  [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
}
'@
}
function Get-DeskSession {
  foreach ($line in (qwinsta 2>$null)) {
    if ($line -match ('\s' + [regex]::Escape($cfg.user) + '\s+(\d+)\s+(\w+)')) { return @{ Id = [int]$matches[1]; State = $matches[2] } }
  }
}
function Get-Client {
  $rx = [regex]::Escape($cfg.rdp)
  Get-CimInstance Win32_Process -Filter "Name='mstsc.exe'" | Where-Object { $_.CommandLine -match $rx }
}
function Hide-Client($procId) {
  # SW_SHOWMINNOACTIVE (7): minimize without activating anything
  for ($i = 0; $i -lt 20; $i++) {
    $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
    if (-not $p) { return }
    if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
      if (-not [AgentDeskWin]::IsIconic($p.MainWindowHandle)) { [void][AgentDeskWin]::ShowWindowAsync($p.MainWindowHandle, 7) }
      return
    }
    Start-Sleep -Milliseconds 500
  }
}

if ($Restart) { Get-Client | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }; Start-Sleep 2 }
$s = Get-DeskSession; $c = @(Get-Client)
if ($c.Count -eq 1 -and $s -and $s.State -eq 'Active') { Hide-Client $c[0].ProcessId; "already up: session $($s.Id)"; return }
$c | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
$p = Start-Process mstsc.exe -ArgumentList "`"$($cfg.rdp)`"" -WindowStyle Minimized -PassThru
for ($i = 0; $i -lt $WaitSeconds; $i++) { $s = Get-DeskSession; if ($s -and $s.State -eq 'Active') { break }; Start-Sleep 1 }
Hide-Client $p.Id
if ($s -and $s.State -eq 'Active') { "up: session $($s.Id)  client pid $($p.Id)" } else { Write-Error "session for $($cfg.user) did not become Active"; exit 2 }
