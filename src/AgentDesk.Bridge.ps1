# AgentDesk bridge. Runs INSIDE the agent's own Windows session (started at the agent user's logon).
# Listens on 127.0.0.1:<Port>, requires header X-Token, and performs real input (SendInput)
# inside this session only. Your console session's mouse, keyboard and clipboard are never touched.
param(
  [Parameter(Mandatory)][int]$Port,
  [Parameter(Mandatory)][string]$TokenFile,
  [string]$ShotDir = (Join-Path $PSScriptRoot 'shots'),
  [string]$LogFile = (Join-Path $PSScriptRoot 'bridge.log'),
  [int]$KeepShots = 400,
  [switch]$AllowExec
)
$ErrorActionPreference = 'Stop'
$Token = (Get-Content -Raw $TokenFile).Trim()
if ($Token.Length -lt 32) { throw 'token must be at least 32 characters' }
New-Item -ItemType Directory -Force $ShotDir | Out-Null
function Log($m) { Add-Content -Path $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $m) }

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
if (-not ('AgentDeskInput' -as [type])) {
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class AgentDeskInput {
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] public struct INPUTU { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public INPUTU u; }
  public struct POINT { public int X, Y; }
  [DllImport("user32.dll", SetLastError=true)] public static extern uint SendInput(uint n, INPUT[] i, int cb);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern short VkKeyScanW(char c);
  [DllImport("user32.dll")] public static extern uint MapVirtualKeyW(uint code, uint type);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  static INPUT M(uint f, uint data){ var i=new INPUT(); i.type=0; i.u.mi.dwFlags=f; i.u.mi.mouseData=data; return i; }
  public static void Mouse(uint flags, uint data){ SendInput(1, new[]{ M(flags,data) }, Marshal.SizeOf(typeof(INPUT))); }
  public static void Key(ushort vk, bool up, bool ext){
    var i=new INPUT(); i.type=1; i.u.ki.wVk=vk; i.u.ki.wScan=(ushort)MapVirtualKeyW(vk,0);
    i.u.ki.dwFlags=(uint)((up?2:0)|(ext?1:0)); SendInput(1,new[]{i},Marshal.SizeOf(typeof(INPUT))); }
  public static void Uni(char c, bool up){
    var i=new INPUT(); i.type=1; i.u.ki.wScan=c; i.u.ki.dwFlags=(uint)(4|(up?2:0)); SendInput(1,new[]{i},Marshal.SizeOf(typeof(INPUT))); }
}
'@
}
[AgentDeskInput]::SetProcessDPIAware() | Out-Null
$Rng = New-Object Random
$script:ShotN = 0

$VK = @{ enter=0x0D; return=0x0D; tab=0x09; esc=0x1B; escape=0x1B; backspace=0x08; delete=0x2E; del=0x2E; space=0x20;
  left=0x25; up=0x26; right=0x27; down=0x28; home=0x24; end=0x23; pageup=0x21; pagedown=0x22;
  ctrl=0x11; control=0x11; shift=0x10; alt=0x12; win=0x5B; f1=0x70; f2=0x71; f3=0x72; f4=0x73; f5=0x74; f6=0x75;
  f7=0x76; f8=0x77; f9=0x78; f10=0x79; f11=0x7A; f12=0x7B }
$EXT = @(0x25,0x26,0x27,0x28,0x24,0x23,0x21,0x22,0x2E,0x5B)

