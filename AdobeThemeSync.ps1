<#
  AdobeThemeSync - keeps Photoshop, Illustrator and InDesign UI brightness
  in step with the Windows light/dark app mode.

  Usage:
    .\AdobeThemeSync.ps1                 # run as a background watcher
    .\AdobeThemeSync.ps1 -Once           # apply the current Windows theme once and exit
    .\AdobeThemeSync.ps1 -Once -Mode Dark  # force a mode once (for testing)

  How each app is handled:
    Photoshop   - switches live (Action Manager, interfacePrefs.kuiBrightnessLevel)
    InDesign    - switches live (app.generalPreferences.uiBrightnessPreference)
    Illustrator - no live switch is possible from scripting; the preference is
                  set in memory AND written to "Adobe Illustrator Cloud Prefs",
                  so it shows the right theme the next time Illustrator starts.
#>
param(
    [switch]$Once,
    [ValidateSet('Dark', 'Light')][string]$Mode
)

# ---------------------------------------------------------------- config ----
# Photoshop: kPanelBrightnessDarkGray (darkest) | kPanelBrightnessMediumGray |
#            kPanelBrightnessLightGray | kPanelBrightnessOriginal (lightest)
# InDesign / Illustrator: 0.0 = Dark ... 1.0 = Light (values between = medium shades)
$Themes = @{
    Dark  = @{ Photoshop = 'kPanelBrightnessDarkGray'; InDesign = 0.0; Illustrator = 0.0 }
    Light = @{ Photoshop = 'kPanelBrightnessOriginal'; InDesign = 1.0; Illustrator = 1.0 }
}
$AppCheckSeconds = 5     # how often to look for newly launched apps (theme changes are instant, event-driven)
$JobTimeoutSec  = 120    # give up on an app that does not answer (e.g. a modal dialog is open)
$StartupDelay   = 8      # seconds to wait after an app's window appears before talking to it
# ---------------------------------------------------------------------------

$ErrorActionPreference = 'Stop'
$Inv     = [Globalization.CultureInfo]::InvariantCulture
$DataDir = Join-Path $env:LOCALAPPDATA 'AdobeThemeSync'
$LogFile = Join-Path $DataDir 'log.txt'
New-Item -ItemType Directory -Force $DataDir | Out-Null

function Write-Log([string]$msg) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg
    try {
        if ((Test-Path $LogFile) -and (Get-Item $LogFile).Length -gt 512KB) {
            Move-Item $LogFile "$LogFile.old" -Force
        }
        Add-Content -Path $LogFile -Value $line -Encoding UTF8
    } catch {}
    if ($Once) { Write-Host $line }
}

# Sleeps with zero CPU until the theme registry key changes (or a timeout passes).
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;
public sealed class ThemeKeyWatcher {
    [DllImport("advapi32.dll")]
    static extern int RegNotifyChangeKeyValue(IntPtr hKey, bool subtree, int filter, IntPtr hEvent, bool async);
    readonly RegistryKey key;
    readonly AutoResetEvent ev = new AutoResetEvent(false);
    public ThemeKeyWatcher() {
        key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", false);
        Arm();
    }
    void Arm() {
        // REG_NOTIFY_CHANGE_LAST_SET = 4
        RegNotifyChangeKeyValue(key.Handle.DangerousGetHandle(), false, 4, ev.SafeWaitHandle.DangerousGetHandle(), true);
    }
    public bool Wait(int ms) { bool changed = ev.WaitOne(ms); if (changed) Arm(); return changed; }
    public int AppsUseLightTheme { get { object v = key.GetValue("AppsUseLightTheme"); return v == null ? 1 : (int)v; } }
}
'@
$ThemeKey = New-Object ThemeKeyWatcher

function Get-WindowsMode {
    if ($Mode) { return $Mode }
    if ($ThemeKey.AppsUseLightTheme -eq 0) { 'Dark' } else { 'Light' }
}

