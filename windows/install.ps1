<#
.SYNOPSIS
  Builds and installs the deskflow-files receiver on Windows.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File install.ps1 -Server 192.168.0.10:24801 -Token <token printed by mac/install.sh>

.NOTES
  Builds with the csc.exe that ships with Windows (.NET Framework 4.x); no SDK needed.
  If DeskflowFiles.cs is not next to this script, it is downloaded from GitHub.
#>
param(
  [Parameter(Mandatory = $true)][string]$Server,
  [Parameter(Mandatory = $true)][string]$Token,
  [int]$MaxTotalMB = 4096,
  [switch]$AllApps
)

$ErrorActionPreference = 'Stop'

$installDir = Join-Path $env:LOCALAPPDATA 'deskflow-files'
$configDir  = Join-Path $env:APPDATA 'deskflow-files'
$exe        = Join-Path $installDir 'deskflow-files.exe'
$source     = Join-Path $PSScriptRoot 'DeskflowFiles.cs'
$rawUrl     = 'https://raw.githubusercontent.com/luisdemarchi/deskflow-files/main/windows/DeskflowFiles.cs'

if ($Token.Length -lt 16) { throw 'Token too short. Use the one printed by mac/install.sh.' }
if ($Server -notmatch ':') { $Server = "${Server}:24801" }

New-Item -ItemType Directory -Force -Path $installDir, $configDir | Out-Null

if (-not (Test-Path $source)) {
  $source = Join-Path $installDir 'DeskflowFiles.cs'
  Write-Host "Downloading source from $rawUrl"
  Invoke-WebRequest -UseBasicParsing -Uri $rawUrl -OutFile $source
}

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw '.NET Framework 4 compiler (csc.exe) not found.' }

Get-Process -Name 'deskflow-files' -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 500

Write-Host 'Building...'
& $csc /nologo /optimize+ /target:winexe "/out:$exe" /r:System.Windows.Forms.dll /r:System.Drawing.dll $source
if ($LASTEXITCODE -ne 0) { throw "Build failed (csc exit $LASTEXITCODE)." }

$allAppsValue = if ($AllApps) { 'true' } else { 'false' }
@"
# deskflow-files receiver
server=$Server
token=$Token
maxTotalMB=$MaxTotalMB
# true = intercept Ctrl+V in every app, false = only Explorer and the desktop
allApps=$allAppsValue
"@ | Set-Content -Encoding UTF8 -Path (Join-Path $configDir 'config.ini')

# Start with Windows (current user only, no admin needed).
Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'deskflow-files' -Value "`"$exe`""

Start-Process -FilePath $exe

# Quick connectivity check.
try {
  $status = Invoke-RestMethod -Uri "http://$Server/status" -Headers @{ 'X-Token' = $Token } -TimeoutSec 3
  Write-Host "Connected to the Mac agent (clipboard change #$($status.changeCount))."
} catch {
  Write-Warning "Could not reach the Mac agent at $Server : $($_.Exception.Message)"
  Write-Warning 'Check the IP, the token, and that macOS allowed incoming connections for deskflow-files-mac.'
}

Write-Host ''
Write-Host "Installed: $exe"
Write-Host 'Copy files in Finder (Cmd+C), then press Ctrl+V in Explorer on this PC.'
