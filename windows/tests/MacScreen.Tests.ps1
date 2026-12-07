Describe 'Apollo conf' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force
              $lines = Get-Content "$PSScriptRoot\fixtures\sunshine.sample.conf" }
  It 'round-trips untouched' {
    (ConvertTo-ApolloConf (ConvertFrom-ApolloConf $lines)) | Should -Be $lines
  }
  It 'splits on the first = only' {
    (ConvertFrom-ApolloConf $lines)['sunshine_name'] | Should -Be 'ROG=Strix'
  }
  It 'updates in place and appends new keys' {
    $m = Merge-ApolloConf (ConvertFrom-ApolloConf $lines) @{ min_log_level='debug'; new_key='x' }
    $out = ConvertTo-ApolloConf $m
    $out[4] | Should -Be 'min_log_level = debug'
    $out[5] | Should -Be 'new_key = x'
    $out[1] | Should -Be $lines[1]
  }
  It 'accepts an empty file' { @(ConvertTo-ApolloConf (ConvertFrom-ApolloConf @())).Count | Should -Be 0 }
  It 'keeps non-canonical lines byte-identical when untouched' {
    $odd = @('a=1', '  b   =   2', '#c')
    $m = Merge-ApolloConf (ConvertFrom-ApolloConf $odd) @{ a = '9' }
    $out = ConvertTo-ApolloConf $m
    $out[0] | Should -Be 'a = 9'
    $out[1] | Should -Be $odd[1]
    $out[2] | Should -Be '#c'
  }
}

Describe 'setup' {
  BeforeAll {
    Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force
    $fixture = Get-Content "$PSScriptRoot\fixtures\sunshine.sample.conf"
    $dir = Join-Path $TestDrive 'Apollo'
    New-Item -ItemType Directory "$dir\config" | Out-Null
    Copy-Item "$PSScriptRoot\fixtures\sunshine.sample.conf" "$dir\config\sunshine.conf"
  }
  It 'backs up once, then writes desired keys' {
    $r = Invoke-MacScreenSetup -ApolloDir $dir -NoRestart
    $r.Changed | Should -BeTrue
    Test-Path "$dir\config\sunshine.conf.macscreen.bak" | Should -BeTrue
    (Get-Content "$dir\config\sunshine.conf")[1] | Should -Be $fixture[1]
    (Get-Content "$dir\config\sunshine.conf") -join "`n" | Should -Match 'dd_configuration_option = verify_only'
  }
  It 'locks the Web UI to this PC and requires stream encryption' {
    $c = Get-Content "$dir\config\sunshine.conf"
    $c | Should -Contain 'origin_web_ui_allowed = pc'
    $c | Should -Contain 'lan_encryption_mode = 2'
  }
  It 'is idempotent and never overwrites the backup' {
    $bak = Get-Content "$dir\config\sunshine.conf.macscreen.bak"
    (Invoke-MacScreenSetup -ApolloDir $dir -NoRestart).Changed | Should -BeFalse
    Get-Content "$dir\config\sunshine.conf.macscreen.bak" | Should -Be $bak
  }
  It 'writes no BOM' {
    $b = [IO.File]::ReadAllBytes("$dir\config\sunshine.conf")
    $b[0] | Should -Not -Be 0xEF
  }
  It 'restore puts the original back' {
    Restore-MacScreenConf -ApolloDir $dir -NoRestart
    Get-Content "$dir\config\sunshine.conf" | Should -Be $fixture
  }
  It 'fails clearly when Apollo is missing' {
    { Invoke-MacScreenSetup -ApolloDir "$TestDrive\nope" -NoRestart } | Should -Throw '*Apollo is not installed*'
  }
}

Describe 'hotspot range' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'allows the iPhone hotspot range' {
    Get-MacScreenAllowedRemote | Should -Be '172.20.10.0/28'
    Test-MacScreenInAllowedRange '172.20.10.2'  | Should -BeTrue
    Test-MacScreenInAllowedRange '172.20.10.14' | Should -BeTrue
  }
  It 'rejects everything else' {
    Test-MacScreenInAllowedRange '172.20.10.16'  | Should -BeFalse
    Test-MacScreenInAllowedRange '10.0.0.5' | Should -BeFalse
    Test-MacScreenInAllowedRange '172.20.11.2'   | Should -BeFalse
    Test-MacScreenInAllowedRange ''              | Should -BeFalse
    Test-MacScreenInAllowedRange $null           | Should -BeFalse
  }
}