$Apps = @(
    @{ Name = 'Photoshop';   Process = 'Photoshop';   ProgId = 'Photoshop.Application' }
    @{ Name = 'InDesign';    Process = 'InDesign';    ProgId = 'InDesign.Application' }
    @{ Name = 'Illustrator'; Process = 'Illustrator'; ProgId = 'Illustrator.Application' }
)

function Get-AppScript([string]$app, $value) {
    switch ($app) {
        'Photoshop' {
@"
var r = new ActionReference();
r.putProperty(charIDToTypeID('Prpr'), stringIDToTypeID('interfacePrefs'));
r.putEnumerated(charIDToTypeID('capp'), charIDToTypeID('Ordn'), charIDToTypeID('Trgt'));
var cur = typeIDToStringID(executeActionGet(r).getObjectValue(stringIDToTypeID('interfacePrefs')).getEnumerationValue(stringIDToTypeID('kuiBrightnessLevel')));
if (cur == '$value') { 'ok-same'; } else {
var d = new ActionDescriptor(); d.putReference(charIDToTypeID('null'), r);
var p = new ActionDescriptor();
p.putEnumerated(stringIDToTypeID('kuiBrightnessLevel'), stringIDToTypeID('uiBrightness'), stringIDToTypeID('$value'));
d.putObject(charIDToTypeID('T   '), stringIDToTypeID('interfacePrefs'), p);
executeAction(charIDToTypeID('setd'), d, DialogModes.NO);
'ok'; }
"@
        }
        # Only touch the setting when it differs: every change makes the app redraw its whole UI.
        'InDesign'    { $v = $value.ToString($Inv); "if (Math.abs(app.generalPreferences.uiBrightnessPreference - $v) < 0.01) { 'ok-same'; } else { app.generalPreferences.uiBrightnessPreference = $v; 'ok'; }" }
        'Illustrator' { $v = $value.ToString($Inv); "if (Math.abs(app.preferences.getRealPreference('uiBrightness') - $v) < 0.01) { 'ok-same'; } else { app.preferences.setRealPreference('uiBrightness', $v); 'ok'; }" }
    }
}

# Runs in a separate process so a frozen/modal app can never hang the watcher.
$ApplyJob = {
    param($app, $progId, $processName, $js)
    # Re-check right before attaching so COM never launches an app that just closed.
    if (-not (Get-Process -Name $processName -ErrorAction SilentlyContinue)) { return 'skipped: not running' }
    $o = New-Object -ComObject $progId
    if ($app -eq 'InDesign') { [string]$o.DoScript($js, 1246973031) }   # ScriptLanguage.JAVASCRIPT
    else                     { [string]$o.DoJavaScript($js) }
}

function Set-IllustratorPrefsFile([double]$value) {
    $num  = $value.ToString('0.0###', $Inv)
    $files = Get-ChildItem "$env:APPDATA\Adobe\Adobe Illustrator * Settings\*\x64\Adobe Illustrator Cloud Prefs" -ErrorAction SilentlyContinue
    foreach ($f in $files) {
        try {
            $text = [IO.File]::ReadAllText($f.FullName)
            if ($text -match '(?m)^/uiBrightness [-0-9.]+') {
                $new = [regex]::Replace($text, '(?m)^/uiBrightness [-0-9.]+', "/uiBrightness $num")
            } else {
                $new = $text.TrimEnd() + "`n/uiBrightness $num`n"
            }
            if ($new -ne $text) {
                [IO.File]::WriteAllText($f.FullName, $new)
                Write-Log "Illustrator prefs file -> $num  ($($f.Directory.Parent.Parent.Name))"
            }
        } catch { Write-Log "Illustrator prefs file write failed: $($_.Exception.Message)" }
    }
}

# --------------------------------------------------------------- watcher ----
$mutex = New-Object Threading.Mutex($false, 'Local\AdobeThemeSync')
if (-not $Once) {
    $owned = try { $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $true }   # previous copy was killed: lock is ours now
    if (-not $owned) { exit }   # already running
}

