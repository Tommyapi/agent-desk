<#
.SYNOPSIS
  Create one AgentDesk: a standard Windows user that an AI agent drives through its own
  loopback Remote Desktop session, with its own mouse, keyboard, screen, clipboard and browser profile.

.DESCRIPTION
  Idempotent. Run from an elevated PowerShell as the person who owns the machine.
  Creates (or reuses):
    - local standard user  <Name>           (member of Remote Desktop Users, NOT Administrators)
    - folder               <Root>\<Name>     token.txt, shots\, desk.json, <Name>.rdp
    - saved RDP credential TERMSRV/127.0.0.<Index+1>
    - scheduled task       AgentDesk-<Name>-Bridge   (starts the bridge when the agent user logs on)
    - scheduled task       AgentDesk-<Name>-Up       (optional, -AutoStart: connects the desk when you log on)

  The client window is told to keep rendering while minimized
  (HKCU\Software\Microsoft\Terminal Server Client\RemoteDesktop_SuppressWhenMinimized = 2),
  so the desk can sit minimized and out of your way while the agent keeps working.

.EXAMPLE
  .\New-AgentDesk.ps1 -Name agent1 -Index 1 -AutoStart
#>
param(
  [Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9_-]{1,19}$')][string]$Name,
  [ValidateRange(1,9)][int]$Index = 1,
  [string]$Root = 'C:\AgentDesk',
  [int]$Port = 0,
  [int]$Width = 1920,
  [int]$Height = 1080,
  [switch]$AutoStart,
  [switch]$SignRdp,
  [switch]$AllowExec
)
$ErrorActionPreference = 'Stop'
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Run this from an elevated (Administrator) PowerShell.'
}
$os = Get-CimInstance Win32_OperatingSystem
if ($os.Caption -match 'Home') { throw 'Windows Home has no Remote Desktop host. Use Pro, Enterprise, Education or Server.' }
if ($Port -eq 0) { $Port = 47599 + $Index }
$Ip = "127.0.0.$($Index + 1)"
$Dir = Join-Path $Root $Name
$Bin = Join-Path $Root 'bin'
$PwFile = Join-Path $Dir 'password.dpapi'
$TokenFile = Join-Path $Dir 'token.txt'
$RdpFile = Join-Path $Dir "$Name.rdp"
$ShotDir = Join-Path $Dir 'shots'

# 0. Remote Desktop host on, client keeps rendering when minimized
Set-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
New-Item -Force 'HKCU:\Software\Microsoft\Terminal Server Client' | Out-Null
Set-ItemProperty 'HKCU:\Software\Microsoft\Terminal Server Client' -Name RemoteDesktop_SuppressWhenMinimized -Value 2 -Type DWord

# 1. folders and scripts
New-Item -ItemType Directory -Force $Dir, $Bin, $ShotDir | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'AgentDesk.Bridge.ps1'), (Join-Path $PSScriptRoot 'AgentDesk.Supervisor.ps1') $Bin -Force

# 2. user with a random password, stored DPAPI-encrypted for the current admin only
$user = Get-LocalUser -Name $Name -ErrorAction SilentlyContinue
if (-not $user) {
  $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!#%+'
  $plain = 'Ad' + (-join (1..24 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })) + '9!'
  $sec = ConvertTo-SecureString $plain -AsPlainText -Force
  $user = New-LocalUser -Name $Name -Password $sec -FullName "AgentDesk $Name" -Description 'AI agent desktop (AgentDesk)' -PasswordNeverExpires -UserMayNotChangePassword
  $sec | ConvertFrom-SecureString | Set-Content $PwFile -Encoding ascii
  'created user ' + $Name
} else {
  if (-not (Test-Path $PwFile)) { throw "User $Name exists but $PwFile is missing. Delete the user or reset its password first." }
  'user exists: ' + $Name
}
$sec = Get-Content $PwFile | ConvertTo-SecureString
$plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
$rdu = Get-LocalGroup -SID 'S-1-5-32-555'   # Remote Desktop Users, any UI language
if (-not (Get-LocalGroupMember -Group $rdu -ErrorAction SilentlyContinue | Where-Object { $_.SID -eq $user.SID })) {
  Add-LocalGroupMember -Group $rdu -Member $user
}

# 3. ACLs: the agent can read the scripts and its token, write only its shots folder
icacls $PwFile /inheritance:r /grant:r '*S-1-5-32-544:(F)' '*S-1-5-18:(F)' | Out-Null
if (-not (Test-Path $TokenFile)) {
  $bytes = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  Set-Content $TokenFile (($bytes | ForEach-Object { $_.ToString('x2') }) -join '') -NoNewline -Encoding ascii
}
icacls $Root /grant "${Name}:(RX)" | Out-Null
icacls $Bin /grant "${Name}:(OI)(CI)(RX)" | Out-Null
icacls $Dir /grant "${Name}:(RX)" | Out-Null
icacls $TokenFile /inheritance:r /grant:r '*S-1-5-32-544:(F)' '*S-1-5-18:(F)' "${Name}:(R)" | Out-Null
icacls $ShotDir /grant "${Name}:(OI)(CI)(M)" | Out-Null

