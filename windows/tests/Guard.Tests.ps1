Describe 'guard: parsing' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'turns NVML readings into a GPU record' {
    $g = ConvertFrom-MacScreenNvml ([double[]](1, 60, 4120, 12, 3, 24.137, 55, 1437, 8188, 0))
    $g.EncoderSessions | Should -Be 1; $g.EncoderFps | Should -Be 60; $g.EncoderLatencyMs | Should -Be 4.12
    $g.GpuUtil | Should -Be 12; $g.EncUtil | Should -Be 3; $g.PowerW | Should -Be 24.1; $g.TempC | Should -Be 55
    $g.VramUsedMB | Should -Be 1437; $g.VramTotalMB | Should -Be 8188; $g.PState | Should -Be 'P0'
  }
  It 'leaves unread NVML values empty' {
    $g = ConvertFrom-MacScreenNvml ([double[]](0, 0, 0, [double]::NaN, 1, [double]::NaN, 50, 1, 2, [double]::NaN))
    $g.GpuUtil | Should -BeNullOrEmpty; $g.PowerW | Should -BeNullOrEmpty; $g.PState | Should -BeNullOrEmpty; $g.TempC | Should -Be 50
  }
  It 'returns null without an NVIDIA GPU' {
    ConvertFrom-MacScreenNvml $null | Should -BeNullOrEmpty
    ConvertFrom-MacScreenNvml ([double[]](@([double]::NaN) * 10)) | Should -BeNullOrEmpty
  }
  It 'names the Wi-Fi band from the channel frequency' {
    Get-MacScreenWifiBand 2437 | Should -Be '2.4 GHz'
    Get-MacScreenWifiBand 5745 | Should -Be '5 GHz'
    Get-MacScreenWifiBand 6115 | Should -Be '6 GHz'
    Get-MacScreenWifiBand 0 | Should -BeNullOrEmpty
  }
  It 'skips history lines before the window without parsing them' {
    $lines = @('{"type":"sample","time":"2026-12-07T10:00:00","s":{bad json',
               '{"type":"sample","time":"2026-12-07T19:00:00","s":{"ClientConnected":true,"HostPrivateMB":5,"Gpu":{"EncoderFps":60,"GpuUtil":9,"EncUtil":2}}}')
    $p = @(ConvertFrom-MacScreenHistory -Lines $lines -Since ([datetime]'2026-12-07T18:00:00'))
    $p.Count | Should -Be 1; $p[0].fps | Should -Be 60
  }
  It 'tracks the last client state and its time from Apollo log lines' {
    $s = Get-MacScreenClientState (Get-Content "$PSScriptRoot\fixtures\apollo-log-tail.txt")
    $s.Connected | Should -BeTrue
    $s.Since | Should -Be ([datetime]'2026-12-07 18:08:20.194')
  }
  It 'keeps the previous state when no client line is present' {
    $prev = [pscustomobject]@{ Connected = $false; Since = [datetime]'2026-12-07 10:00' }
    (Get-MacScreenClientState @('[x]: Info: nothing') -Previous $prev).Since | Should -Be $prev.Since
  }
}

Describe 'guard: client state across Apollo restarts' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'forgets an old disconnect while Apollo is stopped' {
    $old = [pscustomobject]@{ Connected = $false; Since = [datetime]'2026-12-07 18:08' }
    $s = Update-MacScreenClientState -Lines @() -Previous $old -ApolloRunning $false -Now ([datetime]'2026-12-07 19:50')
    $s.Connected | Should -BeFalse
    $s.Since | Should -BeNullOrEmpty
  }
  It 'starts the abandon clock when Apollo starts, not at the old disconnect' {
    $stopped = [pscustomobject]@{ Connected = $false; Since = $null }
    $s = Update-MacScreenClientState -Lines @() -Previous $stopped -ApolloRunning $true -Now ([datetime]'2026-12-07 19:55:46')
    $s.Since | Should -Be ([datetime]'2026-12-07 19:55:46')
  }
  It 'ignores log lines from before Apollo started' {
    $stopped = [pscustomobject]@{ Connected = $false; Since = $null }
    $s = Update-MacScreenClientState -Lines @('[2026-12-07 18:08:20.194]: Info: CLIENT DISCONNECTED') -Previous $stopped -ApolloRunning $true -Now ([datetime]'2026-12-07 19:55:46') -ApolloStarted ([datetime]'2026-12-07 19:55:40')
    $s.Since | Should -Be ([datetime]'2026-12-07 19:55:46')
  }
  It 'still tracks a real connection after the start' {
    $stopped = [pscustomobject]@{ Connected = $false; Since = $null }
    $s = Update-MacScreenClientState -Lines @('[2026-12-07 19:56:02.000]: Info: CLIENT CONNECTED') -Previous $stopped -ApolloRunning $true -Now ([datetime]'2026-12-07 19:56:05') -ApolloStarted ([datetime]'2026-12-07 19:55:40')
    $s.Connected | Should -BeTrue
    $s.Since | Should -Be ([datetime]'2026-12-07 19:56:02')
  }
}

