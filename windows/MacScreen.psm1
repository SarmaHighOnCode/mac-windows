Set-StrictMode -Version 2.0

# ---------------- Apollo config round-trip ----------------

function ConvertFrom-ApolloConf {
  [CmdletBinding()]
  param([AllowEmptyCollection()][AllowNull()][string[]]$Lines)
  $conf = New-Object System.Collections.Specialized.OrderedDictionary
  $n = 0
  foreach ($line in @($Lines)) {
    $n++
    $trim = $line.Trim()
    $idx = $line.IndexOf('=')
    if ($trim.Length -eq 0 -or $trim.StartsWith('#') -or $idx -lt 1) {
      $conf["#line:$n"] = $line
      continue
    }
    $key = $line.Substring(0, $idx).Trim()
    $val = $line.Substring($idx + 1).Trim()
    $conf[$key] = $val
    if ($line -ne "$key = $val") { $conf["#raw:$key"] = $line }   # remember odd formatting
  }
  return ,$conf
}

function ConvertTo-ApolloConf {
  [CmdletBinding()]
  param([Parameter(Mandatory)]$Conf)
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($k in @($Conf.Keys)) {
    if ($k.StartsWith('#line:')) { $out.Add([string]$Conf[$k]); continue }
    if ($k.StartsWith('#raw:'))  { continue }
    $raw = $null
    if ($Conf.Contains("#raw:$k")) {
      $raw = [string]$Conf["#raw:$k"]
      $i = $raw.IndexOf('=')
      if ($raw.Substring($i + 1).Trim() -ne [string]$Conf[$k]) { $raw = $null }
    }
    if ($null -ne $raw) { $out.Add($raw) } else { $out.Add("$k = $($Conf[$k])") }
  }
  return $out.ToArray()
}

function Merge-ApolloConf {
  [CmdletBinding()]
  param([Parameter(Mandatory)]$Conf, [Parameter(Mandatory)][hashtable]$Desired)
  $new = New-Object System.Collections.Specialized.OrderedDictionary
  foreach ($k in @($Conf.Keys)) { $new[$k] = $Conf[$k] }
  foreach ($k in @($Desired.Keys | Sort-Object)) { $new[[string]$k] = [string]$Desired[$k] }
  return ,$new
}


# ---------------- setup / restore ----------------

$script:DefaultApolloDir = 'C:\Program Files\Apollo'
$script:ApolloService    = 'ApolloService'

function Get-MacScreenDesiredConf {
  # Keys verified against Apollo 0.4.6 assets\web (config-*.js):
  #  dd_configuration_option: disabled | verify_only | ensure_active | ensure_primary | ensure_only_display
  #  isolated_virtual_display_option: disabled (default) | enabled (would move the virtual display to a far corner)
  # Hardening (also verified in config-*.js):
  #  origin_web_ui_allowed: pc | lan (default) | wan  -> pc = Web UI only from this PC
  #  lan_encryption_mode:   0 (default, off) | 1 | 2  -> 2 = stream must be encrypted
  # Keep the ROG panel untouched (a non-virtual app such as "Desktop" otherwise switches it to the
  # client's resolution/fps, e.g. 1920x1200@165 -> 1920x1080@60). The virtual display still gets
  # the client's resolution.
  #  dd_resolution_option / dd_refresh_rate_option: disabled | auto (default) | manual
  # double_refreshrate: Apollo creates its own virtual display at 2x the stream rate (fresher frames).
  # Only used when Apollo makes the display itself (fallback without the Virtual Display Driver).
  return @{
    stream_audio                    = 'disabled'  # sound stays on the ROG, as with a real second monitor
    double_refreshrate              = 'enabled'
    dd_resolution_option            = 'disabled'
    dd_refresh_rate_option          = 'disabled'
    dd_configuration_option         = 'verify_only'
    isolated_virtual_display_option = 'disabled'
    origin_web_ui_allowed           = 'pc'
    lan_encryption_mode             = '2'
  }
}

function Get-MacScreenServiceStartMode {
  $s = Get-CimInstance Win32_Service -Filter "Name='$($script:ApolloService)'" -ErrorAction SilentlyContinue
  if ($s) { return [string]$s.StartMode }   # Auto | Manual | Disabled
  return ''
}

# Apollo 0.4.6 is affected by CVE-2026-32253 (pairing can be bypassed from the same network),
# so its firewall rules are limited to the iPhone Personal Hotspot range, where only the user's
# own devices are present.
$script:AllowedRemote = '172.20.10.0/28'

function Get-MacScreenAllowedRemote { return $script:AllowedRemote }

function Test-MacScreenInAllowedRange {
  # Pure: is this IPv4 address inside 172.20.10.0/28 (172.20.10.0 - 172.20.10.15)?
  [CmdletBinding()] param([AllowNull()][AllowEmptyString()][string]$IPv4)
  if ($IPv4 -match '^172\.20\.10\.(\d{1,3})$') { return ([int]$Matches[1] -le 15) }
  return $false
}

function Get-MacScreenFirewallRemote {
  # Distinct RemoteAddress values across the inbound rules named Apollo.
  $rules = @(Get-NetFirewallRule -DisplayName 'Apollo' -ErrorAction SilentlyContinue | Where-Object { $_.Direction -eq 'Inbound' })
  $vals = @()
  foreach ($r in $rules) { $vals += @(($r | Get-NetFirewallAddressFilter).RemoteAddress) }
  return @($vals | Sort-Object -Unique)
}

function Set-MacScreenFirewallScope {
  [CmdletBinding()] param([string]$RemoteAddress = $script:AllowedRemote)
  $rules = @(Get-NetFirewallRule -DisplayName 'Apollo' -ErrorAction SilentlyContinue | Where-Object { $_.Direction -eq 'Inbound' })
  if ($rules.Count -eq 0) { throw 'No inbound firewall rule named Apollo was found.' }
  foreach ($r in $rules) { $r | Set-NetFirewallRule -RemoteAddress $RemoteAddress }
}

function Start-MacScreenApollo {
  # Mac screen first (Apollo streams the signed VDD screen), then Apollo.
  $on = Enable-MacScreenVdd
  Start-Service -Name $script:ApolloService
  return $on
}

function Stop-MacScreenApollo {
  Stop-Service -Name $script:ApolloService -Force
  Disable-MacScreenVdd
}