function Move-Human([int]$X, [int]$Y) {
  $p = New-Object AgentDeskInput+POINT; [AgentDeskInput]::GetCursorPos([ref]$p) | Out-Null
  $sx = $p.X; $sy = $p.Y; $dist = [Math]::Sqrt(($X-$sx)*($X-$sx) + ($Y-$sy)*($Y-$sy))
  $cx = ($sx+$X)/2 + $Rng.Next(-[int]([Math]::Min(150,$dist/3+5)), [int]([Math]::Min(150,$dist/3+5)))
  $cy = ($sy+$Y)/2 + $Rng.Next(-[int]([Math]::Min(110,$dist/4+5)), [int]([Math]::Min(110,$dist/4+5)))
  $n = [Math]::Max(12, [Math]::Min(70, [int]($dist/14) + $Rng.Next(8,20)))
  for ($i = 1; $i -le $n; $i++) {
    $t = $i/$n; $e = $t*$t*(3-2*$t)
    $bx = (1-$e)*(1-$e)*$sx + 2*(1-$e)*$e*$cx + $e*$e*$X
    $by = (1-$e)*(1-$e)*$sy + 2*(1-$e)*$e*$cy + $e*$e*$Y
    [AgentDeskInput]::SetCursorPos([int]$bx, [int]$by) | Out-Null
    [AgentDeskInput]::Mouse(0x0001, 0)
    Start-Sleep -Milliseconds ($Rng.Next(5,16))
  }
  [AgentDeskInput]::SetCursorPos($X, $Y) | Out-Null; [AgentDeskInput]::Mouse(0x0001, 0)
}
function Click([int]$X, [int]$Y, [string]$Button = 'left', [int]$Count = 1) {
  Move-Human $X $Y; Start-Sleep -Milliseconds ($Rng.Next(90,260))
  $d, $u = switch ($Button) { 'right' {0x0008,0x0010} 'middle' {0x0020,0x0040} default {0x0002,0x0004} }
  for ($k = 0; $k -lt $Count; $k++) {
    [AgentDeskInput]::Mouse($d,0); Start-Sleep -Milliseconds ($Rng.Next(60,130)); [AgentDeskInput]::Mouse($u,0)
    if ($k -lt $Count-1) { Start-Sleep -Milliseconds ($Rng.Next(70,140)) }
  }
}
function Type-Text([string]$Text, [int]$MinMs = 40, [int]$MaxMs = 140) {
  foreach ($c in $Text.ToCharArray()) {
    $v = [AgentDeskInput]::VkKeyScanW($c)
    if ($v -ne -1 -and [int]$c -lt 128) {
      $vk = [uint16]($v -band 0xFF); $sh = ($v -band 0x100) -ne 0
      if ($sh) { [AgentDeskInput]::Key(0x10,$false,$false) }
      [AgentDeskInput]::Key($vk,$false,$false); Start-Sleep -Milliseconds ($Rng.Next(25,70)); [AgentDeskInput]::Key($vk,$true,$false)
      if ($sh) { [AgentDeskInput]::Key(0x10,$true,$false) }
    } else { [AgentDeskInput]::Uni($c,$false); [AgentDeskInput]::Uni($c,$true) }   # CJK and emoji go in as Unicode
    Start-Sleep -Milliseconds ($Rng.Next($MinMs,$MaxMs))
  }
}
function Press-Keys([string]$Combo) {
  $parts = $Combo.ToLower().Split('+') | ForEach-Object { $_.Trim() }
  $codes = foreach ($p in $parts) {
    if ($VK.ContainsKey($p)) { $VK[$p] }
    elseif ($p.Length -eq 1) { [AgentDeskInput]::VkKeyScanW([char]$p) -band 0xFF }
    else { throw "unknown key $p" }
  }
  foreach ($c in $codes) { [AgentDeskInput]::Key([uint16]$c,$false,($EXT -contains $c)); Start-Sleep -Milliseconds ($Rng.Next(30,70)) }
  [array]::Reverse($codes)
  foreach ($c in $codes) { [AgentDeskInput]::Key([uint16]$c,$true,($EXT -contains $c)); Start-Sleep -Milliseconds ($Rng.Next(20,50)) }
}
function Drag([int]$X1, [int]$Y1, [int]$X2, [int]$Y2, [int]$Ms = 900) {
  Move-Human $X1 $Y1; Start-Sleep -Milliseconds ($Rng.Next(150,320))
  [AgentDeskInput]::Mouse(0x0002,0); Start-Sleep -Milliseconds ($Rng.Next(120,260))
  $n = [Math]::Max(25, [int]($Ms/18))
  for ($i = 1; $i -le $n; $i++) {
    $t = $i/$n; $e = if ($t -lt 0.5) { 2*$t*$t } else { 1 - [Math]::Pow(-2*$t+2,2)/2 }
    [AgentDeskInput]::SetCursorPos([int]($X1+($X2-$X1)*$e), [int]($Y1+($Y2-$Y1)*$e + $Rng.Next(-1,2))) | Out-Null
    Start-Sleep -Milliseconds ([int]($Ms/$n) + $Rng.Next(0,9))
  }
  [AgentDeskInput]::SetCursorPos($X2,$Y2) | Out-Null; Start-Sleep -Milliseconds 200
  [AgentDeskInput]::Mouse(0x0004,0)
}
function Shot([string]$Name) {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height; $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.X, $b.Y, 0, 0, $bmp.Size); $g.Dispose()
  if (-not $Name) { $Name = 'shot-{0:yyyyMMdd-HHmmss-fff}.png' -f (Get-Date) }
  $Name = [IO.Path]::GetFileName($Name)
  $path = Join-Path $ShotDir $Name; $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  $script:ShotN++
  if ($script:ShotN % 50 -eq 1) {
    Get-ChildItem $ShotDir -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip $KeepShots | Remove-Item -Force -ErrorAction SilentlyContinue
  }
  @{ ok = $true; path = $path; width = $b.Width; height = $b.Height }
}

