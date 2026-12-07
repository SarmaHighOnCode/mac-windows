# MacScreen CLI (Windows PowerShell 5.1). Usage: macscreen.ps1 <command> [args]
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'MacScreen.psm1') -Force

$Usage = @'
Usage: macscreen.ps1 <command>
  start               start Apollo before connecting the Mac (needs admin)
  stop                stop Apollo when you are done (needs admin)
  setup               configure and lock down Apollo (needs admin)
  use-vdd             stream the Virtual Display Driver screen instead of Apollo's own (needs admin)
  restore             put the original Apollo config back (needs admin)
  status              show displays and whether the Mac screen is connected
  arrange [side]      place the Mac screen: Right (default) | Left | Above | Below
  scale [percent]     set Windows scale of the Mac screen (default 175)
  doctor              check everything that can go wrong
  handoff <AppName>   print the settings the Mac needs
  dashboard           open the live monitor page (this PC only)
  guard <install|uninstall|status>  background guard that fixes the Mac screen and frees leaked memory
'@

function Invoke-Elevated([string]$Cmd) {
  # Elevation check happens before any file is touched.
  if (Test-MacScreenElevated) { return $null }
  $log = Join-Path $env:TEMP ('macscreen-' + [guid]::NewGuid().ToString('N') + '.log')
  $wrapped = "& '$PSCommandPath' $Cmd *> '$log'; exit `$LASTEXITCODE"
  try {
    $p = Start-Process powershell -Verb RunAs -Wait -PassThru -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-Command',$wrapped
  } catch {
    Write-Host 'This needs administrator rights. Run it again and click Yes.'
    return 2
  }
  if (Test-Path $log) { Get-Content $log | Write-Host; Remove-Item $log -ErrorAction SilentlyContinue }
  return [int]$p.ExitCode
}

$cmd  = if ($args.Count -gt 0) { [string]$args[0] } else { '' }
$rest = @(if ($args.Count -gt 1) { $args[1..($args.Count - 1)] })