function Test-MacScreenElevated {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-MacScreenConfLines {
  param([string]$Path, [string[]]$Lines)
  # UTF-8 without BOM: Apollo's parser does not want one.
  [IO.File]::WriteAllLines($Path, [string[]]$Lines, (New-Object Text.UTF8Encoding($false)))
}

function Restart-MacScreenApollo {
  Restart-Service -Name $script:ApolloService -Force
}

function Invoke-MacScreenSetup {
  [CmdletBinding()]
  param([string]$ApolloDir = $script:DefaultApolloDir, [switch]$NoRestart)
  $cfgDir = Join-Path $ApolloDir 'config'
  if (-not (Test-Path -LiteralPath $cfgDir)) { throw "Apollo is not installed (no folder $cfgDir)." }
  $conf = Join-Path $cfgDir 'sunshine.conf'
  $bak  = Join-Path $cfgDir 'sunshine.conf.macscreen.bak'

  $lines = @()
  if (Test-Path -LiteralPath $conf) { $lines = @(Get-Content -LiteralPath $conf) }
  $desired = Get-MacScreenDesiredConf
  $newLines = @(ConvertTo-ApolloConf (Merge-ApolloConf (ConvertFrom-ApolloConf $lines) $desired))

  $changed = -not (($newLines.Count -eq $lines.Count) -and (@(Compare-Object $newLines $lines -SyncWindow 0).Count -eq 0))
  if ($changed) {
    if ((Test-Path -LiteralPath $conf) -and -not (Test-Path -LiteralPath $bak)) {
      Copy-Item -LiteralPath $conf -Destination $bak      # never overwrites an existing backup
    }
    Write-MacScreenConfLines -Path $conf -Lines $newLines
    # Restart only a running Apollo so it reads the new config; never start a stopped one.
    if (-not $NoRestart) {
      $svc = Get-Service -Name $script:ApolloService -ErrorAction SilentlyContinue
      if ($svc -and $svc.Status -eq 'Running') { Restart-MacScreenApollo }
    }
  }
  if (-not $NoRestart) {
    # Apollo should only run while the Mac screen is in use: start it with `macscreen.ps1 start`.
    Set-Service -Name $script:ApolloService -StartupType Manual
    Set-MacScreenFirewallScope
  }
  [pscustomobject]@{ Changed = $changed; BackupPath = $bak; Keys = @($desired.Keys | Sort-Object) }
}

function Get-MacScreenVddDeviceId {
  # device_id of the "VDD by MTT" screen in the latest device list Apollo logged at startup (pure).
  # Nothing when there is no list, no VDD screen, or more than one.
  [CmdletBinding()] param([AllowEmptyString()][string]$LogText)
  $m = [regex]::Matches($LogText, 'Currently available display devices:\s*(\[[\s\S]*?\n\])')
  if ($m.Count -eq 0) { return }
  try { $devs = @($m[$m.Count - 1].Groups[1].Value | ConvertFrom-Json) } catch { return }
  $v = @($devs | ForEach-Object { $_ } | Where-Object { $_.friendly_name -eq 'VDD by MTT' })
  if ($v.Count -eq 1) { return [string]$v[0].device_id }
}

function Set-MacScreenAppVirtualDisplay {
  # apps.json text -> the same text with "virtual-display" set for one app (pure).
  [CmdletBinding()] param([Parameter(Mandatory)][string]$Json, [Parameter(Mandatory)][string]$AppName, [bool]$Enabled)
  $o = $Json | ConvertFrom-Json
  $app = @($o.apps | Where-Object { $_.name -eq $AppName })
  if ($app.Count -eq 0) { throw "Apollo has no app named '$AppName'." }
  foreach ($a in $app) {
    if ($a.PSObject.Properties['virtual-display']) { $a.'virtual-display' = $Enabled }
    else { $a | Add-Member -NotePropertyName 'virtual-display' -NotePropertyValue $Enabled }
  }
  return ($o | ConvertTo-Json -Depth 10)
}

function Invoke-MacScreenUseVdd {
  # Point Apollo at the Virtual Display Driver screen: output_name = its device id, and the app
  # stops creating Apollo's own (SudoVDA) display. Backs up both files first. Needs admin.
  [CmdletBinding()] param([string]$ApolloDir = $script:DefaultApolloDir, [string]$AppName = 'Mac Screen')
  $cfgDir = Join-Path $ApolloDir 'config'
  $conf = Join-Path $cfgDir 'sunshine.conf'; $apps = Join-Path $cfgDir 'apps.json'; $log = Join-Path $cfgDir 'sunshine.log'
  if (-not (Enable-MacScreenVdd)) { throw 'No Virtual Display Driver screen found. Install the driver first (see README).' }
  $svc = Get-Service -Name $script:ApolloService
  $wasRunning = $svc.Status -eq 'Running'
  Restart-MacScreenApollo        # Apollo lists the screens it can see when it starts
  $id = $null
  for ($i = 0; $i -lt 20 -and -not $id; $i++) {
    Start-Sleep -Seconds 1
    try { $id = Get-MacScreenVddDeviceId ([IO.File]::ReadAllText($log)) } catch { }
  }
  if (-not $id) { throw 'Apollo did not list the Virtual Display Driver screen. Nothing was changed.' }
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  Copy-Item -LiteralPath $conf -Destination "$conf.pre-vdd-$stamp.bak"
  Copy-Item -LiteralPath $apps -Destination "$apps.pre-vdd-$stamp.bak"
  $lines = @(ConvertTo-ApolloConf (Merge-ApolloConf (ConvertFrom-ApolloConf @(Get-Content -LiteralPath $conf)) @{ output_name = $id }))
  Write-MacScreenConfLines -Path $conf -Lines $lines
  $newApps = Set-MacScreenAppVirtualDisplay -Json ([IO.File]::ReadAllText($apps)) -AppName $AppName -Enabled $false
  [IO.File]::WriteAllText($apps, $newApps, (New-Object Text.UTF8Encoding($false)))
  if ($wasRunning) { Restart-MacScreenApollo } else { Stop-MacScreenApollo }
  [pscustomobject]@{ DeviceId = $id; Backup = "*.pre-vdd-$stamp.bak" }
}

function Restore-MacScreenConf {
  [CmdletBinding()]
  param([string]$ApolloDir = $script:DefaultApolloDir, [switch]$NoRestart)
  $cfgDir = Join-Path $ApolloDir 'config'
  $bak = Join-Path $cfgDir 'sunshine.conf.macscreen.bak'
  if (-not (Test-Path -LiteralPath $bak)) { throw "No backup found at $bak. Nothing to restore." }
  Copy-Item -LiteralPath $bak -Destination (Join-Path $cfgDir 'sunshine.conf') -Force
  if (-not $NoRestart) {
    Set-Service -Name $script:ApolloService -StartupType Automatic   # as Apollo's installer left it
    Set-MacScreenFirewallScope -RemoteAddress 'Any'
    Restart-MacScreenApollo
  }
}


# ---------------- displays: enumerate, arrange, scale ----------------

$script:NativeLoaded = $false
function Initialize-MacScreenNative {
  if ($script:NativeLoaded) { return }
  if (-not ('MacScreen.Native' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace MacScreen {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DISPLAY_DEVICE {
    public int cb;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]  public string DeviceName;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
    public int StateFlags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
  }
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public ushort dmSpecVersion; public ushort dmDriverVersion; public ushort dmSize; public ushort dmDriverExtra;
    public uint dmFields;
    public int dmPositionX; public int dmPositionY; public uint dmDisplayOrientation; public uint dmDisplayFixedOutput;
    public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public ushort dmLogPixels; public uint dmBitsPerPel; public uint dmPelsWidth; public uint dmPelsHeight;
    public uint dmDisplayFlags; public uint dmDisplayFrequency; public uint dmICMMethod; public uint dmICMIntent;
    public uint dmMediaType; public uint dmDitherType; public uint dmReserved1; public uint dmReserved2;
    public uint dmPanningWidth; public uint dmPanningHeight;
  }
  public static class Native {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool EnumDisplayDevices(string device, uint index, ref DISPLAY_DEVICE dd, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern bool EnumDisplaySettingsEx(string device, int mode, ref DEVMODE dm, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int ChangeDisplaySettingsEx(string device, ref DEVMODE dm, IntPtr hwnd, uint flags, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int ChangeDisplaySettingsEx(string device, IntPtr dm, IntPtr hwnd, uint flags, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern int SetDisplayConfig(uint numPaths, IntPtr paths, uint numModes, IntPtr modes, uint flags);

    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint paths, IntPtr pathArr, ref uint modes, IntPtr modeArr, IntPtr topo);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(IntPtr packet);
    [DllImport("user32.dll")] static extern int DisplayConfigSetDeviceInfo(IntPtr packet);

    // Finds adapterId (LUID lo/hi) and source id of the active path whose GDI name matches.
    static bool FindSource(string gdiName, out int luidLo, out int luidHi, out uint id) {
      luidLo = 0; luidHi = 0; id = 0;
      uint np, nm;
      if (GetDisplayConfigBufferSizes(2, out np, out nm) != 0) return false;
      IntPtr paths = Marshal.AllocHGlobal((int)np * 72);
      IntPtr modes = Marshal.AllocHGlobal((int)nm * 64);
      try {
        if (QueryDisplayConfig(2, ref np, paths, ref nm, modes, IntPtr.Zero) != 0) return false;
        for (int i = 0; i < np; i++) {
          IntPtr p = IntPtr.Add(paths, i * 72);
          int lo = Marshal.ReadInt32(p, 0), hi = Marshal.ReadInt32(p, 4); int sid = Marshal.ReadInt32(p, 8);
          IntPtr pk = Marshal.AllocHGlobal(84);
          try {
            for (int b = 0; b < 84; b += 4) Marshal.WriteInt32(pk, b, 0);
            Marshal.WriteInt32(pk, 0, 1); Marshal.WriteInt32(pk, 4, 84);
            Marshal.WriteInt32(pk, 8, lo); Marshal.WriteInt32(pk, 12, hi); Marshal.WriteInt32(pk, 16, sid);
            if (DisplayConfigGetDeviceInfo(pk) != 0) continue;
            string name = Marshal.PtrToStringUni(IntPtr.Add(pk, 20), 32).TrimEnd('\0');
            if (String.Equals(name, gdiName, StringComparison.OrdinalIgnoreCase)) {
              luidLo = lo; luidHi = hi; id = (uint)sid; return true;
            }
          } finally { Marshal.FreeHGlobal(pk); }
        }
        return false;
      } finally { Marshal.FreeHGlobal(paths); Marshal.FreeHGlobal(modes); }
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MEMSTATUS { public uint dwLength; public uint dwMemoryLoad; public ulong ullTotalPhys; public ulong ullAvailPhys;
      public ulong ullTotalPageFile; public ulong ullAvailPageFile; public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExtendedVirtual; }
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref MEMSTATUS m);
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    // totalPhys, availPhys, commitLimit, commitAvail (bytes)
    public static ulong[] Memory() {
      MEMSTATUS m = new MEMSTATUS(); m.dwLength = (uint)Marshal.SizeOf(typeof(MEMSTATUS));
      if (!GlobalMemoryStatusEx(ref m)) return null;
      return new ulong[] { m.ullTotalPhys, m.ullAvailPhys, m.ullTotalPageFile, m.ullAvailPageFile };
    }
    // idle, kernel (includes idle), user  (100 ns units)
    public static long[] CpuTimes() { long i, k, u; if (!GetSystemTimes(out i, out k, out u)) return null; return new long[] { i, k, u }; }

    // Source (desktop) size and target signal size/refresh of the active path with this GDI name.
    public static bool GetSignal(string gdiName, out int srcW, out int srcH, out int sigW, out int sigH, out double hz) {
      srcW = srcH = sigW = sigH = 0; hz = 0;
      uint np, nm;
      if (GetDisplayConfigBufferSizes(2, out np, out nm) != 0) return false;
      IntPtr paths = Marshal.AllocHGlobal((int)np * 72), modes = Marshal.AllocHGlobal((int)nm * 64);
      try {
        if (QueryDisplayConfig(2, ref np, paths, ref nm, modes, IntPtr.Zero) != 0) return false;
        for (int i = 0; i < np; i++) {
          IntPtr p = IntPtr.Add(paths, i * 72);
          int lo = Marshal.ReadInt32(p, 0), hi = Marshal.ReadInt32(p, 4), sid = Marshal.ReadInt32(p, 8);
          int sIdx = Marshal.ReadInt32(p, 12), tIdx = Marshal.ReadInt32(p, 32);
          IntPtr pk = Marshal.AllocHGlobal(84);
          string name;
          try {
            for (int b = 0; b < 84; b += 4) Marshal.WriteInt32(pk, b, 0);
            Marshal.WriteInt32(pk, 0, 1); Marshal.WriteInt32(pk, 4, 84);
            Marshal.WriteInt32(pk, 8, lo); Marshal.WriteInt32(pk, 12, hi); Marshal.WriteInt32(pk, 16, sid);
            if (DisplayConfigGetDeviceInfo(pk) != 0) continue;
            name = Marshal.PtrToStringUni(IntPtr.Add(pk, 20), 32).TrimEnd('\0');
          } finally { Marshal.FreeHGlobal(pk); }
          if (!String.Equals(name, gdiName, StringComparison.OrdinalIgnoreCase)) continue;
          if (sIdx >= 0 && sIdx < nm) { IntPtr m = IntPtr.Add(modes, sIdx * 64); srcW = Marshal.ReadInt32(m, 16); srcH = Marshal.ReadInt32(m, 20); }
          if (tIdx >= 0 && tIdx < nm) {
            IntPtr m = IntPtr.Add(modes, tIdx * 64);
            uint vn = (uint)Marshal.ReadInt32(m, 32), vd = (uint)Marshal.ReadInt32(m, 36);
            sigW = Marshal.ReadInt32(m, 40); sigH = Marshal.ReadInt32(m, 44); hz = vd == 0 ? 0 : (double)vn / vd;
          }
          return true;
        }
        return false;
      } finally { Marshal.FreeHGlobal(paths); Marshal.FreeHGlobal(modes); }
    }

    // Undocumented DISPLAYCONFIG_DEVICE_INFO type -3: get DPI scale (relative to the recommended step).
    public static int GetScale(string gdiName, out int min, out int cur, out int max) {
      min = 0; cur = 0; max = 0; int lo, hi; uint id;
      if (!FindSource(gdiName, out lo, out hi, out id)) return -1;
      IntPtr pk = Marshal.AllocHGlobal(32);
      try {
        for (int b = 0; b < 32; b += 4) Marshal.WriteInt32(pk, b, 0);
        Marshal.WriteInt32(pk, 0, -3); Marshal.WriteInt32(pk, 4, 32);
        Marshal.WriteInt32(pk, 8, lo); Marshal.WriteInt32(pk, 12, hi); Marshal.WriteInt32(pk, 16, (int)id);
        int r = DisplayConfigGetDeviceInfo(pk);
        if (r == 0) { min = Marshal.ReadInt32(pk, 20); cur = Marshal.ReadInt32(pk, 24); max = Marshal.ReadInt32(pk, 28); }
        return r;
      } finally { Marshal.FreeHGlobal(pk); }
    }

    // Undocumented type -4: set DPI scale (relative index).
    public static int SetScale(string gdiName, int rel) {
      int lo, hi; uint id;
      if (!FindSource(gdiName, out lo, out hi, out id)) return -1;
      IntPtr pk = Marshal.AllocHGlobal(24);
      try {
        for (int b = 0; b < 24; b += 4) Marshal.WriteInt32(pk, b, 0);
        Marshal.WriteInt32(pk, 0, -4); Marshal.WriteInt32(pk, 4, 24);
        Marshal.WriteInt32(pk, 8, lo); Marshal.WriteInt32(pk, 12, hi); Marshal.WriteInt32(pk, 16, (int)id);
        Marshal.WriteInt32(pk, 20, rel);
        return DisplayConfigSetDeviceInfo(pk);
      } finally { Marshal.FreeHGlobal(pk); }
    }
  }
}
'@
  }
  if (-not ('MacScreen.Nvml' -as [type])) {
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace MacScreen {
  // NVIDIA's management library (nvml.dll ships with the driver; nvidia-smi is built on it).
  // One in-process call instead of starting nvidia-smi.exe every check.
  public static class Nvml {
    [DllImport("nvml.dll")] static extern int nvmlInit_v2();
    [DllImport("nvml.dll")] static extern int nvmlShutdown();
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetHandleByIndex_v2(uint i, out IntPtr d);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetEncoderStats(IntPtr d, out uint n, out uint fps, out uint latUs);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetUtilizationRates(IntPtr d, out ulong u);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetEncoderUtilization(IntPtr d, out uint u, out uint periodUs);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetPowerUsage(IntPtr d, out uint mw);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetTemperature(IntPtr d, int sensor, out uint c);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetPerformanceState(IntPtr d, out int p);
    [StructLayout(LayoutKind.Sequential)] struct MemV2 { public uint version; public ulong total, reserved, free, used; }
    [StructLayout(LayoutKind.Sequential)] struct MemV1 { public ulong total, free, used; }
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetMemoryInfo_v2(IntPtr d, ref MemV2 m);
    [DllImport("nvml.dll")] static extern int nvmlDeviceGetMemoryInfo(IntPtr d, out MemV1 m);

    static bool up; static IntPtr dev;

    // sessions, fps, latencyUs, gpu%, enc%, watts, tempC, vramUsedMB, vramTotalMB, pstate (NaN = not read). null = no NVIDIA GPU.
    public static double[] Read() {
      try {
        if (!up) {
          if (nvmlInit_v2() != 0) return null;
          if (nvmlDeviceGetHandleByIndex_v2(0, out dev) != 0) { nvmlShutdown(); return null; }
          up = true;
        }
        double[] r = new double[10];
        for (int i = 0; i < r.Length; i++) r[i] = double.NaN;
        uint n, fps, lat, eu, ep, mw, t; ulong u; int p;
        if (nvmlDeviceGetEncoderStats(dev, out n, out fps, out lat) == 0) { r[0] = n; r[1] = fps; r[2] = lat; }
        if (nvmlDeviceGetUtilizationRates(dev, out u) == 0) r[3] = (uint)(u & 0xffffffff);
        if (nvmlDeviceGetEncoderUtilization(dev, out eu, out ep) == 0) r[4] = eu;
        if (nvmlDeviceGetPowerUsage(dev, out mw) == 0) r[5] = mw / 1000.0;
        if (nvmlDeviceGetTemperature(dev, 0, out t) == 0) r[6] = t;
        MemV2 m2 = new MemV2(); m2.version = (uint)Marshal.SizeOf(typeof(MemV2)) | (2u << 24);
        bool memOk = false;
        try { if (nvmlDeviceGetMemoryInfo_v2(dev, ref m2) == 0) { r[7] = m2.used >> 20; r[8] = m2.total >> 20; memOk = true; } } catch (EntryPointNotFoundException) { }
        if (!memOk) { MemV1 m1; if (nvmlDeviceGetMemoryInfo(dev, out m1) == 0) { r[7] = m1.used >> 20; r[8] = m1.total >> 20; } }
        if (nvmlDeviceGetPerformanceState(dev, out p) == 0 && p >= 0 && p <= 15) r[9] = p;
        return r;
      } catch (DllNotFoundException) { return null; } catch (EntryPointNotFoundException) { return null; }
    }

    // Lets the NVIDIA GPU power down while Apollo is stopped.
    public static void Close() { if (up) { up = false; try { nvmlShutdown(); } catch { } } }
  }

  // Native Wi-Fi API instead of parsing `netsh wlan show interfaces` (no process start, no locale-dependent text).
  public static class Wifi {
    [DllImport("wlanapi.dll")] static extern int WlanOpenHandle(uint ver, IntPtr r, out uint neg, out IntPtr h);
    [DllImport("wlanapi.dll")] static extern int WlanCloseHandle(IntPtr h, IntPtr r);
    [DllImport("wlanapi.dll")] static extern int WlanEnumInterfaces(IntPtr h, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern int WlanQueryInterface(IntPtr h, ref Guid g, int op, IntPtr r, out uint size, out IntPtr data, IntPtr type);
    [DllImport("wlanapi.dll")] static extern int WlanGetNetworkBssList(IntPtr h, ref Guid g, IntPtr ssid, int bssType, bool sec, IntPtr r, out IntPtr list);
    [DllImport("wlanapi.dll")] static extern void WlanFreeMemory(IntPtr p);

    // Connected interface: receive Mbps, centre frequency MHz (0 = unknown). null = not connected / no Wi-Fi.
    public static double[] Read() {
      IntPtr h; uint neg;
      try { if (WlanOpenHandle(2, IntPtr.Zero, out neg, out h) != 0) return null; } catch (DllNotFoundException) { return null; }
      try {
        IntPtr list; if (WlanEnumInterfaces(h, IntPtr.Zero, out list) != 0) return null;
        try {
          int n = Marshal.ReadInt32(list, 0);
          for (int i = 0; i < n; i++) {
            IntPtr info = IntPtr.Add(list, 8 + i * 532);           // WLAN_INTERFACE_INFO: GUID, WCHAR[256], state
            if (Marshal.ReadInt32(info, 528) != 1) continue;        // wlan_interface_state_connected
            Guid g = (Guid)Marshal.PtrToStructure(info, typeof(Guid));
            uint sz; IntPtr c;
            if (WlanQueryInterface(h, ref g, 7, IntPtr.Zero, out sz, out c, IntPtr.Zero) != 0) continue;   // current_connection
            double rx; byte[] bssid = new byte[6];
            try { rx = (uint)Marshal.ReadInt32(c, 580) / 1000.0; Marshal.Copy(IntPtr.Add(c, 560), bssid, 0, 6); }   // ulRxRate (kbps), dot11Bssid
            finally { WlanFreeMemory(c); }
            double mhz = 0; IntPtr bl;
            if (WlanGetNetworkBssList(h, ref g, IntPtr.Zero, 3, false, IntPtr.Zero, out bl) == 0) {
              try {
                int m = Marshal.ReadInt32(bl, 4);
                for (int j = 0; j < m; j++) {
                  IntPtr e = IntPtr.Add(bl, 8 + j * 360);           // WLAN_BSS_ENTRY
                  bool same = true;
                  for (int b = 0; b < 6; b++) if (Marshal.ReadByte(e, 40 + b) != bssid[b]) { same = false; break; }
                  if (same) { mhz = (uint)Marshal.ReadInt32(e, 92) / 1000.0; break; }   // ulChCenterFrequency (kHz)
                }
              } finally { WlanFreeMemory(bl); }
            }
            return new double[] { rx, mhz };
          }
          return null;
        } finally { WlanFreeMemory(list); }
      } finally { WlanCloseHandle(h, IntPtr.Zero); }
    }
  }
}
'@
  }
  $script:NativeLoaded = $true
}

function Get-MacScreenDisplay {
  [CmdletBinding()] param()
  Initialize-MacScreenNative
  $list = New-Object System.Collections.Generic.List[object]
  for ($i = 0; $i -lt 64; $i++) {
    $dd = New-Object MacScreen.DISPLAY_DEVICE
    $dd.cb = [Runtime.InteropServices.Marshal]::SizeOf($dd)
    if (-not [MacScreen.Native]::EnumDisplayDevices([NullString]::Value, [uint32]$i, [ref]$dd, 0)) { break }
    $active  = (($dd.StateFlags -band 0x1) -ne 0)    # ATTACHED_TO_DESKTOP
    $primary = (($dd.StateFlags -band 0x4) -ne 0)    # PRIMARY_DEVICE
    $x = 0; $y = 0; $w = 0; $h = 0; $hz = 0
    if ($active) {
      $dm = New-Object MacScreen.DEVMODE
      $dm.dmSize = [uint16][Runtime.InteropServices.Marshal]::SizeOf($dm)
      if ([MacScreen.Native]::EnumDisplaySettingsEx($dd.DeviceName, -1, [ref]$dm, 0)) {
        $x = $dm.dmPositionX; $y = $dm.dmPositionY; $w = [int]$dm.dmPelsWidth; $h = [int]$dm.dmPelsHeight; $hz = [int]$dm.dmDisplayFrequency
      }
    }
    $list.Add([pscustomobject]@{
      DeviceName = $dd.DeviceName; AdapterString = $dd.DeviceString
      IsPrimary = $primary; IsVirtual = (Test-MacScreenVirtualAdapter $dd.DeviceString); Active = $active
      X = $x; Y = $y; Width = $w; Height = $h; Hz = $hz })
  }
  return $list.ToArray()
}

function Get-MacScreenPosition {
  [CmdletBinding()]
  param([Parameter(Mandatory)]$Primary, [Parameter(Mandatory)][int]$SecondaryWidth,
        [Parameter(Mandatory)][int]$SecondaryHeight, [Parameter(Mandatory)][ValidateSet('Left','Right','Above','Below')][string]$Side)
  $px = [int]$Primary.X; $py = [int]$Primary.Y; $pw = [int]$Primary.Width; $ph = [int]$Primary.Height
  $cx = $px + [int][math]::Floor(($pw - $SecondaryWidth) / 2)
  switch ($Side) {
    'Right' { return @{ X = $px + $pw;              Y = $py } }
    'Left'  { return @{ X = $px - $SecondaryWidth;  Y = $py } }
    'Above' { return @{ X = $cx;                    Y = $py - $SecondaryHeight } }
    'Below' { return @{ X = $cx;                    Y = $py + $ph } }
  }
}

function Test-MacScreenVirtualAdapter {
  # SudoVDA (Apollo's own, leaks and caps at ~30 fps) or the signed Virtual Display Driver (VDD) (pure).
  [CmdletBinding()] param([AllowNull()][AllowEmptyString()][string]$DeviceString)
  return [bool]($DeviceString -like '*SudoMaker*' -or $DeviceString -eq 'Virtual Display Driver')
}

function Select-MacScreenVddDisplay {
  # The VDD screen we switch on/off; never a primary screen (pure).
  [CmdletBinding()] param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Displays)
  return @($Displays | Where-Object { $_.AdapterString -eq 'Virtual Display Driver' -and -not $_.IsPrimary }) | Select-Object -First 1
}

function Get-MacScreenPreferredHz {
  # 120 Hz when the screen offers it at its size (fresher frames for a 60 fps stream), else 60 (pure).
  [CmdletBinding()]
  param([AllowEmptyCollection()][string[]]$Modes, [int]$Width, [int]$Height)
  foreach ($hz in 120, 60) { if (@($Modes) -contains "${Width}x${Height}@$hz") { return $hz } }
}

function Enable-MacScreenVdd {
  # Switch the VDD screen on (Windows "Extend"), at 2560x1600 and its preferred rate, right of the ROG.
  # Returns $true when a VDD screen is active afterwards. The ROG screen is never changed.
  Initialize-MacScreenNative
  $v = Select-MacScreenVddDisplay @(Get-MacScreenDisplay)
  if (-not $v) { return $false }
  if (-not $v.Active) {
    [void][MacScreen.Native]::SetDisplayConfig(0, [IntPtr]::Zero, 0, [IntPtr]::Zero, 0x84)   # SDC_TOPOLOGY_EXTEND | SDC_APPLY
    Start-Sleep -Milliseconds 1500
    $v = Select-MacScreenVddDisplay @(Get-MacScreenDisplay)
    if (-not $v -or -not $v.Active) { return $false }
  }
  $hz = Get-MacScreenPreferredHz -Modes (Get-MacScreenModeList $v.DeviceName) -Width 2560 -Height 1600
  if ($hz -and ($v.Width -ne 2560 -or $v.Height -ne 1600 -or $v.Hz -ne $hz)) {
    $dm = New-Object MacScreen.DEVMODE
    $dm.dmSize = [uint16][Runtime.InteropServices.Marshal]::SizeOf($dm)
    [void][MacScreen.Native]::EnumDisplaySettingsEx($v.DeviceName, -1, [ref]$dm, 0)
    $dm.dmPelsWidth = 2560; $dm.dmPelsHeight = 1600; $dm.dmDisplayFrequency = [uint32]$hz
    $dm.dmFields = 0x80000 -bor 0x100000 -bor 0x400000
    [void][MacScreen.Native]::ChangeDisplaySettingsEx($v.DeviceName, [ref]$dm, [IntPtr]::Zero, 0x1, [IntPtr]::Zero)
  }
  [void](Set-MacScreenArrangement -Side Right)
  return $true
}

function Disable-MacScreenVdd {
  # Switch the VDD screen off so no window can land on an unseen screen. Only ever detaches the VDD screen.
  Initialize-MacScreenNative
  $v = Select-MacScreenVddDisplay @(Get-MacScreenDisplay)
  if (-not $v -or -not $v.Active) { return }
  $dm = New-Object MacScreen.DEVMODE
  $dm.dmSize = [uint16][Runtime.InteropServices.Marshal]::SizeOf($dm)
  $dm.dmFields = 0x20 -bor 0x80000 -bor 0x100000      # POSITION | PELSWIDTH | PELSHEIGHT, all zero = detach
  $r = [MacScreen.Native]::ChangeDisplaySettingsEx($v.DeviceName, [ref]$dm, [IntPtr]::Zero, 0x10000001, [IntPtr]::Zero)
  if ($r -eq 0) { [void][MacScreen.Native]::ChangeDisplaySettingsEx([NullString]::Value, [IntPtr]::Zero, [IntPtr]::Zero, 0, [IntPtr]::Zero) }
}

function Select-MacScreenTarget {
  [CmdletBinding()] param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Displays)
  return @($Displays | Where-Object { $_.IsVirtual -and $_.Active }) | Select-Object -First 1
}

function Set-MacScreenArrangement {
  # Returns an exit code: 0 ok, 1 failed, 2 Mac not connected.
  [CmdletBinding()]
  param([ValidateSet('Left','Right','Above','Below')][string]$Side = 'Right')
  Initialize-MacScreenNative
  $d = @(Get-MacScreenDisplay)
  $t = Select-MacScreenTarget $d
  if (-not $t) { Write-MacScreenNotReady; return 2 }
  $primary = @($d | Where-Object { $_.IsPrimary -and $_.Active })[0]
  if ($primary.X -eq $t.X -and $primary.Y -eq $t.Y) {
    # clone mode: switch to extend, then look again
    & "$env:windir\System32\DisplaySwitch.exe" /extend
    $deadline = (Get-Date).AddSeconds(5)
    do {
      Start-Sleep -Milliseconds 500
      $d = @(Get-MacScreenDisplay); $t = Select-MacScreenTarget $d
      if ($t) { $primary = @($d | Where-Object { $_.IsPrimary -and $_.Active })[0] }
    } while ($t -and $primary.X -eq $t.X -and $primary.Y -eq $t.Y -and (Get-Date) -lt $deadline)
    if (-not $t) { Write-Host 'Connect the Mac first, then run this again.'; return 2 }
  }
  $pos = Get-MacScreenPosition -Primary $primary -SecondaryWidth $t.Width -SecondaryHeight $t.Height -Side $Side
  $dm = New-Object MacScreen.DEVMODE
  $dm.dmSize = [uint16][Runtime.InteropServices.Marshal]::SizeOf($dm)
  if (-not [MacScreen.Native]::EnumDisplaySettingsEx($t.DeviceName, -1, [ref]$dm, 0)) {
    Write-Host "Could not read the Mac screen's current mode."; return 1
  }
  $dm.dmPositionX = [int]$pos.X; $dm.dmPositionY = [int]$pos.Y
  $dm.dmFields = $dm.dmFields -bor 0x20          # DM_POSITION
  # Windows sometimes drives the virtual display at 3840x2160@240 behind a 2560x1600 desktop, which
  # made things worse. Keep 60/120 Hz; move any other rate to 60 Hz at its own size.
  $hz = Get-MacScreenTargetHz -Modes (Get-MacScreenModeList $t.DeviceName) -Width $t.Width -Height $t.Height -CurrentHz ([int]$dm.dmDisplayFrequency)
  if ($hz -and [int]$dm.dmDisplayFrequency -ne $hz) {
    $dm.dmDisplayFrequency = [uint32]$hz
    $dm.dmFields = $dm.dmFields -bor 0x80000 -bor 0x100000 -bor 0x400000   # PELSWIDTH | PELSHEIGHT | DISPLAYFREQUENCY
    Write-Host "Mac screen refresh set to $hz Hz."
  }
  # CDS_UPDATEREGISTRY (1) | CDS_NORESET (0x10000000), only on the target; then one null call applies it.
  $r = [MacScreen.Native]::ChangeDisplaySettingsEx($t.DeviceName, [ref]$dm, [IntPtr]::Zero, 0x10000001, [IntPtr]::Zero)
  if ($r -ne 0) { Write-Host "Windows refused to move the Mac screen (code $r)."; return 1 }
  $r = [MacScreen.Native]::ChangeDisplaySettingsEx([NullString]::Value, [IntPtr]::Zero, [IntPtr]::Zero, 0, [IntPtr]::Zero)
  if ($r -ne 0) { Write-Host "Windows could not apply the new layout (code $r)."; return 1 }
  Write-Host "Mac screen placed $Side of the main screen at $($pos.X),$($pos.Y)."
  return 0
}

$script:ScaleSteps = @(100,125,150,175,200,225,250,300,350,400,450,500)

function Set-MacScreenScale {
  # Returns an exit code: 0 ok, 1 could not set, 2 Mac not connected.
  [CmdletBinding()]
  param([ValidateSet(100,125,150,175,200,225,250)][int]$Percent = 175)
  Initialize-MacScreenNative
  $t = Select-MacScreenTarget @(Get-MacScreenDisplay)
  if (-not $t) { Write-MacScreenNotReady; return 2 }
  $fail = "Could not set scale automatically. Settings > System > Display > select the Mac screen > Scale > $Percent%."
  $min = 0; $cur = 0; $max = 0
  $r = [MacScreen.Native]::GetScale($t.DeviceName, [ref]$min, [ref]$cur, [ref]$max)
  if ($r -ne 0) { Write-Host $fail; return 1 }
  $recommendedIdx = -$min
  $rel = [array]::IndexOf($script:ScaleSteps, $Percent) - $recommendedIdx
  if ($rel -gt $max) { $rel = $max }
  $r = [MacScreen.Native]::SetScale($t.DeviceName, $rel)
  if ($r -ne 0) { Write-Host $fail; return 1 }
  Write-Host "Mac screen scale set to $Percent%."
  return 0
}


# ---------------- doctor ----------------

function New-MacScreenCheck {
  param([string]$Name, [ValidateSet('Pass','Warn','Fail')][string]$Status, [string]$Detail = '', [string]$Fix = '')
  [pscustomobject]@{ Name = $Name; Status = $Status; Detail = $Detail; Fix = $Fix }
}

function Test-MacScreenWifi {
  [CmdletBinding()]
  param([AllowNull()][AllowEmptyString()][string]$NetshOutput)
  $name = 'Wi-Fi link'
  try {
    $text = [string]$NetshOutput
    $rate = $null; $chan = $null; $band = ''
    if ($text -match '(?im)^\s*Receive rate \(Mbps\)\s*:\s*(\d+(?:[.,]\d+)?)') { $rate = [double]($Matches[1] -replace ',', '.') }
    if ($text -match '(?im)^\s*Channel\s*:\s*(\d+)')  { $chan = [int]$Matches[1] }
    if ($text -match '(?im)^\s*Band\s*:\s*(.+?)\s*$') { $band = $Matches[1] }
    if ($null -eq $rate) {
      return New-MacScreenCheck $name 'Warn' 'Could not read Wi-Fi details' 'Check the Wi-Fi band and speed by hand: both laptops should be on 5 GHz.'
    }
    $is24 = $false
    if ($band) { $is24 = ($band -match '2\.4') }
    elseif ($null -ne $chan) { $is24 = ($chan -le 14) }
    $bandText = if ($band) { $band } elseif ($null -ne $chan) { "channel $chan" } else { 'unknown band' }
    if ($rate -ge 400 -and -not $is24) { return New-MacScreenCheck $name 'Pass' "$rate Mbps, $bandText" }
    return New-MacScreenCheck $name 'Warn' "$rate Mbps, $bandText (want 400+ Mbps on 5 or 6 GHz)" 'Move closer to the router, join the 5 GHz network, or use a cable.'
  } catch {
    return New-MacScreenCheck $name 'Warn' 'Could not read Wi-Fi details' ''
  }
}

function Get-MacScreenDoctor {
  [CmdletBinding()]
  param([string]$ApolloDir = $script:DefaultApolloDir)
  $results = New-Object System.Collections.Generic.List[object]
  $run = {
    param([string]$Name, [scriptblock]$Body)
    try { $results.Add((& $Body)) }
    catch { $results.Add((New-MacScreenCheck $Name 'Warn' "Check could not run: $($_.Exception.Message)" '')) }
  }
  $cfgDir = Join-Path $ApolloDir 'config'

  & $run 'Apollo installed' {
    if (Test-Path -LiteralPath (Join-Path $ApolloDir 'sunshine.exe')) { New-MacScreenCheck 'Apollo installed' 'Pass' $ApolloDir }
    else { New-MacScreenCheck 'Apollo installed' 'Fail' "sunshine.exe not found in $ApolloDir" 'Install Apollo (github.com/ClassicOldSong/Apollo).' }
  }
  & $run 'Apollo service' {
    $s = Get-Service -Name $script:ApolloService -ErrorAction SilentlyContinue
    if ($s -and $s.Status -eq 'Running') { New-MacScreenCheck 'Apollo service' 'Pass' 'Running' }
    elseif ($s) { New-MacScreenCheck 'Apollo service' 'Warn' "$($s.Status) (normal when you are not using the Mac screen)" 'macscreen.ps1 start' }
    else { New-MacScreenCheck 'Apollo service' 'Fail' 'not found' 'Reinstall Apollo.' }
  }
  & $run 'Runs only on demand' {
    $m = Get-MacScreenServiceStartMode
    if ($m -eq 'Auto') { New-MacScreenCheck 'Runs only on demand' 'Warn' 'Apollo starts with Windows and stays reachable on every network' 'macscreen.ps1 setup' }
    else { New-MacScreenCheck 'Runs only on demand' 'Pass' "Start mode: $m" }
  }
  & $run 'Virtual display driver' {
    $v = @(Get-PnpDevice -FriendlyName 'Virtual Display Driver' -ErrorAction SilentlyContinue | Where-Object Status -eq 'OK')
    $d = @(Get-PnpDevice -FriendlyName 'SudoMaker Virtual Display Adapter' -ErrorAction SilentlyContinue | Where-Object Status -eq 'OK')
    if ($v.Count -gt 0) { New-MacScreenCheck 'Virtual display driver' 'Pass' 'Virtual Display Driver (signed, 60 fps): OK' }
    elseif ($d.Count -gt 0) { New-MacScreenCheck 'Virtual display driver' 'Warn' 'Only SudoVDA (caps at ~30 fps, leaks memory)' 'Install the signed Virtual Display Driver (see README).' }
    else { New-MacScreenCheck 'Virtual display driver' 'Fail' 'No virtual display driver found' 'Install the signed Virtual Display Driver (see README).' }
  }
  & $run 'Extend mode configured' {
    $conf = Join-Path $cfgDir 'sunshine.conf'
    if (-not (Test-Path -LiteralPath $conf)) { return (New-MacScreenCheck 'Extend mode configured' 'Fail' 'sunshine.conf not found' 'macscreen.ps1 setup') }
    $c = ConvertFrom-ApolloConf @(Get-Content -LiteralPath $conf)
    $bad = @()
    $want = Get-MacScreenDesiredConf
    foreach ($k in $want.Keys) { if (-not $c.Contains($k) -or [string]$c[$k] -ne [string]$want[$k]) { $bad += $k } }
    if ($bad.Count -eq 0) { New-MacScreenCheck 'Extend mode configured' 'Pass' 'extend mode, Web UI this PC only, stream encrypted' }
    else { New-MacScreenCheck 'Extend mode configured' 'Fail' "Not set: $(($bad | Sort-Object) -join ', ')" 'macscreen.ps1 setup' }
  }
  $state = Join-Path $cfgDir 'sunshine_state.json'
  & $run 'Web UI account' {
    if (Test-Path -LiteralPath $state) { New-MacScreenCheck 'Web UI account' 'Pass' 'Login exists' }
    else { New-MacScreenCheck 'Web UI account' 'Fail' 'No Web UI login yet' 'Open https://localhost:47990 and create the login.' }
  }
  & $run 'Paired device' {
    $fix = 'Run mac/macscreen.sh pair on the Mac'
    if (-not (Test-Path -LiteralPath $state)) { return (New-MacScreenCheck 'Paired device' 'Warn' 'No state file yet' $fix) }
    # Only the paired-device list is read; credential fields are never touched or printed.
    $j = Get-Content -LiteralPath $state -Raw | ConvertFrom-Json
    $n = 0
    if ($j.PSObject.Properties['named_devices']) { $n = @($j.named_devices).Count }
    elseif ($j.PSObject.Properties['root'] -and $j.root.PSObject.Properties['named_devices']) { $n = @($j.root.named_devices).Count }
    if ($n -gt 0) { New-MacScreenCheck 'Paired device' 'Pass' "$n paired" }
    else { New-MacScreenCheck 'Paired device' 'Warn' 'No paired device' $fix }
  }
  & $run 'Firewall' {
    $r = @(Get-NetFirewallRule -DisplayName 'Apollo' -ErrorAction SilentlyContinue | Where-Object { $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' })
    if ($r.Count -gt 0) { New-MacScreenCheck 'Firewall' 'Pass' "$($r.Count) inbound Allow rule(s) named Apollo" }
    else { New-MacScreenCheck 'Firewall' 'Fail' 'No enabled inbound Allow rule named Apollo' 'Reinstall Apollo, or allow sunshine.exe in Windows Firewall.' }
  }
  & $run 'Hotspot only' {
    $want = Get-MacScreenAllowedRemote
    $have = @(Get-MacScreenFirewallRemote)
    if ($have.Count -eq 1 -and $have[0] -like '172.20.10.0/*') { New-MacScreenCheck 'Hotspot only' 'Pass' "Apollo accepts connections only from the iPhone hotspot ($want)" }
    else { New-MacScreenCheck 'Hotspot only' 'Fail' "Apollo is reachable from: $($have -join ', ')" 'macscreen.ps1 setup' }
  }
  & $run 'On the hotspot' {
    $ip = (Get-MacScreenHandoff -AppName 'x' -ApolloDir $ApolloDir).IPv4
    if (Test-MacScreenInAllowedRange $ip) { New-MacScreenCheck 'On the hotspot' 'Pass' "This PC is $ip" }
    else { New-MacScreenCheck 'On the hotspot' 'Warn' "This PC is $ip, not on the iPhone hotspot; the Mac cannot connect on this network (on purpose)" 'Join the iPhone hotspot on both laptops before running start.' }
  }
  & $run 'Network profile' {
    $p = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.IPv4Connectivity -ne 'Disconnected' })
    if ($p.Count -eq 0) { return (New-MacScreenCheck 'Network profile' 'Warn' 'No active network connection' '') }
    # Apollo's firewall rules cover every profile, so Public works. Never advise Private:
    # on shared Wi-Fi (school, office, cafe) it opens file sharing and discovery to everyone.
    $priv = @($p | Where-Object { [string]$_.NetworkCategory -eq 'Private' })
    if ($priv.Count -eq 0) { New-MacScreenCheck 'Network profile' 'Pass' 'Public (the safe choice on shared Wi-Fi)' }
    else { New-MacScreenCheck 'Network profile' 'Warn' "$($priv[0].Name) is set to Private" 'Fine at home. On school, office or other shared Wi-Fi switch it to Public: Settings > Network & internet > Wi-Fi > this network.' }
  }
  & $run 'Third-party firewall' {
    $s = @(Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Running' -and ($_.Name -in 'mc-fw-host','mfefire' -or $_.DisplayName -like 'McAfee*Firewall*') })
    if ($s.Count -eq 0) { New-MacScreenCheck 'Third-party firewall' 'Pass' 'None found' }
    else { New-MacScreenCheck 'Third-party firewall' 'Warn' 'McAfee firewall may block the Mac; allow Apollo in it' 'Open McAfee > Firewall and allow sunshine.exe / Apollo.' }
  }
  & $run 'Wi-Fi link' {
    Test-MacScreenWifi (& netsh wlan show interfaces 2>$null | Out-String)
  }
  & $run 'Power' {
    Add-Type -AssemblyName System.Windows.Forms
    $line = [string][Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus
    if ($line -eq 'Offline') { New-MacScreenCheck 'Power' 'Warn' 'Running on battery' 'Plug in the charger; streaming drains the battery fast.' }
    else { New-MacScreenCheck 'Power' 'Pass' 'On AC' }
  }
  return $results.ToArray()
}


# ---------------- handoff ----------------

function Get-MacScreenHandoff {
  [CmdletBinding()]
  param([Parameter(Mandatory)][string]$AppName, [string]$ApolloDir = $script:DefaultApolloDir)
  $ip = ''
  try {
    $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
    $addr = Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -First 1
    if ($addr) { $ip = $addr.IPAddress }
  } catch { }
  $ver = ''
  try { $ver = (Get-Item (Join-Path $ApolloDir 'sunshine.exe') -ErrorAction Stop).VersionInfo.ProductVersion } catch { }
  [pscustomobject]@{
    HostName = $env:COMPUTERNAME; IPv4 = $ip; ApolloVersion = $ver; AppName = $AppName
    Resolution = '2560x1600'; Fps = 60; Codec = 'HEVC'; BitrateKbps = 40000 }
}

function ConvertTo-MacScreenHandoffLines {
  [CmdletBinding()] param([Parameter(Mandatory)]$Handoff)
  return @(
    "HOST=$($Handoff.HostName)"
    "HOST_IP=$($Handoff.IPv4)"
    "APP=`"$($Handoff.AppName)`""
    "RES=$($Handoff.Resolution)"
    "FPS=$($Handoff.Fps)"
    "BITRATE=$($Handoff.BitrateKbps)"
  )
}


function Test-MacScreenVirtualMonitorPresent {
  $m = @(Get-PnpDevice -Class Monitor -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like 'DISPLAY\SMKD*' -and $_.Status -eq 'OK' })
  return ($m.Count -gt 0)
}

function Get-MacScreenState {
  # connected | mirrored | not connected (pure)
  [CmdletBinding()]
  param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Displays, [Parameter(Mandatory)][bool]$VirtualMonitorPresent)
  if (Select-MacScreenTarget $Displays) { return 'connected' }
  if ($VirtualMonitorPresent) { return 'mirrored' }
  return 'not connected'
}

function Write-MacScreenNotReady {
  # Message for arrange/scale when there is no extended Mac screen.
  if (Test-MacScreenVirtualMonitorPresent) {
    Write-Host 'The Mac screen is mirroring the ROG. Press Win+P > Extend, then in Moonlight quit the session and start "Mac Screen" again.'
  } else {
    Write-Host 'Connect the Mac first, then run this again.'
  }
}

function Get-MacScreenModeList {
  param([string]$DeviceName)
  Initialize-MacScreenNative
  $list = New-Object System.Collections.Generic.List[string]
  for ($i = 0; $i -lt 1000; $i++) {
    $dm = New-Object MacScreen.DEVMODE
    $dm.dmSize = [uint16][Runtime.InteropServices.Marshal]::SizeOf($dm)
    if (-not [MacScreen.Native]::EnumDisplaySettingsEx($DeviceName, $i, [ref]$dm, 0)) { break }
    $list.Add("$($dm.dmPelsWidth)x$($dm.dmPelsHeight)@$($dm.dmDisplayFrequency)")
  }
  return $list.ToArray()
}

function Get-MacScreenTargetHz {
  # Keep 60 or 120 (120 = Apollo double_refreshrate); move anything else (e.g. 240) to 60 if offered (pure).
  [CmdletBinding()]
  param([AllowEmptyCollection()][string[]]$Modes, [int]$Width, [int]$Height, [int]$CurrentHz)
  if ($CurrentHz -eq 60 -or $CurrentHz -eq 120) { return $CurrentHz }
  if (@($Modes) -contains "${Width}x${Height}@60") { return 60 }
}


# ---------------- guard: pure logic (tested) ----------------

$script:GuardLimits = @{
  LeakResidueMB   = 200     # driver host above this with no virtual display -> restart the driver
  LeakWarnMB      = 2048    # driver host above this during a session -> warn
  CommitWarnPct   = 90      # Windows memory budget used -> warn
  CommitStopPct   = 95      # -> end the session to protect the ROG
  AbandonedMin    = 5       # Mac gone this long while the virtual display stays -> end the session
  CooldownSec     = 120
}

function ConvertFrom-MacScreenNvml {
  # [MacScreen.Nvml]::Read() values -> GPU record (NaN -> $null). Order: sessions, fps, latencyUs,
  # gpu%, enc%, watts, tempC, vramUsedMB, vramTotalMB, pstate.
  [CmdletBinding()] param([AllowNull()][double[]]$Values)
  if ($null -eq $Values -or $Values.Count -lt 10 -or [double]::IsNaN($Values[0])) { return $null }
  $v = New-Object object[] 10
  for ($i = 0; $i -lt 10; $i++) { if (-not [double]::IsNaN($Values[$i])) { $v[$i] = $Values[$i] } }
  [pscustomobject]@{
    EncoderSessions  = [int]$v[0]
    EncoderFps       = $v[1]
    EncoderLatencyMs = $(if ($null -ne $v[2]) { [math]::Round($v[2] / 1000, 2) } else { $null })
    GpuUtil          = $v[3]
    EncUtil          = $v[4]
    PowerW           = $(if ($null -ne $v[5]) { [math]::Round($v[5], 1) } else { $null })
    TempC            = $v[6]
    VramUsedMB       = $v[7]
    VramTotalMB      = $v[8]
    PState           = $(if ($null -ne $v[9]) { 'P' + [int]$v[9] } else { $null })
  }
}

function Get-MacScreenWifiBand {
  # Channel centre frequency (MHz) -> band name as Windows shows it; $null when unknown.
  [CmdletBinding()] param([double]$MHz)
  if ($MHz -ge 2400 -and $MHz -lt 2500) { return '2.4 GHz' }
  if ($MHz -ge 4900 -and $MHz -lt 5925) { return '5 GHz' }
  if ($MHz -ge 5925 -and $MHz -lt 7200) { return '6 GHz' }
  return $null
}

function Get-MacScreenClientState {
  # Latest CLIENT CONNECTED / CLIENT DISCONNECTED line wins; otherwise keep -Previous.
  [CmdletBinding()]
  param([AllowEmptyCollection()][string[]]$Lines, $Previous = $null)
  $state = $Previous
  foreach ($l in @($Lines)) {
    if ($l -match '^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d(?:\.\d+)?)\]: Info: CLIENT (CONNECTED|DISCONNECTED)\s*$') {
      $state = [pscustomobject]@{ Connected = ($Matches[2] -eq 'CONNECTED'); Since = [datetime]::ParseExact(
        $Matches[1], [string[]]@('yyyy-MM-dd HH:mm:ss.fff','yyyy-MM-dd HH:mm:ss'), [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None) }
    }
  }
  if ($null -eq $state) { $state = [pscustomobject]@{ Connected = $false; Since = $null } }
  return $state
}

function Update-MacScreenClientState {
  # Client state that never carries an old disconnect across an Apollo stop/start.
  # Stopped -> no clock. Running with no client -> the clock starts when Apollo started (or now).
  [CmdletBinding()]
  param([AllowEmptyCollection()][string[]]$Lines, $Previous = $null, [bool]$ApolloRunning, [datetime]$Now, $ApolloStarted = $null)
  if (-not $ApolloRunning) { return [pscustomobject]@{ Connected = $false; Since = $null } }
  $s = Get-MacScreenClientState -Lines $Lines -Previous $Previous
  if ($ApolloStarted -and $s.Since -and [datetime]$s.Since -lt [datetime]$ApolloStarted) { $s = $Previous }
  if ($null -eq $s -or (-not $s.Connected -and -not $s.Since)) { $s = [pscustomobject]@{ Connected = $false; Since = $Now } }
  return $s
}

function Get-MacScreenGuardAction {
  # Sample -> list of @{ Action; Reason }. Actions: fix-mode, restart-driver, end-session, warn-memory, warn-leak.
  [CmdletBinding()]
  param([Parameter(Mandatory)]$Sample, [hashtable]$LastRun = @{})
  $L = $script:GuardLimits
  $out = New-Object System.Collections.Generic.List[object]
  $add = {
    param($a, $why)
    if ($LastRun.ContainsKey($a) -and ($Sample.Now - [datetime]$LastRun[$a]).TotalSeconds -lt $L.CooldownSec) { return }
    if (-not (@($out | Where-Object { $_.Action -eq $a }).Count)) { $out.Add([pscustomobject]@{ Action = $a; Reason = $why }) }
  }
  if ($Sample.VirtualPresent) {
    if (-not $Sample.SignalMatches) { & $add 'fix-mode' 'virtual display signal does not match its desktop size' }
    elseif ($Sample.VirtualHz -and $Sample.VirtualHz -ne 60 -and $Sample.VirtualHz -ne 120) { & $add 'fix-mode' "virtual display at $($Sample.VirtualHz) Hz" }
  } elseif ($Sample.HostPrivateMB -gt $L.LeakResidueMB) {
    & $add 'restart-driver' "driver host holds $([int]$Sample.HostPrivateMB) MB with no virtual display (SudoVDA leak)"
  }
  if ($Sample.ApolloRunning -and $Sample.VirtualPresent) {
    if ($Sample.CommitPct -ge $L.CommitStopPct) {
      & $add 'end-session' "Windows memory at $([int]$Sample.CommitPct)%; ending the Mac session to protect the ROG"
    } elseif ($Sample.CommitPct -ge $L.CommitWarnPct) {
      & $add 'warn-memory' "Windows memory at $([int]$Sample.CommitPct)%"
    }
    if (-not $Sample.ClientConnected -and $Sample.ClientSince -and ($Sample.Now - [datetime]$Sample.ClientSince).TotalMinutes -ge $L.AbandonedMin) {
      & $add 'end-session' "Mac left $([int]($Sample.Now - [datetime]$Sample.ClientSince).TotalMinutes) min ago; the virtual display keeps leaking"
    }
    if ($Sample.HostPrivateMB -ge $L.LeakWarnMB) { & $add 'warn-leak' "virtual display driver holds $([int]$Sample.HostPrivateMB) MB" }
  }
  return $out.ToArray()
}

function Test-MacScreenShouldLog {
  [CmdletBinding()] param([Parameter(Mandatory)]$Sample)
  return [bool]($Sample.ApolloRunning -and ($Sample.VirtualPresent -or $Sample.ClientConnected))
}

function Select-MacScreenOldLogs {
  [CmdletBinding()] param([AllowEmptyCollection()][string[]]$Names, [datetime]$Now, [int]$KeepDays = 14)
  $cut = $Now.Date.AddDays(-$KeepDays)
  foreach ($n in @($Names)) {
    if ($n -match '^(\d{4}-\d\d-\d\d)\.jsonl$') {
      $d = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
      if ($d -lt $cut) { $n }
    }
  }
}


# ---------------- guard: sampling, actions, storage ----------------

$script:GuardDataDir    = Join-Path $env:ProgramData 'MacScreen'
$script:GuardInstallDir = Join-Path $env:ProgramFiles 'MacScreen'
$script:GuardTaskName   = 'MacScreen Guard'

function Get-MacScreenGuardDataDir { return $script:GuardDataDir }

$script:VirtualDrivers = @(
  @{ Module = 'SudoVDA.dll'; Adapter = 'SudoMaker Virtual Display Adapter' },
  @{ Module = 'MttVDD.dll';  Adapter = 'Virtual Display Driver' }
)

function Get-MacScreenVirtualAdapterId {
  param([string]$Adapter = 'SudoMaker Virtual Display Adapter')
  $d = Get-CimInstance Win32_PnPEntity -Filter "Name='$Adapter'" -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($d) { return $d.PNPDeviceID }
}

function Get-MacScreenDriverHost {
  # The WUDFHost.exe of a virtual display driver (needs admin to read modules); the one holding the most memory
  # when both drivers are loaded. Falls back to the largest WUDFHost, marked not sure.
  # -Cache (hashtable kept between checks) skips the module scan while the same host processes live (rescan every 10 min).
  param([hashtable]$Cache)
  $found = @()
  if ($Cache -and $Cache.ContainsKey('Hosts') -and $Cache.Hosts.Count -gt 0 -and ((Get-Date) - $Cache.At).TotalMinutes -lt 10) {
    foreach ($c in $Cache.Hosts) {
      $p = $null
      try { $p = [Diagnostics.Process]::GetProcessById($c.Id); if ($p.StartTime -ne $c.Start) { $p = $null } } catch { $p = $null }
      if (-not $p) { $found = @(); break }
      $found += [pscustomobject]@{ Process = $p; Sure = $true; Adapter = $c.Adapter }
    }
  }
  if ($found.Count -eq 0) {
    $hosts = @(Get-Process -Name WUDFHost -ErrorAction SilentlyContinue)
    foreach ($h in $hosts) {
      $mods = $null
      try { $mods = @(foreach ($mm in $h.Modules) { if ($mm) { $mm.ModuleName } }) } catch { continue }
      foreach ($v in $script:VirtualDrivers) {
        if ($mods -contains $v.Module) { $found += [pscustomobject]@{ Process = $h; Sure = $true; Adapter = $v.Adapter } }
      }
    }
    if ($Cache) {
      $Cache.Hosts = @(foreach ($f in $found) { try { @{ Id = $f.Process.Id; Start = $f.Process.StartTime; Adapter = $f.Adapter } } catch { } })
      $Cache.At = Get-Date
    }
  }
  if ($found.Count -gt 0) { return ($found | Sort-Object { $_.Process.PrivateMemorySize64 } -Descending | Select-Object -First 1) }
  $hosts = @(Get-Process -Name WUDFHost -ErrorAction SilentlyContinue)
  $big = $hosts | Sort-Object PrivateMemorySize64 -Descending | Select-Object -First 1
  if ($big) { return [pscustomobject]@{ Process = $big; Sure = $false } }
}

function Read-MacScreenApolloLogTail {
  # Reads only the new part of sunshine.log since -Offset; handles rotation (file got shorter).
  param([string]$Path, [long]$Offset)
  if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{ Lines = @(); Offset = 0 } }
  $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
  try {
    if ($Offset -gt $fs.Length) { $Offset = 0 }
    if ($Offset -eq 0 -and $fs.Length -gt 262144) { $Offset = $fs.Length - 262144 }   # first read: last 256 KB
    [void]$fs.Seek($Offset, 'Begin')
    $sr = New-Object IO.StreamReader($fs)
    $text = $sr.ReadToEnd()
    return [pscustomobject]@{ Lines = @($text -split "`r?`n"); Offset = $fs.Length }
  } finally { $fs.Dispose() }
}

function Get-MacScreenSample {
  # One measurement. $State carries log offset, client state and cached Wi-Fi between calls.
  param([hashtable]$State)
  foreach ($k in 'LogOffset','Client','WifiAt','WifiMbps','WifiBand','CpuTimes','SunPid','SunStart') { if (-not $State.ContainsKey($k)) { $State[$k] = $null } }
  if (-not $State.ContainsKey('HostCache')) { $State.HostCache = @{} }
  Initialize-MacScreenNative
  $now = Get-Date
  $svc = Get-Service -Name $script:ApolloService -ErrorAction SilentlyContinue
  $apollo = [bool]($svc -and $svc.Status -eq 'Running')

  $log = Read-MacScreenApolloLogTail -Path (Join-Path $script:DefaultApolloDir 'config\sunshine.log') -Offset ([long]$State.LogOffset)
  $State.LogOffset = $log.Offset
  $started = $null
  if ($apollo) {
    # Oldest sunshine.exe start time, re-read only when the process set changes.
    $procs = @([Diagnostics.Process]::GetProcessesByName('sunshine'))
    $pids = (@($procs | ForEach-Object Id | Sort-Object) -join ',')
    if ($pids -ne $State.SunPid) {
      $State.SunPid = $pids
      $State.SunStart = @($procs | ForEach-Object { try { $_.StartTime } catch { } } | Where-Object { $_ } | Sort-Object)[0]
    }
    $started = $State.SunStart
  }
  $State.Client = Update-MacScreenClientState -Lines $log.Lines -Previous $State.Client -ApolloRunning $apollo -Now $now -ApolloStarted $started

  $disp = @(Get-MacScreenDisplay)
  $t = Select-MacScreenTarget $disp
  $rog = @($disp | Where-Object { $_.IsPrimary -and $_.Active })[0]
  $sw = 0; $sh = 0; $gw = 0; $gh = 0; $hz = 0.0
  if ($t) { [void][MacScreen.Native]::GetSignal($t.DeviceName, [ref]$sw, [ref]$sh, [ref]$gw, [ref]$gh, [ref]$hz) }

  $mem = [MacScreen.Native]::Memory()
  $commitPct = [math]::Round(100 * ($mem[2] - $mem[3]) / $mem[2], 1)
  $ct = [MacScreen.Native]::CpuTimes()
  $cpu = $null
  if ($State.CpuTimes) {
    $di = $ct[0] - $State.CpuTimes[0]; $dk = $ct[1] - $State.CpuTimes[1]; $du = $ct[2] - $State.CpuTimes[2]
    if (($dk + $du) -gt 0) { $cpu = [math]::Round(100 * (($dk + $du) - $di) / ($dk + $du)) }
  }
  $State.CpuTimes = $ct

  $hostInfo = Get-MacScreenDriverHost -Cache $State.HostCache
  $hostMB = 0; $hostHandles = 0; $hostSure = $false
  if ($hostInfo -and $hostInfo.Sure) { $hostMB = [math]::Round($hostInfo.Process.PrivateMemorySize64 / 1MB); $hostHandles = $hostInfo.Process.HandleCount; $hostSure = $true }
  elseif ($hostInfo) { $hostMB = $null; $hostHandles = $null }   # not sure which WUDFHost is SudoVDA: never act on a guess

  # GPU and Wi-Fi only matter while Apollo runs; leaving them alone otherwise lets the NVIDIA GPU sleep.
  $gpu = $null
  if ($apollo) { $gpu = ConvertFrom-MacScreenNvml ([MacScreen.Nvml]::Read()) }
  else { [MacScreen.Nvml]::Close(); $State.WifiAt = $null; $State.WifiMbps = $null; $State.WifiBand = $null }

  if ($apollo -and (-not $State.WifiAt -or ($now - $State.WifiAt).TotalSeconds -ge 30)) {
    $w = [MacScreen.Wifi]::Read()
    $State.WifiMbps = $(if ($w) { [int]$w[0] } else { $null })
    $State.WifiBand = $(if ($w) { Get-MacScreenWifiBand $w[1] } else { $null })
    $State.WifiAt = $now
  }

  [pscustomobject]@{
    Now = $now; ApolloRunning = $apollo
    ClientConnected = [bool]$State.Client.Connected; ClientSince = $State.Client.Since
    VirtualPresent = [bool]$t
    VirtualW = $(if ($t) { $t.Width } else { $null }); VirtualH = $(if ($t) { $t.Height } else { $null })
    VirtualHz = $(if ($t) { [math]::Round($hz) } else { $null })
    SignalW = $gw; SignalH = $gh
    SignalMatches = [bool](-not $t -or ($gw -eq $sw -and $gh -eq $sh))
    RogHz = $(if ($rog) { $rog.Hz } else { $null }); RogW = $(if ($rog) { $rog.Width } else { $null }); RogH = $(if ($rog) { $rog.Height } else { $null })
    CpuPct = $cpu; CommitPct = $commitPct
    CommitUsedGB = [math]::Round(($mem[2] - $mem[3]) / 1GB, 1); CommitLimitGB = [math]::Round($mem[2] / 1GB, 1)
    RamUsedGB = [math]::Round(($mem[0] - $mem[1]) / 1GB, 1)
    RamTotalGB = [math]::Round($mem[0] / 1GB, 1)
    HostPrivateMB = $hostMB; HostHandles = $hostHandles; HostSure = $hostSure
    Gpu = $gpu
    WifiMbps = $State.WifiMbps; WifiBand = $State.WifiBand
  }
}

function Invoke-MacScreenGuardAction {
  # Carries out one decided action. Returns a short result string. Never touches the ROG panel.
  param([Parameter(Mandatory)][string]$Action)
  switch ($Action) {
    'fix-mode' {
      $code = Set-MacScreenArrangement -Side 'Right' 6>$null
      return "arrange exit $code"
    }
    'restart-driver' {
      $hi = Get-MacScreenDriverHost
      $adapter = if ($hi -and $hi.Sure) { $hi.Adapter } else { 'SudoMaker Virtual Display Adapter' }
      $id = Get-MacScreenVirtualAdapterId -Adapter $adapter
      if (-not $id) { return 'virtual display adapter not found' }
      $out = & pnputil.exe /restart-device $id 2>&1 | Out-String
      return ('pnputil: ' + ($out -replace '\s+', ' ').Trim())
    }
    'end-session' {
      Restart-Service -Name $script:ApolloService -Force
      return 'Apollo restarted (session ended, virtual display removed)'
    }
    default { return 'logged only' }
  }
}

function Write-MacScreenGuardRecord {
  # Appends one JSON line to today's log; rotates old files.
  param([Parameter(Mandatory)]$Record)
  $dir = Join-Path $script:GuardDataDir 'logs'
  if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  $file = Join-Path $dir ((Get-Date).ToString('yyyy-MM-dd') + '.jsonl')
  $line = $Record | ConvertTo-Json -Compress -Depth 5
  [IO.File]::AppendAllText($file, $line + "`n", (New-Object Text.UTF8Encoding($false)))
}

function Remove-MacScreenOldLogs {
  $dir = Join-Path $script:GuardDataDir 'logs'
  if (-not (Test-Path $dir)) { return }
  $names = @(Get-ChildItem $dir -File | ForEach-Object Name)
  foreach ($n in @(Select-MacScreenOldLogs -Names $names -Now (Get-Date))) { Remove-Item (Join-Path $dir $n) -Force -ErrorAction SilentlyContinue }
}

function ConvertTo-MacScreenPlainSample {
  # Copy of a sample with DateTime values as ISO-8601 strings (PS 5.1 would write \/Date(..)\/).
  param([Parameter(Mandatory)]$Sample)
  $o = [ordered]@{}
  foreach ($p in $Sample.PSObject.Properties) {
    $v = $p.Value
    if ($v -is [datetime]) { $v = $v.ToString('o') }
    $o[$p.Name] = $v
  }
  return [pscustomobject]$o
}

function Write-MacScreenGuardStatus {
  param([Parameter(Mandatory)]$Sample, [object[]]$Events, [string]$Mode)
  if (-not (Test-Path $script:GuardDataDir)) { New-Item -ItemType Directory -Path $script:GuardDataDir -Force | Out-Null }
  $obj = [pscustomobject]@{ updated = (Get-Date).ToString('o'); mode = $Mode; pid = $PID; sample = (ConvertTo-MacScreenPlainSample $Sample); events = @($Events) }
  $tmp = Join-Path $script:GuardDataDir 'status.tmp'
  [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination (Join-Path $script:GuardDataDir 'status.json') -Force
}

function Start-MacScreenGuard {
  # Main loop. 5 s while Apollo runs, 30 s otherwise. Runs until stopped.
  [CmdletBinding()] param([int]$ActiveSec = 5, [int]$IdleSec = 30, [switch]$Once)
  # Only one guard at a time (two would take turns writing status and could act twice).
  $created = $false
  $script:GuardMutex = New-Object Threading.Mutex($true, 'Global\MacScreenGuard', [ref]$created)
  if (-not $created -and -not $Once) { $script:GuardMutex.Dispose(); return }
  try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch { }
  $state = @{ LogOffset = 0; Client = $null }
  $last = @{}
  $events = New-Object System.Collections.Generic.List[object]
  $lastPrune = [datetime]::MinValue
  while ($true) {
    $mode = 'idle'
    try {
      $s = Get-MacScreenSample -State $state
      if ($s.ApolloRunning) { $mode = 'watching' }
      if (Test-MacScreenShouldLog $s) { $mode = 'session' }
      foreach ($a in @(Get-MacScreenGuardAction -Sample $s -LastRun $last)) {
        $last[$a.Action] = $s.Now
        $result = Invoke-MacScreenGuardAction -Action $a.Action
        $ev = [pscustomobject]@{ type = 'event'; time = $s.Now.ToString('o'); action = $a.Action; reason = $a.Reason; result = $result }
        $events.Add($ev); while ($events.Count -gt 50) { $events.RemoveAt(0) }
        Write-MacScreenGuardRecord $ev
      }
      if ($mode -eq 'session') { Write-MacScreenGuardRecord ([pscustomobject]@{ type = 'sample'; time = $s.Now.ToString('o'); s = (ConvertTo-MacScreenPlainSample $s) }) }
      Write-MacScreenGuardStatus -Sample $s -Events $events.ToArray() -Mode $mode
      if (($s.Now - $lastPrune).TotalHours -ge 6) { Remove-MacScreenOldLogs; $lastPrune = $s.Now }
    } catch {
      try { Write-MacScreenGuardRecord ([pscustomobject]@{ type = 'error'; time = (Get-Date).ToString('o'); message = $_.Exception.Message }) } catch { }
    }
    if ($Once) { return }
    if ($mode -eq 'idle') { Start-Sleep -Seconds $IdleSec } else { Start-Sleep -Seconds $ActiveSec }
  }
}

function Stop-MacScreenGuardProcess {
  # Stopping the task ends conhost but can leave its PowerShell child running, so also end any
  # PowerShell whose command line runs MacScreenGuard.ps1 (needs admin to read elevated command lines).
  if (Get-ScheduledTask -TaskName $script:GuardTaskName -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $script:GuardTaskName -ErrorAction SilentlyContinue
  }
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like '*MacScreenGuard.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 1
}

function Install-MacScreenGuard {
  # Copies the guard to Program Files (admin-only writable) and registers a logon task for this user,
  # elevated, hidden, below-normal priority. Needs admin.
  [CmdletBinding()] param([Parameter(Mandatory)][string]$SourceDir, [Parameter(Mandatory)][string]$UserId)
  if (-not (Test-MacScreenElevated)) { throw 'Installing the guard needs administrator rights.' }
  # A running guard keeps the code it loaded; stop every copy so the new one is what runs.
  Stop-MacScreenGuardProcess
  New-Item -ItemType Directory -Path $script:GuardInstallDir -Force | Out-Null
  foreach ($f in 'MacScreen.psm1', 'MacScreenGuard.ps1') { Copy-Item (Join-Path $SourceDir $f) (Join-Path $script:GuardInstallDir $f) -Force }
  New-Item -ItemType Directory -Path (Join-Path $script:GuardDataDir 'logs') -Force | Out-Null
  # Data folder: admins/SYSTEM full, everyone else read-only (the dashboard only reads).
  & icacls.exe $script:GuardDataDir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
  $ps = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $script = Join-Path $script:GuardInstallDir 'MacScreenGuard.ps1'
  $action = New-ScheduledTaskAction -Execute (Join-Path $env:windir 'System32\conhost.exe') -Argument "--headless `"$ps`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`""
  $trigger = New-ScheduledTaskTrigger -AtLogOn -User $UserId
  $principal = New-ScheduledTaskPrincipal -UserId $UserId -LogonType Interactive -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) `
                -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew -Priority 7
  Register-ScheduledTask -TaskName $script:GuardTaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
  Start-ScheduledTask -TaskName $script:GuardTaskName
}

function Uninstall-MacScreenGuard {
  [CmdletBinding()] param([switch]$KeepLogs)
  if (-not (Test-MacScreenElevated)) { throw 'Removing the guard needs administrator rights.' }
  Stop-MacScreenGuardProcess
  if (Get-ScheduledTask -TaskName $script:GuardTaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $script:GuardTaskName -Confirm:$false
  }
  Remove-Item $script:GuardInstallDir -Recurse -Force -ErrorAction SilentlyContinue
  if (-not $KeepLogs) { Remove-Item $script:GuardDataDir -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-MacScreenGuardInfo {
  $t = Get-ScheduledTask -TaskName $script:GuardTaskName -ErrorAction SilentlyContinue
  $st = Join-Path $script:GuardDataDir 'status.json'
  $status = $null
  if (Test-Path $st) { try { $status = Get-Content $st -Raw | ConvertFrom-Json } catch { } }
  [pscustomobject]@{ Installed = [bool]$t; TaskState = $(if ($t) { [string]$t.State } else { $null }); Status = $status }
}


# ---------------- dashboard (local web page, this PC only, read-only) ----------------

$script:DashboardPort = 47999

function ConvertFrom-MacScreenHistory {
  # JSON log lines -> chart points since -Since (pure).
  [CmdletBinding()] param([AllowEmptyCollection()][string[]]$Lines, [datetime]$Since)
  foreach ($l in @($Lines)) {
    if (-not $l -or $l[0] -ne '{') { continue }
    # Cheap pre-check on the raw text: JSON parsing is the slow part, skip lines that cannot match.
    if ($l -notmatch '"type":"sample","time":"([^"]+)"') { continue }
    try { if ([datetime]$Matches[1] -lt $Since) { continue } } catch { }
    try { $o = $l | ConvertFrom-Json } catch { continue }
    if ($o.type -ne 'sample') { continue }
    $t = [datetime]$o.time
    if ($t -lt $Since) { continue }
    $g = $o.s.Gpu
    [pscustomobject]@{
      t    = $o.time
      fps  = $(if ($o.s.ClientConnected -and $g) { $g.EncoderFps } else { $null })
      leak = $o.s.HostPrivateMB
      gpu  = $(if ($g) { $g.GpuUtil } else { $null })
      enc  = $(if ($g) { $g.EncUtil } else { $null })
    }
  }
}

function Test-MacScreenDashboardHost {
  [CmdletBinding()] param([AllowEmptyString()][string]$HostHeader, [int]$Port)
  return ($HostHeader -eq "127.0.0.1:$Port" -or $HostHeader -eq "localhost:$Port")
}

function Get-MacScreenDashboardStatus {
  # Guard's status.json when fresh (< 20 s); otherwise a live sample taken here (no admin: no driver numbers).
  param([hashtable]$LiveState)
  $st = Join-Path $script:GuardDataDir 'status.json'
  try {
    $fi = New-Object IO.FileInfo($st)
    if ($fi.Exists -and ([datetime]::UtcNow - $fi.LastWriteTimeUtc).TotalSeconds -lt 20) {
      return '{"live":false,"status":' + [IO.File]::ReadAllText($st) + '}'
    }
  } catch { }
  $s = Get-MacScreenSample -State $LiveState
  $o = [pscustomobject]@{ updated = (Get-Date).ToString('o'); mode = 'live'; sample = (ConvertTo-MacScreenPlainSample $s); events = @() }
  return '{"live":true,"status":' + ($o | ConvertTo-Json -Depth 6 -Compress) + '}'
}

function Get-MacScreenDashboardHistory {
  param([int]$Minutes = 15)
  $dir = Join-Path $script:GuardDataDir 'logs'
  $file = Join-Path $dir ((Get-Date).ToString('yyyy-MM-dd') + '.jsonl')
  if (-not (Test-Path $file)) { return '[]' }
  $fs = [IO.File]::Open($file, 'Open', 'Read', 'ReadWrite')
  try {
    if ($fs.Length -gt 1048576) { [void]$fs.Seek(-1048576, 'End') }
    $lines = (New-Object IO.StreamReader($fs)).ReadToEnd() -split "`n"
  } finally { $fs.Dispose() }
  $pts = @(ConvertFrom-MacScreenHistory -Lines $lines -Since (Get-Date).AddMinutes(-$Minutes))
  if ($pts.Count -eq 0) { return '[]' }
  return (ConvertTo-Json -InputObject $pts -Compress -Depth 3)
}

function Start-MacScreenDashboard {
  # Serves dashboard.html and two JSON endpoints on 127.0.0.1 only. Exits after -IdleMinutes without requests.
  [CmdletBinding()] param([string]$HtmlPath, [int]$Port = $script:DashboardPort, [int]$IdleMinutes = 30)
  $html = [IO.File]::ReadAllBytes($HtmlPath)
  $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, $Port)
  $listener.Start()
  $live = @{}
  $lastHit = Get-Date
  $utf8 = New-Object Text.UTF8Encoding($false)
  try {
    $accept = $listener.AcceptTcpClientAsync()
    while (((Get-Date) - $lastHit).TotalMinutes -lt $IdleMinutes) {
      # Sleeps in the kernel until a request arrives (wakes once a minute to check the idle limit).
      if (-not $accept.Wait(60000)) { continue }
      $client = $accept.Result
      $accept = $listener.AcceptTcpClientAsync()
      try {
        $client.ReceiveTimeout = 3000
        $stream = $client.GetStream()
        $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII, $false, 4096, $true)
        $req = $reader.ReadLine()
        $hostHdr = ''
        while ($true) { $h = $reader.ReadLine(); if (-not $h) { break }; if ($h -match '^Host:\s*(.+)$') { $hostHdr = $Matches[1].Trim() } }
        $status = '404 Not Found'; $type = 'text/plain; charset=utf-8'; $body = $utf8.GetBytes('not found')
        if (-not (Test-MacScreenDashboardHost $hostHdr $Port)) {
          $status = '403 Forbidden'; $body = $utf8.GetBytes('forbidden')
        } elseif ($req -match '^GET (\S+) HTTP/1\.[01]$') {
          $path = $Matches[1]; $lastHit = Get-Date
          if ($path -eq '/' -or $path -eq '/index.html') { $status = '200 OK'; $type = 'text/html; charset=utf-8'; $body = $html }
          elseif ($path -eq '/api/status') { $status = '200 OK'; $type = 'application/json'; $body = $utf8.GetBytes((Get-MacScreenDashboardStatus -LiveState $live)) }
          elseif ($path -match '^/api/history(\?minutes=(\d{1,3}))?$') {
            $min = 15; if ($Matches[2]) { $min = [int]$Matches[2] }
            $status = '200 OK'; $type = 'application/json'; $body = $utf8.GetBytes((Get-MacScreenDashboardHistory -Minutes $min))
          }
        } else { $status = '405 Method Not Allowed'; $body = $utf8.GetBytes('GET only') }
        $head = "HTTP/1.1 $status`r`nContent-Type: $type`r`nContent-Length: $($body.Length)`r`nCache-Control: no-store`r`nX-Content-Type-Options: nosniff`r`nContent-Security-Policy: default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'`r`nConnection: close`r`n`r`n"
        $hb = [Text.Encoding]::ASCII.GetBytes($head)
        $stream.Write($hb, 0, $hb.Length); $stream.Write($body, 0, $body.Length); $stream.Flush()
      } catch { } finally { $client.Close() }
    }
  } finally { $listener.Stop() }
}

Export-ModuleMember -Function *-ApolloConf, *-MacScreen*
