# Stops the receiver and keeps it from starting with Windows. Nothing is deleted.
# Turn it back on with enable.ps1.
Get-Process -Name 'deskflow-files' -ErrorAction SilentlyContinue | Stop-Process -Force
Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'deskflow-files' -ErrorAction SilentlyContinue
Write-Host 'deskflow-files disabled (stopped, will not start with Windows). Ctrl+V works as usual.'