Describe 'arrange maths' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force
              $p = [pscustomobject]@{ X=0; Y=0; Width=1920; Height=1200 } }
  It 'Right'  { $r = Get-MacScreenPosition $p 2560 1600 Right; $r.X | Should -Be 1920;  $r.Y | Should -Be 0 }
  It 'Left'   { $r = Get-MacScreenPosition $p 2560 1600 Left;  $r.X | Should -Be -2560; $r.Y | Should -Be 0 }
  It 'Above'  { $r = Get-MacScreenPosition $p 2560 1600 Above; $r.X | Should -Be -320;  $r.Y | Should -Be -1600 }
  It 'Below'  { $r = Get-MacScreenPosition $p 2560 1600 Below; $r.X | Should -Be -320;  $r.Y | Should -Be 1200 }
  It 'is relative to a primary that is not at 0,0' {
    $q = [pscustomobject]@{ X=100; Y=50; Width=1920; Height=1200 }
    (Get-MacScreenPosition $q 2560 1600 Right).X | Should -Be 2020
  }
}
Describe 'target selection' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'picks the active SudoMaker display and ignores a third monitor' {
    $d = @(
      [pscustomobject]@{ DeviceName='\.\DISPLAY1'; IsPrimary=$true;  IsVirtual=$false; Active=$true },
      [pscustomobject]@{ DeviceName='\.\DISPLAY5'; IsPrimary=$false; IsVirtual=$false; Active=$true },
      [pscustomobject]@{ DeviceName='\.\DISPLAY9'; IsPrimary=$false; IsVirtual=$true;  Active=$true })
    (Select-MacScreenTarget $d).DeviceName | Should -Be '\.\DISPLAY9'
  }
  It 'returns null when the virtual display is inactive' {
    Select-MacScreenTarget @([pscustomobject]@{ DeviceName='x'; IsPrimary=$false; IsVirtual=$true; Active=$false }) | Should -BeNullOrEmpty
  }
}

Describe 'wifi check' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'passes on fast 5 GHz' { (Test-MacScreenWifi (Get-Content "$PSScriptRoot\fixtures\netsh-5ghz.txt" -Raw)).Status | Should -Be 'Pass' }
  It 'warns on 2.4 GHz'     { (Test-MacScreenWifi (Get-Content "$PSScriptRoot\fixtures\netsh-24ghz.txt" -Raw)).Status | Should -Be 'Warn' }
  It 'warns, not throws, on garbage' { (Test-MacScreenWifi 'Es gibt keine Drahtlosschnittstelle').Status | Should -Be 'Warn' }
  It 'warns on empty' { (Test-MacScreenWifi '').Status | Should -Be 'Warn' }
  It 'warns on a slow 5 GHz link and names the rate' {
    $r = Test-MacScreenWifi ((Get-Content "$PSScriptRoot\fixtures\netsh-5ghz.txt" -Raw) -replace 'rate \(Mbps\)(\s*): 866','rate (Mbps)$1: 138')
    $r.Status | Should -Be 'Warn'; $r.Detail | Should -Match '138'
  }
}
Describe 'doctor' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'returns well-formed checks and never throws' {
    $c = @(Get-MacScreenDoctor -ApolloDir "$TestDrive\nope")
    $c.Count | Should -BeGreaterThan 8
    foreach ($x in $c) { $x.Status | Should -BeIn 'Pass','Warn','Fail'; $x.Name | Should -Not -BeNullOrEmpty }
    ($c | Where-Object Name -eq 'Apollo installed').Status | Should -Be 'Fail'
  }
}