try {
  switch ($cmd) {
    'setup' {
      $code = Invoke-Elevated 'setup'
      if ($null -ne $code) { exit $code }
      $r = Invoke-MacScreenSetup
      if ($r.Changed) { Write-Host "Apollo configured ($($r.Keys -join ', ')). Backup: $($r.BackupPath)" }
      else { Write-Host 'Apollo was already configured. Nothing changed.' }
      Write-Host 'Apollo now starts only when you run: macscreen.ps1 start'
      exit 0
    }
    'start' {
      $code = Invoke-Elevated 'start'
      if ($null -ne $code) { exit $code }
      $on = Start-MacScreenApollo
      if ($on) { Write-Host 'Mac screen is on (2560x1600, right of the ROG screen).' }
      else { Write-Host 'Note: the Virtual Display Driver screen was not found; Apollo will use its own virtual display.' }
      Write-Host 'Apollo is running. Connect from the Mac now.'
      exit 0
    }
    'stop' {
      $code = Invoke-Elevated 'stop'
      if ($null -ne $code) { exit $code }
      Stop-MacScreenApollo
      Write-Host 'Apollo stopped and the Mac screen switched off. The laptop is no longer reachable for streaming.'
      exit 0
    }
    'use-vdd' {
      $code = Invoke-Elevated 'use-vdd'
      if ($null -ne $code) { exit $code }
      $r = Invoke-MacScreenUseVdd
      Write-Host "Apollo now streams the Virtual Display Driver screen ($($r.DeviceId)); `"Mac Screen`" no longer creates its own display."
      Write-Host "Backups: $($r.Backup) in C:\Program Files\Apollo\config"
      exit 0
    }
    'restore' {
      $code = Invoke-Elevated 'restore'
      if ($null -ne $code) { exit $code }
      Restore-MacScreenConf
      Write-Host 'Original Apollo config restored.'
      exit 0
    }
    'status' {
      $d = @(Get-MacScreenDisplay)
      $d | Where-Object { $_.Active } | Format-Table DeviceName, AdapterString, IsPrimary, IsVirtual, X, Y, Width, Height, Hz -AutoSize | Out-String -Width 200 | Write-Host
      $state = Get-MacScreenState -Displays $d -VirtualMonitorPresent (Test-MacScreenVirtualMonitorPresent)
      Write-Host "Mac screen: $state"
      if ($state -eq 'mirrored') { Write-Host 'It is a copy of the ROG screen. Press Win+P > Extend, then in Moonlight quit the session and start "Mac Screen" again.' }
      exit 0
    }
    'arrange' {
      $side = if ($rest.Count -gt 0) { [string]$rest[0] } else { 'Right' }
      if ($side -notin 'Left','Right','Above','Below') { Write-Host $Usage; exit 2 }
      exit (Set-MacScreenArrangement -Side $side)
    }
    'scale' {
      $pct = if ($rest.Count -gt 0) { [int]$rest[0] } else { 175 }
      if ($pct -notin 100,125,150,175,200,225,250) { Write-Host 'Scale must be one of 100 125 150 175 200 225 250.'; exit 2 }
      exit (Set-MacScreenScale -Percent $pct)
    }
    'doctor' {
      $checks = @(Get-MacScreenDoctor)
      foreach ($c in $checks) {
        $tag = switch ($c.Status) { 'Pass' { '[ OK ]' } 'Warn' { '[WARN]' } default { '[FAIL]' } }
        Write-Host ("{0} {1,-24} {2}" -f $tag, $c.Name, $c.Detail)
        if ($c.Status -ne 'Pass' -and $c.Fix) { Write-Host ("       fix: {0}" -f $c.Fix) }
      }
      if (@($checks | Where-Object Status -eq 'Fail').Count -gt 0) { exit 1 }
      exit 0
    }
    'handoff' {
      if ($rest.Count -lt 1 -or [string]::IsNullOrWhiteSpace([string]$rest[0])) { Write-Host 'Usage: macscreen.ps1 handoff <AppName>'; exit 2 }
      ConvertTo-MacScreenHandoffLines (Get-MacScreenHandoff -AppName ([string]$rest[0])) | ForEach-Object { Write-Host $_ }
      exit 0
    }
    'guard' {
      $sub = if ($rest.Count -gt 0) { [string]$rest[0] } else { 'status' }
      switch ($sub) {
        'install' {
          $code = Invoke-Elevated "guard install"
          if ($null -ne $code) { exit $code }
          Install-MacScreenGuard -SourceDir $PSScriptRoot -UserId "$env:USERDOMAIN\$env:USERNAME"
          Write-Host 'MacScreen Guard installed and started. It runs at logon, hidden, below-normal priority.'
          Write-Host 'Remove it any time with: macscreen.ps1 guard uninstall'
          exit 0
        }
        'uninstall' {
          $code = Invoke-Elevated "guard uninstall"
          if ($null -ne $code) { exit $code }
          Uninstall-MacScreenGuard
          Write-Host 'MacScreen Guard removed (task, program copy and logs).'
          exit 0
        }
        'status' {
          $i = Get-MacScreenGuardInfo
          if (-not $i.Installed) { Write-Host 'Guard: not installed (macscreen.ps1 guard install)'; exit 1 }
          Write-Host "Guard: installed, task $($i.TaskState)"
          if ($i.Status) {
            $s = $i.Status.sample
            Write-Host "Last update: $($i.Status.updated)  mode: $($i.Status.mode)"
            Write-Host ("Driver memory: {0} MB   memory budget: {1}%   encoder fps: {2}" -f $s.HostPrivateMB, $s.CommitPct, $(if ($s.Gpu) { $s.Gpu.EncoderFps } else { '-' }))
            foreach ($e in @($i.Status.events | Select-Object -Last 5)) { Write-Host ("  {0}  {1}: {2}" -f $e.time, $e.action, $e.reason) }
          }
          exit 0
        }
        default { Write-Host 'Usage: macscreen.ps1 guard <install|uninstall|status>'; exit 2 }
      }
    }
    'dashboard' {
      $url = "http://127.0.0.1:47999/"
      $busy = $false
      try { $c = New-Object Net.Sockets.TcpClient; $c.Connect('127.0.0.1', 47999); $c.Close(); $busy = $true } catch { }
      if (-not $busy) {
        $mod = Join-Path $PSScriptRoot 'MacScreen.psm1'; $html = Join-Path $PSScriptRoot 'dashboard.html'
        $cmdText = "Import-Module '$mod' -Force; Start-MacScreenDashboard -HtmlPath '$html'"
        Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-Command',$cmdText | Out-Null
        Start-Sleep -Milliseconds 1500
      }
      Start-Process $url
      Write-Host "Dashboard: $url (closes itself after 30 minutes without a viewer)"
      exit 0
    }
    default {
      Write-Host $Usage
      exit 2
    }
  }
} catch {
  Write-Host ("Error: " + $_.Exception.Message)
  exit 1
}