function Handle($path, $a) {
  switch ($path) {
    '/health' {
      $p = New-Object AgentDeskInput+POINT; [AgentDeskInput]::GetCursorPos([ref]$p) | Out-Null
      $s = [System.Windows.Forms.SystemInformation]::VirtualScreen
      return @{ ok = $true; user = $env:USERNAME; session = (Get-Process -Id $PID).SessionId; cursor = @($p.X,$p.Y); screen = @($s.Width,$s.Height); exec = [bool]$AllowExec }
    }
    '/shot'   { return (Shot $a.name) }
    '/move'   { Move-Human $a.x $a.y; return @{ ok = $true } }
    '/click'  {
      $btn = if ($a.button) { $a.button } else { 'left' }; $cnt = if ($a.count) { [int]$a.count } else { 1 }
      Click $a.x $a.y $btn $cnt; Start-Sleep -Milliseconds 300
      if ($a.shot) { return (Shot $null) }; return @{ ok = $true }
    }
    '/type'   { Type-Text ([string]$a.text); return @{ ok = $true } }
    '/key'    { Press-Keys ([string]$a.keys); return @{ ok = $true } }
    '/drag'   { $ms = if ($a.ms) { [int]$a.ms } else { 900 }; Drag $a.x1 $a.y1 $a.x2 $a.y2 $ms; return @{ ok = $true } }
    '/scroll' {
      $n = if ($a.clicks) { [int]$a.clicks } else { -3 }; if ($null -ne $a.x) { Move-Human $a.x $a.y }
      $delta = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int](120*[Math]::Sign($n))), 0)
      for ($i = 0; $i -lt [Math]::Abs($n); $i++) { [AgentDeskInput]::Mouse(0x0800, $delta); Start-Sleep -Milliseconds ($Rng.Next(60,160)) }
      return @{ ok = $true }
    }
    '/run'    {
      $argList = @($a.args | Where-Object { $_ })
      $p = if ($argList.Count) { Start-Process -FilePath $a.file -ArgumentList $argList -PassThru } else { Start-Process -FilePath $a.file -PassThru }
      return @{ ok = $true; pid = $p.Id }
    }
    '/exec'   {
      if (-not $AllowExec) { throw 'exec disabled (start the bridge with -AllowExec)' }
      $to = if ($a.timeout) { [int]$a.timeout } else { 60 }
      $tmp = Join-Path $env:TEMP ('agentdesk-' + [guid]::NewGuid().ToString('N'))
      $full = '[Console]::OutputEncoding=[Text.Encoding]::UTF8; $ProgressPreference=''SilentlyContinue''; ' + [string]$a.cmd
      $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($full))
      $p = Start-Process powershell -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-EncodedCommand',$enc -WindowStyle Hidden -RedirectStandardOutput "$tmp.out" -RedirectStandardError "$tmp.err" -PassThru
      $timedOut = -not $p.WaitForExit($to*1000)
      if ($timedOut) { try { $p.Kill() } catch {} }
      $out = ''
      foreach ($f in "$tmp.out","$tmp.err") { if (Test-Path $f) { $out += [IO.File]::ReadAllText($f,[Text.Encoding]::UTF8); Remove-Item $f -Force -ErrorAction SilentlyContinue } }
      return @{ ok = (-not $timedOut); output = $out; timed_out = $timedOut }
    }
    default   { throw "unknown path $path" }
  }
}

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
$listener.Start(); Log "bridge started pid=$PID session=$((Get-Process -Id $PID).SessionId) port=$Port"
while ($true) {
  $client = $listener.AcceptTcpClient()
  try {
    $client.ReceiveTimeout = 15000; $st = $client.GetStream()
    $ms = New-Object IO.MemoryStream; $one = New-Object byte[] 1; $tail = 0
    while ($true) {
      $n = $st.Read($one,0,1); if ($n -le 0) { break }
      $ms.WriteByte($one[0]); $tail = (($tail -shl 8) -bor $one[0]) -band 0xFFFFFFFF
      if ($tail -eq 0x0D0A0D0A) { break }; if ($ms.Length -gt 65536) { throw 'header too large' }
    }
    $lines = [Text.Encoding]::ASCII.GetString($ms.ToArray()) -split "`r`n"; $hdr = @{}
    foreach ($h in $lines[1..($lines.Count-1)]) { if ($h -match '^([^:]+):\s*(.*)$') { $hdr[$matches[1].ToLower()] = $matches[2] } }
    $len = if ($hdr['content-length']) { [int]$hdr['content-length'] } else { 0 }
    if ($len -gt 1048576) { throw 'body too large' }
    $buf = New-Object byte[] $len; $got = 0
    while ($got -lt $len) { $r = $st.Read($buf,$got,$len-$got); if ($r -le 0) { break }; $got += $r }
    $path = $lines[0].Split(' ')[1]
    if ($hdr['x-token'] -cne $Token) { $code = 401; $res = @{ ok = $false; error = 'bad token' } }
    else {
      try {
        $body = if ($got -gt 0) { [Text.Encoding]::UTF8.GetString($buf,0,$got) | ConvertFrom-Json } else { [pscustomobject]@{} }
        $res = Handle $path $body; $code = 200
      } catch { $code = 500; $res = @{ ok = $false; error = $_.Exception.Message }; Log "ERR $path $($_.Exception.Message)" }
    }
    $json = [Text.Encoding]::UTF8.GetBytes(($res | ConvertTo-Json -Compress -Depth 5))
    $head = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $code OK`r`nContent-Type: application/json; charset=utf-8`r`nContent-Length: $($json.Length)`r`nConnection: close`r`n`r`n")
    $st.Write($head,0,$head.Length); $st.Write($json,0,$json.Length); $st.Flush()
  } catch { Log "conn error $($_.Exception.Message)" } finally { $client.Close() }
}
