# Stops and removes the deskflow-files receiver, including this PC's certificate.
$ErrorActionPreference = 'SilentlyContinue'
Get-Process -Name 'deskflow-files' | Stop-Process -Force
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'deskflow-files'
Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -eq "CN=deskflow-files $env:COMPUTERNAME" } | Remove-Item
Remove-Item -Recurse -Force (Join-Path $env:LOCALAPPDATA 'deskflow-files')
Remove-Item -Recurse -Force (Join-Path $env:APPDATA 'deskflow-files')
Remove-Item -Recurse -Force (Join-Path ([IO.Path]::GetTempPath()) 'deskflow-files')
Write-Host 'deskflow-files removed. On the Mac, also revoke this PC: ./pair.sh --list and delete its line.'