Describe 'handoff' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'carries the fixed stream defaults and the app name' {
    $h = Get-MacScreenHandoff -AppName 'Virtual Display'
    $h.AppName | Should -Be 'Virtual Display'
    $h.Resolution | Should -Be '2560x1600'; $h.Fps | Should -Be 60; $h.Codec | Should -Be 'HEVC'; $h.BitrateKbps | Should -Be 40000
    $h.HostName | Should -Not -BeNullOrEmpty
  }
  It 'formats KEY=value lines the Mac config accepts' {
    $l = @(ConvertTo-MacScreenHandoffLines (Get-MacScreenHandoff -AppName 'Virtual Display'))
    $l.Count | Should -Be 6
    $l[2] | Should -Be 'APP="Virtual Display"'
    $l[3] | Should -Be 'RES=2560x1600'; $l[4] | Should -Be 'FPS=60'; $l[5] | Should -Be 'BITRATE=40000'
  }
}

Describe 'desired conf protects the ROG screen' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'never lets Apollo change the physical screen resolution or refresh rate' {
    $d = Get-MacScreenDesiredConf
    $d['dd_resolution_option']   | Should -Be 'disabled'
    $d['dd_refresh_rate_option'] | Should -Be 'disabled'
  }
}

Describe 'Mac screen state' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force
    $rog = [pscustomobject]@{ DeviceName='\.\DISPLAY1'; IsPrimary=$true; IsVirtual=$false; Active=$true } }
  It 'connected when the virtual display is its own desktop' {
    $v = [pscustomobject]@{ DeviceName='\.\DISPLAY9'; IsPrimary=$false; IsVirtual=$true; Active=$true }
    Get-MacScreenState -Displays @($rog, $v) -VirtualMonitorPresent $true | Should -Be 'connected'
  }
  It 'mirrored when the virtual monitor exists but has no desktop of its own' {
    Get-MacScreenState -Displays @($rog) -VirtualMonitorPresent $true | Should -Be 'mirrored'
  }
  It 'not connected when there is no virtual monitor' {
    Get-MacScreenState -Displays @($rog) -VirtualMonitorPresent $false | Should -Be 'not connected'
  }
}

Describe 'second-monitor stream settings' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'does not send Windows sound to the Mac' {
    (Get-MacScreenDesiredConf)['stream_audio'] | Should -Be 'disabled'
  }
  It 'asks Apollo to create the virtual display at double refresh' {
    (Get-MacScreenDesiredConf)['double_refreshrate'] | Should -Be 'enabled'
  }
  It 'keeps 120 Hz (double refresh) as it is' {
    Get-MacScreenTargetHz -Modes @('2560x1600@60','2560x1600@120') -Width 2560 -Height 1600 -CurrentHz 120 | Should -Be 120
  }
  It 'moves an odd rate such as 240 Hz to 60 Hz when offered' {
    Get-MacScreenTargetHz -Modes @('2560x1600@60','2560x1600@120','3840x2160@240') -Width 2560 -Height 1600 -CurrentHz 240 | Should -Be 60
  }
  It 'returns nothing when 60 Hz is not offered at that size' {
    Get-MacScreenTargetHz -Modes @('2560x1600@120') -Width 2560 -Height 1600 -CurrentHz 240 | Should -BeNullOrEmpty
  }
}

