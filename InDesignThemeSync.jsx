// AdobeThemeSync - InDesign startup script.
// InDesign can't be attached to safely from outside, so it follows the Windows theme itself:
// when idle (at most every 3 s) it checks a tiny file the watcher writes, and only acts when
// that file has changed. Installed into InDesign's "startup scripts" folder by Install.ps1.
#targetengine "AdobeThemeSync"

(function () {
    var stateFile = File(Folder.userData.fsName + "/AdobeThemeSync/indesign-brightness.txt");
    var lastStamp = null;

    function sync() {
        try {
            if (!stateFile.exists) { return; }
            var stamp = stateFile.modified ? stateFile.modified.getTime() : 0;
            if (stamp === lastStamp) { return; }          // nothing changed since last check
            lastStamp = stamp;
            stateFile.open("r");
            var value = parseFloat(stateFile.read());
            stateFile.close();
            if (isNaN(value)) { return; }
            if (Math.abs(app.generalPreferences.uiBrightnessPreference - value) > 0.01) {
                app.generalPreferences.uiBrightnessPreference = value;
            }
        } catch (e) { /* never interrupt the user */ }
    }

    var old = app.idleTasks.itemByName("AdobeThemeSync");
    if (old.isValid) { old.remove(); }
    var task = app.idleTasks.add({ name: "AdobeThemeSync", sleep: 3000 });
    task.addEventListener(IdleEvent.ON_IDLE, sync);
    sync();
})();
