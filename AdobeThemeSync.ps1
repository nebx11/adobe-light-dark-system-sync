<#
  AdobeThemeSync - keeps Photoshop, Illustrator and InDesign UI brightness
  in step with the Windows light/dark app mode.

  Usage:
    .\AdobeThemeSync.ps1                 # run as a background watcher
    .\AdobeThemeSync.ps1 -Once           # apply the current Windows theme once and exit
    .\AdobeThemeSync.ps1 -Once -Mode Dark  # force a mode once (for testing)

  How each app is handled:
    Photoshop   - switches live (Action Manager, interfacePrefs.kuiBrightnessLevel)
    InDesign    - switches live via its own startup script (InDesignThemeSync.jsx), which
                  reads a state file this watcher writes; nothing attaches to InDesign
    Apps are only ever attached to when already running; nothing here can start a copy of them.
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
$JobTimeoutSec  = 30     # give up on an app that does not answer (e.g. a modal dialog is open)
$StartupDelay   = 20     # seconds to wait after an app's window appears before talking to it
$MaxTries       = 3      # attempts per app before leaving it alone (until the theme changes or it restarts)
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
    const string Path = @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
    RegistryKey notifyKey;
    readonly AutoResetEvent ev = new AutoResetEvent(false);
    public ThemeKeyWatcher() { Arm(); }
    // Re-open the key every time: theme tools can replace the key, and a handle kept from
    // before that keeps showing the old value and never fires again.
    void Arm() {
        if (notifyKey != null) notifyKey.Dispose();
        notifyKey = Registry.CurrentUser.OpenSubKey(Path, false);
        if (notifyKey == null) return;
        // REG_NOTIFY_CHANGE_NAME | REG_NOTIFY_CHANGE_LAST_SET = 1 | 4
        RegNotifyChangeKeyValue(notifyKey.Handle.DangerousGetHandle(), false, 5, ev.SafeWaitHandle.DangerousGetHandle(), true);
    }
    public bool Wait(int ms) { bool changed = ev.WaitOne(ms); Arm(); return changed; }
    public int AppsUseLightTheme {
        get {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(Path, false)) {
                object v = k == null ? null : k.GetValue("AppsUseLightTheme");
                return v == null ? 1 : Convert.ToInt32(v);
            }
        }
    }
}
'@
$ThemeKey = New-Object ThemeKeyWatcher

function Get-WindowsMode {
    if ($Mode) { return $Mode }
    if ($ThemeKey.AppsUseLightTheme -eq 0) { 'Dark' } else { 'Light' }
}

$Apps = @(
    @{ Name = 'Photoshop';   Process = 'Photoshop';   ProgId = 'Photoshop.Application' }
    # InDesign isn't attached to from here: it doesn't register as a running object, so the only
    # COM route would risk launching a second copy. InDesignThemeSync.jsx (a startup script inside
    # InDesign) applies the theme from the state file written by Set-InDesignStateFile instead.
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
        'Illustrator' { $v = $value.ToString($Inv); "if (Math.abs(app.preferences.getRealPreference('uiBrightness') - $v) < 0.01) { 'ok-same'; } else { app.preferences.setRealPreference('uiBrightness', $v); 'ok'; }" }
    }
}

# Runs in a separate process so a frozen/modal app can never hang the watcher.
$ApplyJob = {
    param($app, $progId, $processName, $js)
    if (-not (Get-Process -Name $processName -ErrorAction SilentlyContinue)) { return 'skipped: not running' }
    # Attach ONLY to an instance that is already running (Running Object Table).
    # Never use New-Object/CoCreateInstance here: if attaching fails, COM would try to
    # start another copy of the app in automation mode, which stalls the one you're using.
    try { $o = [Runtime.InteropServices.Marshal]::GetActiveObject($progId) }
    catch { return "notattached: $($_.Exception.Message)" }
    [string]$o.DoJavaScript($js)
}

# InDesign picks this file up itself (see InDesignThemeSync.jsx). %APPDATA% (Roaming) is used
# because InDesign's Folder.userData points there.
function Set-InDesignStateFile([double]$value) {
    try {
        $dir = Join-Path $env:APPDATA 'AdobeThemeSync'
        New-Item -ItemType Directory -Force $dir | Out-Null
        $f = Join-Path $dir 'indesign-brightness.txt'
        $num = $value.ToString('0.0###', $Inv)
        if (-not (Test-Path $f) -or (Get-Content $f -Raw).Trim() -ne $num) {
            [IO.File]::WriteAllText($f, $num)
            Write-Log "InDesign state file -> $num"
        }
    } catch { Write-Log "InDesign state file write failed: $($_.Exception.Message)" }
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
# An admin (elevated) process can't attach to apps running as a normal user, so don't even try.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) {
    Write-Log 'Not starting: running as administrator. Start it from the Startup shortcut or sign out and back in.'
    exit
}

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
    # Not "$mode": PowerShell names ignore case, so that would overwrite the -Mode parameter and
    # freeze the watcher on the first theme it saw.
    $winMode = Get-WindowsMode
    if ($winMode -ne $lastMode) {
        if ($lastMode) { Write-Log "Windows theme changed -> $winMode" }
        Set-IllustratorPrefsFile $Themes[$winMode].Illustrator
        Set-InDesignStateFile $Themes[$winMode].InDesign
        foreach ($s in $state.Values) { $s.Fails = 0; $s.NextTry = [datetime]::MinValue }
        $lastMode = $winMode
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
                    $s.NextTry = (Get-Date).AddSeconds(20 * [math]::Pow(2, $s.Fails - 1))   # 20 s, 40 s, then give up
                    $more = if ($s.Fails -ge $MaxTries) { ' - giving up until the theme changes or the app restarts' } else { ' - will retry' }
                    Write-Log "$($a.Name) not updated (try $($s.Fails)/$MaxTries): $out$more"
                }
            } elseif (((Get-Date) - $s.Started).TotalSeconds -gt $JobTimeoutSec) {
                Stop-Job $j; Remove-Job $j -Force; $s.Job = $null
                $s.Fails++; $s.NextTry = (Get-Date).AddSeconds(20 * [math]::Pow(2, $s.Fails - 1))
                Write-Log "$($a.Name) did not respond within $JobTimeoutSec s (modal dialog open?) (try $($s.Fails)/$MaxTries)"
            }
            continue
        }

        $proc = [Diagnostics.Process]::GetProcessesByName($a.Process) | Select-Object -First 1
        if (-not $proc) { $s.Key = $null; $s.Seen = $null; continue }

        $key = "$($proc.Id)|$winMode"
        if ($s.FailPid -ne $proc.Id) { $s.Fails = 0; $s.NextTry = [datetime]::MinValue; $s.FailPid = $proc.Id }   # new app instance: fresh tries
        if ($s.Key -eq $key -or (Get-Date) -lt $s.NextTry -or $s.Fails -ge $MaxTries) { continue }

        # Freshly launched app: wait until its main window exists, then a little longer.
        if ($proc.MainWindowHandle -eq [IntPtr]::Zero) { continue }
        if (-not $s.Seen -or $s.Seen.Pid -ne $proc.Id) { $s.Seen = @{ Pid = $proc.Id; At = Get-Date } }
        $justLaunched = ((Get-Date) - $proc.StartTime).TotalSeconds -lt 120
        if ($justLaunched -and ((Get-Date) - $s.Seen.At).TotalSeconds -lt $StartupDelay) { continue }

        $value = $Themes[$winMode][$a.Name]
        $js = Get-AppScript $a.Name $value
        $s.PendingKey = $key; $s.PendingMode = $winMode; $s.Started = Get-Date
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