$state = @{}   # per app: Key ("pid|mode" done), Job, Started, Fails, NextTry, Seen
foreach ($a in $Apps) { $state[$a.Name] = @{ Key = $null; Job = $null; Fails = 0; NextTry = [datetime]::MinValue; Seen = $null } }
$lastMode = $null

Write-Log "Started (mode: $(Get-WindowsMode))"

while ($true) {
    $mode = Get-WindowsMode
    if ($mode -ne $lastMode) {
        if ($lastMode) { Write-Log "Windows theme changed -> $mode" }
        Set-IllustratorPrefsFile $Themes[$mode].Illustrator
        foreach ($s in $state.Values) { $s.Fails = 0; $s.NextTry = [datetime]::MinValue }
        $lastMode = $mode
    }

    foreach ($a in $Apps) {
        $s = $state[$a.Name]

        # Finished / timed-out job?
        if ($s.Job) {
            $j = $s.Job
            if ($j.State -in 'Completed', 'Failed', 'Stopped') {
                $out = try { (Receive-Job $j -ErrorAction Stop) -join ' ' } catch { "error: $($_.Exception.Message)" }
                Remove-Job $j -Force
                $s.Job = $null
                if ($out -match '^ok') {
                    $s.Key = $s.PendingKey; $s.Fails = 0
                    if ($out -match '^ok-same') {
                        Write-Log "$($a.Name) already $($s.PendingMode) - left alone"
                    } else {
                        $note = if ($a.Name -eq 'Illustrator') { ' (shows after Illustrator restarts)' } else { '' }
                        Write-Log "$($a.Name) -> $($s.PendingMode)$note"
                    }
                } elseif ($out -match '^skipped') {
                    # app closed meanwhile; nothing to do
                } else {
                    $s.Fails++
                    $s.NextTry = (Get-Date).AddSeconds([math]::Min(300, 10 * $s.Fails))
                    Write-Log "$($a.Name) apply failed (try $($s.Fails)): $out"
                }
            } elseif (((Get-Date) - $s.Started).TotalSeconds -gt $JobTimeoutSec) {
                Stop-Job $j; Remove-Job $j -Force; $s.Job = $null
                $s.Fails++; $s.NextTry = (Get-Date).AddSeconds([math]::Min(300, 10 * $s.Fails))
                Write-Log "$($a.Name) did not respond within $JobTimeoutSec s (modal dialog open?) - will retry"
            }
            continue
        }

        $proc = [Diagnostics.Process]::GetProcessesByName($a.Process) | Select-Object -First 1
        if (-not $proc) { $s.Key = $null; $s.Seen = $null; continue }

        $key = "$($proc.Id)|$mode"
        if ($s.Key -eq $key -or (Get-Date) -lt $s.NextTry -or $s.Fails -ge 10) { continue }

        # Freshly launched app: wait until its main window exists, then a little longer.
        if ($proc.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        if (-not $s.Seen -or $s.Seen.Pid -ne $proc.Id) { $s.Seen = @{ Pid = $proc.Id; At = Get-Date } }
        $justLaunched = ((Get-Date) - $proc.StartTime).TotalSeconds -lt 120
        if ($justLaunched -and ((Get-Date) - $s.Seen.At).TotalSeconds -lt $StartupDelay) { continue }

        $value = $Themes[$mode][$a.Name]
        $js = Get-AppScript $a.Name $value
        $s.PendingKey = $key; $s.PendingMode = $mode; $s.Started = Get-Date
        $s.Job = Start-Job -ScriptBlock $ApplyJob -ArgumentList $a.Name, $a.ProgId, $a.Process, $js
    }

    if ($Once) {
        $busy = $state.Values | Where-Object { $_.Job }
        if (-not $busy) { break }
        Start-Sleep -Milliseconds 500
        continue
    }
    if ($state.Values | Where-Object { $_.Job }) {
        Start-Sleep -Milliseconds 500          # an app is being updated; check back soon
    } else {
        [void]$ThemeKey.Wait($AppCheckSeconds * 1000)   # idle: sleep until theme changes or next app check
    }
}
