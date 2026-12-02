# Installs "Adobe Theme Light Dark Switcher" for the current user (no admin needed):
#  - copies the watcher + uninstaller to %LOCALAPPDATA%\AdobeThemeSync
#  - builds a tiny launcher exe so Windows "Startup apps" shows a proper name
#  - adds a Startup shortcut so it runs at every sign-in, and starts it now
#
# Optional: choose Photoshop's shade for Windows dark mode, e.g.
#   .\Install.ps1 -PhotoshopDark MediumGray
param(
    [ValidateSet('DarkGray', 'MediumGray', 'LightGray')][string]$PhotoshopDark = 'DarkGray'
)
$ErrorActionPreference = 'Stop'
$AppName = 'Adobe Theme Light Dark Switcher'
$dest    = Join-Path $env:LOCALAPPDATA 'AdobeThemeSync'
$startup = [Environment]::GetFolderPath('Startup')
New-Item -ItemType Directory -Force $dest | Out-Null

# Stop a running copy before replacing it
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -like '*AdobeThemeSync.ps1*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

$watcher = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AdobeThemeSync.ps1'))
$watcher = $watcher.Replace("Dark  = @{ Photoshop = 'kPanelBrightnessDarkGray'", "Dark  = @{ Photoshop = 'kPanelBrightness$PhotoshopDark'")
[IO.File]::WriteAllText((Join-Path $dest 'AdobeThemeSync.ps1'), $watcher)
Copy-Item (Join-Path $PSScriptRoot 'Uninstall.ps1') $dest -Force

# --- InDesign: install the startup script into every InDesign version's user Scripts folder
foreach ($scripts in Get-ChildItem "$env:APPDATA\Adobe\InDesign\Version *\*\Scripts" -Directory -ErrorAction SilentlyContinue) {
    $startupDir = Join-Path $scripts.FullName 'startup scripts'
    New-Item -ItemType Directory -Force $startupDir | Out-Null
    Copy-Item (Join-Path $PSScriptRoot 'InDesignThemeSync.jsx') $startupDir -Force
    Write-Host "InDesign startup script -> $startupDir (takes effect next time InDesign starts)"
}

# --- launcher exe: its version info is what Startup apps / Task Manager display
$exe = Join-Path $dest 'AdobeThemeSwitcher.exe'
$src = Join-Path $env:TEMP 'AdobeThemeSwitcher.cs'
@"
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
[assembly: AssemblyTitle("$AppName")]
[assembly: AssemblyDescription("$AppName")]
[assembly: AssemblyProduct("$AppName")]
[assembly: AssemblyCompany("AdobeThemeSync")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]
static class Program {
    static void Main() {
        string dir = Path.GetDirectoryName(Assembly.GetExecutingAssembly().Location);
        var psi = new ProcessStartInfo("powershell.exe",
            "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + Path.Combine(dir, "AdobeThemeSync.ps1") + "\"");
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = dir;
        Process.Start(psi);
    }
}
"@ | Set-Content -Path $src -Encoding UTF8

$csc  = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
# Put your own icon at assets\custom.ico to use it instead of the default (custom.ico is git-ignored)
$ico  = Join-Path $PSScriptRoot 'assets\custom.ico'
if (-not (Test-Path $ico)) { $ico = Join-Path $PSScriptRoot 'assets\icon.ico' }
$iconArg = @()
if (Test-Path $ico) { $iconArg += "/win32icon:$ico" }
Remove-Item (Join-Path $dest 'switcher.ico') -ErrorAction SilentlyContinue   # left over from older installs
Remove-Item $exe -Force -ErrorAction SilentlyContinue
$cscOut = & $csc /nologo /target:winexe /optimize "/out:$exe" $iconArg $src
if (-not (Test-Path $exe)) { throw "Could not build launcher:`n$($cscOut -join "`n")" }
Remove-Item $src -ErrorAction SilentlyContinue

# --- Startup shortcut (remove the old conhost-based one if present)
Remove-Item (Join-Path $startup 'AdobeThemeSync.lnk') -ErrorAction SilentlyContinue
Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder' -Name 'AdobeThemeSync.lnk' -ErrorAction SilentlyContinue

$lnk = Join-Path $startup "$AppName.lnk"
$s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$s.TargetPath = $exe
$s.WorkingDirectory = $dest
$s.Description = 'Syncs Photoshop, Illustrator and InDesign theme with Windows light/dark mode'
$s.Save()

# Start it through Explorer: it then runs as a normal (non-admin) user even if this installer
# was run from an admin window, and keeps running after this window closes.
Start-Process explorer.exe -ArgumentList "`"$exe`""
Write-Host "Installed to $dest and started. Log: $dest\log.txt"
