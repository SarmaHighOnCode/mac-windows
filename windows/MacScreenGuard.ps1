# MacScreen Guard: watches the Mac-screen session on the ROG and keeps it healthy.
# Installed copy lives in C:\Program Files\MacScreen and runs from the "MacScreen Guard" logon task.
# Data: C:\ProgramData\MacScreen\status.json (latest) and logs\YYYY-MM-DD.jsonl (only during sessions).
param([switch]$Once)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'MacScreen.psm1') -Force
Start-MacScreenGuard -Once:$Once
