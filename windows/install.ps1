<#
.SYNOPSIS
  Builds and installs the deskflow-files receiver on Windows and pairs it with the Mac.

.EXAMPLE
  # On the Mac first:  ./pair.sh   (opens a 5-minute pairing window)
  powershell -ExecutionPolicy Bypass -File install.ps1 -Server 192.168.0.10:24801 -ServerFingerprint <fingerprint printed by mac/install.sh>

.NOTES
  - Builds with the csc.exe that ships with Windows (.NET Framework 4.x); no SDK needed.
  - Creates this PC's certificate in the current user's certificate store (key not
    exportable). The Mac accepts only certificates it has paired.
  - If DeskflowFiles.cs is not next to this script, it is downloaded from GitHub.
#>
param(
  [Parameter(Mandatory = $true)][string]$Server,
  [Parameter(Mandatory = $true)][string]$ServerFingerprint,
  [int]$MaxTotalMB = 4096,
  [switch]$AllApps
)

$ErrorActionPreference = 'Stop'

$installDir = Join-Path $env:LOCALAPPDATA 'deskflow-files'
$configDir  = Join-Path $env:APPDATA 'deskflow-files'
$exe        = Join-Path $installDir 'deskflow-files.exe'
$source     = Join-Path $PSScriptRoot 'DeskflowFiles.cs'
$rawUrl     = 'https://raw.githubusercontent.com/luisdemarchi/deskflow-files/main/windows/DeskflowFiles.cs'
$certName   = "CN=deskflow-files $env:COMPUTERNAME"

$ServerFingerprint = $ServerFingerprint.Replace(':', '').ToLowerInvariant()
if ($ServerFingerprint -notmatch '^[0-9a-f]{64}$') { throw 'ServerFingerprint must be the 64-hex SHA-256 printed by mac/install.sh.' }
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

# This PC's identity: created once, private key stays in the Windows store.
$cert = Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq $certName -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date) } | Select-Object -First 1
if (-not $cert) {
  Write-Host 'Creating this PC certificate...'
  $cert = New-SelfSignedCertificate -Subject $certName -CertStoreLocation 'Cert:\CurrentUser\My' `
    -KeyAlgorithm RSA -KeyLength 2048 -KeyExportPolicy NonExportable -KeySpec KeyExchange `
    -Provider 'Microsoft Enhanced RSA and AES Cryptographic Provider' `
    -NotAfter (Get-Date).AddYears(10) -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.2')
}
$sha = [Security.Cryptography.SHA256]::Create()
$clientFingerprint = ([BitConverter]::ToString($sha.ComputeHash($cert.RawData))).Replace('-', '').ToLowerInvariant()

$allAppsValue = if ($AllApps) { 'true' } else { 'false' }
@"
# deskflow-files receiver
server=$Server
# SHA-256 of the Mac agent certificate (pinned)
serverFingerprint=$ServerFingerprint
# this PC's certificate in Cert:\CurrentUser\My
clientThumbprint=$($cert.Thumbprint)
maxTotalMB=$MaxTotalMB
# true = intercept Ctrl+V in every app, false = only Explorer and the desktop
allApps=$allAppsValue
"@ | Set-Content -Encoding UTF8 -Path (Join-Path $configDir 'config.ini')

# Start with Windows (current user only, no admin needed).
Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'deskflow-files' -Value "`"$exe`""

Write-Host 'Connecting to the Mac (pairing)...'
$test = Start-Process -FilePath $exe -ArgumentList '--test' -Wait -PassThru
switch ($test.ExitCode) {
  0 { Write-Host 'Paired and connected to the Mac agent.' -ForegroundColor Green }
  2 { Write-Warning 'The Mac certificate does not match -ServerFingerprint. Check the value printed by mac/install.sh.' }
  3 { Write-Warning 'The Mac refused this PC. Run ./pair.sh on the Mac and run this installer again within 5 minutes.' }
  default { Write-Warning "Could not reach the Mac agent at $Server. Check the IP and any firewall/antivirus on the Mac. Log: $configDir\receiver.log" }
}

Start-Process -FilePath $exe

Write-Host ''
Write-Host "Installed:            $exe"
Write-Host "This PC fingerprint:  $clientFingerprint"
Write-Host 'Use: copy files in Finder (Cmd+C), then press Ctrl+V in Explorer on this PC.'
Write-Host 'Pause: tray icon > Sair.  Disable autostart: disable.ps1.  Remove: uninstall.ps1.'
