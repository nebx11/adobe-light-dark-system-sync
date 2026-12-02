# Stops "Adobe Theme Light Dark Switcher" and removes it (leaves your app themes as they are).
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*AdobeThemeSync.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
$startup = [Environment]::GetFolderPath('Startup')
foreach ($n in 'Adobe Theme Light Dark Switcher.lnk', 'AdobeThemeSync.lnk') {
    Remove-Item (Join-Path $startup $n) -ErrorAction SilentlyContinue
    Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' -Name $n -ErrorAction SilentlyContinue
}
Get-ChildItem "$env:APPDATA\Adobe\InDesign\Version *\*\Scripts\startup scripts\InDesignThemeSync.jsx" -ErrorAction SilentlyContinue |
    Remove-Item -Force   # InDesign's startup script (its idle check stops at the next InDesign restart)
Remove-Item (Join-Path $env:APPDATA 'AdobeThemeSync') -Recurse -Force -ErrorAction SilentlyContinue
Set-Location $env:TEMP   # so the folder can be deleted even if run from inside it
Remove-Item (Join-Path $env:LOCALAPPDATA 'AdobeThemeSync') -Recurse -Force -ErrorAction SilentlyContinue
Write-Host 'Adobe Theme Light Dark Switcher removed.'