# 4. RDP file: no clipboard, drive, printer or audio redirection; key combos stay on the host
$blob = $sec | ConvertFrom-SecureString
$rdp = @(
  "full address:s:$Ip", "username:s:$env:COMPUTERNAME\$Name", 'screen mode id:i:1',
  "desktopwidth:i:$Width", "desktopheight:i:$Height", 'session bpp:i:32', 'smart sizing:i:1',
  'redirectclipboard:i:0', 'redirectprinters:i:0', 'redirectdrives:i:0', 'drivestoredirect:s:',
  'redirectsmartcards:i:0', 'redirectcomports:i:0', 'redirectwebauthn:i:0', 'audiomode:i:2', 'audiocapturemode:i:0',
  'keyboardhook:i:0', 'autoreconnection enabled:i:1', 'authentication level:i:0',
  'prompt for credentials:i:0', 'promptcredentialonce:i:0', 'enablecredsspsupport:i:1',
  "password 51:b:$blob"
) -join "`r`n"
[IO.File]::WriteAllText($RdpFile, $rdp + "`r`n", [Text.Encoding]::Unicode)
icacls $RdpFile /inheritance:r /grant:r '*S-1-5-32-544:(F)' '*S-1-5-18:(F)' "$($me.Name):(F)" | Out-Null
cmdkey /generic:"TERMSRV/$Ip" /user:"$env:COMPUTERNAME\$Name" /pass:$plain | Out-Null
$plain = $null

if ($SignRdp) {
  $cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq 'CN=AgentDesk RDP Signing' } | Select-Object -First 1
  if (-not $cert) {
    $cert = New-SelfSignedCertificate -Subject 'CN=AgentDesk RDP Signing' -CertStoreLocation Cert:\LocalMachine\My -KeyUsage DigitalSignature -NotAfter (Get-Date).AddYears(10)
    $store = New-Object Security.Cryptography.X509Certificates.X509Store('Root','LocalMachine'); $store.Open('ReadWrite'); $store.Add($cert); $store.Close()
  }
  rdpsign /sha256 $cert.Thumbprint $RdpFile | Out-Null
  'rdp signed'
}

# 5. desk.json, read by Start-/Test-AgentDesk and the Python client
$cfg = [ordered]@{ name = $Name; user = $Name; ip = $Ip; port = $Port; token_file = $TokenFile; rdp = $RdpFile; shots = $ShotDir; exec = [bool]$AllowExec }
$cfg | ConvertTo-Json | Set-Content (Join-Path $Dir 'desk.json') -Encoding utf8

# 6. scheduled tasks
$sup = Join-Path $Bin 'AgentDesk.Supervisor.ps1'
$supArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$sup`" -Port $Port -TokenFile `"$TokenFile`" -ShotDir `"$ShotDir`" -LogFile `"$Dir\bridge.log`""
if ($AllowExec) { $supArgs += ' -AllowExec' }
$act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $supArgs
$trg = New-ScheduledTaskTrigger -AtLogOn -User "$env:COMPUTERNAME\$Name"
$pri = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\$Name" -LogonType Interactive -RunLevel Limited
$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName "AgentDesk-$Name-Bridge" -Action $act -Trigger $trg -Principal $pri -Settings $set -Force | Out-Null

if ($AutoStart) {
  $start = Join-Path $PSScriptRoot 'Start-AgentDesk.ps1'
  Copy-Item $start $Bin -Force
  $act2 = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Bin\Start-AgentDesk.ps1`" -Name $Name -Root `"$Root`""
  $trg2 = New-ScheduledTaskTrigger -AtLogOn -User $me.Name
  $trg2.Delay = "PT$([Math]::Min(5, $Index) * 30)S"
  $pri2 = New-ScheduledTaskPrincipal -UserId $me.Name -LogonType Interactive -RunLevel Limited
  Register-ScheduledTask -TaskName "AgentDesk-$Name-Up" -Action $act2 -Trigger $trg2 -Principal $pri2 -Settings $set -Force | Out-Null
}

if ($os.ProductType -eq 1) {
  Write-Warning ('Client editions of Windows allow one active RDP session at a time. To run a desk while you keep using the console, ' +
    'use Windows Server, or a multi-session enabler such as https://github.com/fabianosrc/RDPControl (read its notes and licence terms first).')
}
"ready: $Name  ip=$Ip  bridge=127.0.0.1:$Port"
"next:  .\Start-AgentDesk.ps1 -Name $Name    then    python client\agentdesk.py --desk $Name health"
