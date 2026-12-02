<p align="center"><img src="assets/icon.png" width="128" alt="icon"></p>

<h1 align="center">Adobe Theme Light Dark Switcher</h1>

<p align="center">Makes Photoshop, Illustrator and InDesign follow the Windows light/dark mode automatically.</p>

---

Windows 11 can switch between light and dark mode (manually, or on a schedule with tools like Auto Dark Mode), but Adobe apps keep their own interface brightness setting. This small background script watches the Windows setting and changes the apps to match.

| App | What happens when Windows switches |
|---|---|
| **Photoshop** | Switches live |
| **InDesign** | Switches live, within about 3 seconds, through a small startup script inside InDesign. Restart InDesign once after installing so the script loads. |
| **Illustrator** | Saves the new brightness; shows it the **next time Illustrator starts**. Illustrator has no way to repaint its UI from a script. |

Apps that are closed get the right theme when they're launched. The watcher only ever connects to apps that are already open, and nothing in it can start a copy of an app.

## Install

Download or clone the repo, then in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1
```

No admin rights needed. The installer:

- copies the files to `%LOCALAPPDATA%\AdobeThemeSync`
- builds a tiny launcher (`AdobeThemeSwitcher.exe`) with the built-in .NET compiler, so it shows up by name in **Settings → Apps → Startup**
- adds `InDesignThemeSync.jsx` to InDesign's user `startup scripts` folder
- adds the launcher to your Startup folder and starts it as a normal user, even when you run the installer from an admin window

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
- **Photoshop and Illustrator:** the watcher attaches to the running app through the Running Object Table (`GetActiveObject`). It never uses `New-Object`/`CoCreateInstance`, because when attaching fails, those make Windows start another copy of the app in automation mode, which stalls the one you're using. It reads the current brightness first and only changes it if it's different.
  - Photoshop: Action Manager `set` on `interfacePrefs.kuiBrightnessLevel`
  - Illustrator: `app.preferences.setRealPreference("uiBrightness", …)`, plus the `/uiBrightness` line in `Adobe Illustrator Cloud Prefs`, so the value is right on the next launch
- **InDesign** doesn't register in the Running Object Table, so nothing attaches to it. The watcher writes the target brightness to `%APPDATA%\AdobeThemeSync\indesign-brightness.txt`. `InDesignThemeSync.jsx` runs inside InDesign as an idle task: at most every 3 seconds it checks the file's timestamp, and only reads the file when it has changed.
- Each call runs in its own background job with a 30-second timeout, so an app stuck on a modal dialog can't freeze the watcher. If an app can't be updated, the watcher tries 3 times (after 20 s and then 40 s) and then leaves it alone until the theme changes again or the app restarts.
- The watcher won't run as administrator, because an admin process can't attach to apps running as a normal user.

## Notes

- Tested on Windows 11 with Photoshop (Beta) 28.2, Illustrator (Beta) 31.1 and InDesign 2027 (22.0).
- With several versions of Photoshop or Illustrator installed, only the version Windows uses for scripting (the `Photoshop.Application` and `Illustrator.Application` COM registrations) is switched. The InDesign script is installed for every InDesign version found.
- Windows only (macOS would need an AppleScript/`osascript` version).

## Using your own icon

Save an `.ico` file as `assets\custom.ico` before running `Install.ps1`, and the launcher uses it in place of the default icon. Git ignores this file.

---

Not affiliated with or endorsed by Adobe. Photoshop, Illustrator and InDesign are trademarks of Adobe Inc.
