<p align="center"><img src="assets/icon.png" width="128" alt="icon"></p>

<h1 align="center">Adobe Theme Light Dark Switcher</h1>

<p align="center">Makes Photoshop, Illustrator and InDesign follow the Windows light/dark mode automatically.</p>

---

Windows 11 can switch between light and dark mode (manually, or on a schedule with tools like Auto Dark Mode), but Adobe apps keep their own interface brightness setting. This small background script watches the Windows setting and changes the apps to match.

| App | What happens when Windows switches |
|---|---|
| **Photoshop** | Switches live |
| **InDesign** | Switches live (the Home screen catches up a few seconds later) |
| **Illustrator** | Saves the new brightness; shows it the **next time Illustrator starts**. Illustrator has no way to repaint its UI from a script. |

Apps that are closed get the right theme when they're launched.

## Install

Download or clone the repo, then in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1
```

No admin rights needed. The installer:

- copies the files to `%LOCALAPPDATA%\AdobeThemeSync`
- builds a tiny launcher (`AdobeThemeSwitcher.exe`) with the built-in .NET compiler, so it shows up by name in **Settings → Apps → Startup**
- adds it to your Startup folder and starts it

After installing you can delete the downloaded folder.

To use a lighter Photoshop shade in dark mode, pass `-PhotoshopDark MediumGray` (or `LightGray`) to the installer:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1 -PhotoshopDark MediumGray
```

> Run the installer from a normal PowerShell or Terminal window. If you run it from inside a packaged (MSIX) app's shell, Windows may redirect `%LOCALAPPDATA%` into that app's private storage, and the watcher won't start at sign-in.

## Uninstall

```powershell
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\AdobeThemeSync\Uninstall.ps1"
```

Your apps keep whatever theme they had last.

## Choosing the shades

By default Dark = each app's darkest option and Light = the lightest. Edit the `$Themes` block at the top of `%LOCALAPPDATA%\AdobeThemeSync\AdobeThemeSync.ps1`:

```powershell
$Themes = @{
    Dark  = @{ Photoshop = 'kPanelBrightnessDarkGray'; InDesign = 0.0; Illustrator = 0.0 }
    Light = @{ Photoshop = 'kPanelBrightnessOriginal'; InDesign = 1.0; Illustrator = 1.0 }
}
```

- **Photoshop:** `kPanelBrightnessDarkGray` (darkest), `kPanelBrightnessMediumGray`, `kPanelBrightnessLightGray`, `kPanelBrightnessOriginal` (lightest)
- **InDesign / Illustrator:** `0.0` (dark) to `1.0` (light). Values in between give the medium shades.

Then sign out and back in, or re-run `Install.ps1`.

## Testing without changing Windows

```powershell
.\AdobeThemeSync.ps1 -Once -Mode Dark    # force dark once
.\AdobeThemeSync.ps1 -Once               # apply the current Windows mode once
```

The log is at `%LOCALAPPDATA%\AdobeThemeSync\log.txt`.

## How it works

- It waits on `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme` with `RegNotifyChangeKeyValue`, so a theme change is picked up straight away without polling. Every 5 seconds it also checks for newly launched apps. Idle cost is about 0.02% CPU.
- Running apps get a short script through their COM scripting interface:
  - Photoshop: Action Manager `set` on `interfacePrefs.kuiBrightnessLevel`
  - InDesign: `app.generalPreferences.uiBrightnessPreference`
  - Illustrator: `app.preferences.setRealPreference("uiBrightness", …)`, plus the `/uiBrightness` line in `Adobe Illustrator Cloud Prefs`, so the value is right on the next launch
- Each call runs in its own background job with a timeout, so an app stuck on a modal dialog can't freeze the watcher. It retries later.

## Notes

- Tested on Windows 11 with Photoshop (Beta) 28.2, Illustrator (Beta) 31.1 and InDesign 2027 (22.0).
- With several versions of one app installed, only the version Windows uses for scripting (the `Photoshop.Application`, `Illustrator.Application` and `InDesign.Application` COM registrations) is switched.
- Windows only (macOS would need an AppleScript/`osascript` version).

## Using your own icon

Save an `.ico` file as `assets\custom.ico` before running `Install.ps1`, and the launcher uses it in place of the default icon. Git ignores this file.

---

Not affiliated with or endorsed by Adobe. Photoshop, Illustrator and InDesign are trademarks of Adobe Inc.