Describe 'use-vdd: point Apollo at the Virtual Display Driver screen' {
  BeforeAll {
    Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force
    $script:log = @'
[2026-01-01 10:00:00.000]: Info: Currently available display devices:
[
  {
    "device_id": "{11111111-1111-1111-1111-111111111111}",
    "display_name": "\\\\.\\DISPLAY1",
    "friendly_name": "Laptop panel"
  }
]
[2026-01-01 10:05:00.000]: Info: Currently available display devices:
[
  {
    "device_id": "{11111111-1111-1111-1111-111111111111}",
    "display_name": "\\\\.\\DISPLAY1",
    "friendly_name": "Laptop panel"
  },
  {
    "device_id": "{22222222-2222-2222-2222-222222222222}",
    "display_name": "\\\\.\\DISPLAY19",
    "friendly_name": "VDD by MTT"
  }
]
[2026-01-01 10:05:01.000]: Info: nvprefs: ...
'@
  }
  It 'finds the VDD screen id in the latest device list Apollo logged' {
    Get-MacScreenVddDeviceId $script:log | Should -Be '{22222222-2222-2222-2222-222222222222}'
  }
  It 'returns nothing when Apollo has not listed a VDD screen' {
    Get-MacScreenVddDeviceId ($script:log -replace 'VDD by MTT', 'Other') | Should -BeNullOrEmpty
    Get-MacScreenVddDeviceId 'no device list here' | Should -BeNullOrEmpty
  }
  It 'returns nothing when two VDD screens are listed (ambiguous)' {
    $two = $script:log -replace '"Laptop panel"\s*\},\s*\{', '"VDD by MTT" }, {'
    Get-MacScreenVddDeviceId $two | Should -BeNullOrEmpty
  }
  It 'turns off "create virtual display" only for the named app' {
    $json = '{"apps":[{"name":"Desktop","virtual-display":false},{"name":"Mac Screen","virtual-display":true}],"env":{}}'
    $o = (Set-MacScreenAppVirtualDisplay -Json $json -AppName 'Mac Screen' -Enabled $false) | ConvertFrom-Json
    ($o.apps | Where-Object name -eq 'Mac Screen').'virtual-display' | Should -BeFalse
    ($o.apps | Where-Object name -eq 'Desktop').'virtual-display' | Should -BeFalse
    @($o.apps).Count | Should -Be 2
  }
  It 'fails clearly when the app does not exist' {
    { Set-MacScreenAppVirtualDisplay -Json '{"apps":[]}' -AppName 'Mac Screen' -Enabled $false } | Should -Throw '*Mac Screen*'
  }
}

Describe 'signed virtual display (VDD) as the Mac screen' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'treats both virtual display drivers as the Mac screen' {
    Test-MacScreenVirtualAdapter 'SudoMaker Virtual Display Adapter' | Should -BeTrue
    Test-MacScreenVirtualAdapter 'Virtual Display Driver' | Should -BeTrue
  }
  It 'never treats a real GPU as the Mac screen' {
    Test-MacScreenVirtualAdapter 'NVIDIA GeForce RTX 4060 Laptop GPU' | Should -BeFalse
    Test-MacScreenVirtualAdapter 'Intel(R) UHD Graphics' | Should -BeFalse
    Test-MacScreenVirtualAdapter '' | Should -BeFalse
  }
  It 'prefers 120 Hz for the fastest capture when offered' {
    Get-MacScreenPreferredHz -Modes @('2560x1600@60','2560x1600@120') -Width 2560 -Height 1600 | Should -Be 120
  }
  It 'falls back to 60 Hz' {
    Get-MacScreenPreferredHz -Modes @('2560x1600@60') -Width 2560 -Height 1600 | Should -Be 60
  }
  It 'returns nothing when neither is offered at that size' {
    Get-MacScreenPreferredHz -Modes @('1920x1080@60') -Width 2560 -Height 1600 | Should -BeNullOrEmpty
  }
  It 'picks the VDD screen to switch on, never the main screen' {
    $d = @(
      [pscustomobject]@{ DeviceName='\\.\DISPLAY1';  AdapterString='NVIDIA GeForce RTX 4060 Laptop GPU'; IsPrimary=$true;  Active=$true },
      [pscustomobject]@{ DeviceName='\\.\DISPLAY9';  AdapterString='SudoMaker Virtual Display Adapter'; IsPrimary=$false; Active=$false },
      [pscustomobject]@{ DeviceName='\\.\DISPLAY19'; AdapterString='Virtual Display Driver';            IsPrimary=$false; Active=$false })
    (Select-MacScreenVddDisplay $d).DeviceName | Should -Be '\\.\DISPLAY19'
    Select-MacScreenVddDisplay @($d[0]) | Should -BeNullOrEmpty
    Select-MacScreenVddDisplay @([pscustomobject]@{ DeviceName='\\.\DISPLAY19'; AdapterString='Virtual Display Driver'; IsPrimary=$true; Active=$true }) | Should -BeNullOrEmpty
  }
}