Describe 'guard: decisions' {
  BeforeAll {
    Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force
    $now = [datetime]'2026-12-07 18:30'
    function S([hashtable]$o) {
      $b = @{ Now = $now; ApolloRunning = $true; VirtualPresent = $true; ClientConnected = $true
              ClientSince = $now.AddMinutes(-10); HostPrivateMB = 300; CommitPct = 70
              VirtualHz = 60; SignalMatches = $true }
      foreach ($k in $o.Keys) { $b[$k] = $o[$k] }
      [pscustomobject]$b
    }
  }
  It 'does nothing on a healthy session' { @(Get-MacScreenGuardAction (S @{})).Count | Should -Be 0 }
  It 'fixes the mode when the signal does not match the desktop' {
    (Get-MacScreenGuardAction (S @{ SignalMatches = $false })).Action | Should -Contain 'fix-mode'
  }
  It 'fixes the mode on an odd refresh rate but keeps 120 Hz' {
    (Get-MacScreenGuardAction (S @{ VirtualHz = 240 })).Action | Should -Contain 'fix-mode'
    @(Get-MacScreenGuardAction (S @{ VirtualHz = 120 })).Count | Should -Be 0
  }
  It 'frees leaked driver memory once no virtual display exists' {
    (Get-MacScreenGuardAction (S @{ VirtualPresent = $false; ClientConnected = $false; HostPrivateMB = 900 })).Action | Should -Contain 'restart-driver'
  }
  It 'never restarts the driver while the virtual display exists' {
    (Get-MacScreenGuardAction (S @{ HostPrivateMB = 5000 })).Action | Should -Not -Contain 'restart-driver'
  }
  It 'ends a session the Mac left more than 5 minutes ago' {
    (Get-MacScreenGuardAction (S @{ ClientConnected = $false; ClientSince = $now.AddMinutes(-6) })).Action | Should -Contain 'end-session'
  }
  It 'leaves a session the Mac left 2 minutes ago' {
    @(Get-MacScreenGuardAction (S @{ ClientConnected = $false; ClientSince = $now.AddMinutes(-2) })).Count | Should -Be 0
  }
  It 'warns at 90% memory and protects the ROG at 95%' {
    (Get-MacScreenGuardAction (S @{ CommitPct = 91 })).Action | Should -Contain 'warn-memory'
    (Get-MacScreenGuardAction (S @{ CommitPct = 96 })).Action | Should -Contain 'end-session'
  }
  It 'warns when the driver leak passes 2 GB during a session' {
    (Get-MacScreenGuardAction (S @{ HostPrivateMB = 2500 })).Action | Should -Contain 'warn-leak'
  }
  It 'respects a cooldown per action' {
    $last = @{ 'fix-mode' = $now.AddSeconds(-30) }
    @(Get-MacScreenGuardAction (S @{ SignalMatches = $false }) -LastRun $last).Count | Should -Be 0
  }
}

Describe 'guard: logs' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'logs only while the Mac screen is in use' {
    Test-MacScreenShouldLog ([pscustomobject]@{ ApolloRunning = $true;  VirtualPresent = $true;  ClientConnected = $false }) | Should -BeTrue
    Test-MacScreenShouldLog ([pscustomobject]@{ ApolloRunning = $true;  VirtualPresent = $false; ClientConnected = $false }) | Should -BeFalse
    Test-MacScreenShouldLog ([pscustomobject]@{ ApolloRunning = $false; VirtualPresent = $false; ClientConnected = $false }) | Should -BeFalse
  }
  It 'picks log files older than 14 days for deletion' {
    $now = [datetime]'2026-12-20'
    $names = @('2026-12-01.jsonl','2026-12-06.jsonl','2026-12-07.jsonl','2026-12-20.jsonl','notes.txt')
    @(Select-MacScreenOldLogs -Names $names -Now $now) | Should -Be @('2026-12-01.jsonl')
  }
}

Describe 'dashboard helpers' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'turns logged samples from the last N minutes into chart points' {
    $now = [datetime]'2026-12-07T19:30:00'
    $lines = @(
      '{"type":"sample","time":"2026-12-07T19:00:00","s":{"ClientConnected":true,"HostPrivateMB":100,"Gpu":{"EncoderFps":59,"GpuUtil":10,"EncUtil":3}}}',
      '{"type":"event","time":"2026-12-07T19:25:00","action":"fix-mode"}',
      '{"type":"sample","time":"2026-12-07T19:25:00","s":{"ClientConnected":true,"HostPrivateMB":120,"Gpu":{"EncoderFps":58.5,"GpuUtil":12,"EncUtil":4}}}',
      '{"type":"sample","time":"2026-12-07T19:26:00","s":{"ClientConnected":false,"HostPrivateMB":130,"Gpu":null}}',
      'not json')
    $p = @(ConvertFrom-MacScreenHistory -Lines $lines -Since $now.AddMinutes(-15))
    $p.Count | Should -Be 2
    $p[0].fps | Should -Be 58.5; $p[0].leak | Should -Be 120; $p[0].gpu | Should -Be 12
    $p[1].fps | Should -BeNullOrEmpty
  }
  It 'only answers requests addressed to this PC (blocks DNS rebinding)' {
    Test-MacScreenDashboardHost '127.0.0.1:47999' 47999 | Should -BeTrue
    Test-MacScreenDashboardHost 'localhost:47999' 47999 | Should -BeTrue
    Test-MacScreenDashboardHost 'evil.example:47999' 47999 | Should -BeFalse
    Test-MacScreenDashboardHost '' 47999 | Should -BeFalse
  }
}

Describe 'serialization' {
  BeforeAll { Import-Module "$PSScriptRoot\..\MacScreen.psm1" -Force }
  It 'writes dates as ISO strings the dashboard can read' {
    $j = ConvertTo-MacScreenPlainSample ([pscustomobject]@{ Now = [datetime]'2026-12-07T19:00:00'; X = 1 }) | ConvertTo-Json -Compress
    $j | Should -Match '"Now":"2026-12-07T19:00:00'
    $j | Should -Not -Match 'Date\('
  }
}
