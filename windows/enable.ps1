# Starts the receiver and makes it start with Windows again (after disable.ps1).
$exe = Join-Path $env:LOCALAPPDATA 'deskflow-files\deskflow-files.exe'
if (-not (Test-Path $exe)) { throw 'Not installed. Run install.ps1.' }
Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'deskflow-files' -Value "`"$exe`""
Start-Process -FilePath $exe
Write-Host 'deskflow-files enabled.'
