# Stops and removes the deskflow-files receiver.
$ErrorActionPreference = 'SilentlyContinue'
Get-Process -Name 'deskflow-files' | Stop-Process -Force
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'deskflow-files'
Remove-Item -Recurse -Force (Join-Path $env:LOCALAPPDATA 'deskflow-files')
Remove-Item -Recurse -Force (Join-Path $env:APPDATA 'deskflow-files')
Remove-Item -Recurse -Force (Join-Path ([IO.Path]::GetTempPath()) 'deskflow-files')
Write-Host 'deskflow-files removed.'
