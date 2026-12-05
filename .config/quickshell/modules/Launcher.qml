import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import "Ansi.js" as Ansi
import "Calculator.js" as Calculator
import "FzfMatch.js" as FzfMatch
import "Locations.js" as Locations
import "MediaInfo.js" as MediaInfo
import "WebSearch.js" as WebSearch
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets

PanelWindow {
    id: root

    visible: false
    color: "transparent"
    screen: Env.targetScreen()

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    // Ignore the bar's exclusive zone so the surface and its screencopy cover
    // the full screen; otherwise the capture letterboxes.
    exclusionMode: ExclusionMode.Ignore

    // Exclusive keyboard focus, like rofi. PopupWindow's grabFocus dismisses
    // almost immediately on Hyprland (see Calendar.qml).
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    readonly property int pillWidth: 460
    readonly property int pillHeight: 64
    readonly property int resultsPanelWidth: 880
    readonly property int tileWidth: 220
    readonly property int tileContentMargin: 16
    readonly property int tileIconSize: 48
    readonly property int tileIconSpacing: 8
    readonly property int maxVisibleRows: 3
    readonly property int resultColumns: Math.max(1, Math.floor(root.resultsPanelWidth / root.tileWidth))
    readonly property int navCount: root.fileMode ? root.fileResults.length : root.filtered.length
    readonly property int navColumns: root.fileMode ? 1 : root.resultColumns
    readonly property int inputFontSize: Theme.fontSize + 8
    readonly property int resultFontSize: Theme.fontSize + 4
    readonly property int focusedDescFontSize: Theme.fontSize + 1
    // Fixed 2-line height so short names don't misalign icons.
    readonly property int nameBlockHeight: Math.round(root.resultFontSize * 2.8)
    // Derived so the margin above the icon equals the one below the name.
    readonly property int tileHeight: root.tileContentMargin * 2 + root.tileIconSize + root.tileIconSpacing + root.nameBlockHeight
    // Fixed slot for the focused item's description so the grid doesn't shift.
    readonly property int focusedDescHeight: Math.round(root.focusedDescFontSize * 3.2)

    readonly property var selectedEntry: root.filtered[root.selectedIndex] ?? null
    // Set by the selected tile when its name is elided, so the description
    // line can show the full name.
    property bool selectedNameTruncated: false
    readonly property string selectedDescription: {
        if (root.fileMode)
            return root.selectedFile ? root.selectedFile.text : "";
        const e = root.selectedEntry;
        if (!e)
            return "";
        const desc = e.comment || e.genericName || "";
        return root.selectedNameTruncated ? e.name + (desc ? "\n" + desc : "") : desc;
    }

    property string query: ""
    property int selectedIndex: 0

    readonly property var apps: {
        const entries = DesktopEntries.applications.values.filter(e => !e.noDisplay);
        return entries.slice().sort((a, b) => a.name.localeCompare(b.name));
    }

    // Desktop apps plus session/toggle/capture actions (SystemActions.qml).
    readonly property var candidates: root.apps.concat(SystemActions.entries)

    // fzf-style subsequence scorer: rewards consecutive runs and word-boundary
    // starts, penalizes scattered spans. Returns -1 if needle isn't a
    // subsequence.
    function fuzzyScore(needle, haystack) {
        if (!needle)
            return 0;

        let score = 0;
        let needleIndex = 0;
        let lastMatchIndex = -1;
        let consecutiveRun = 0;

        for (let i = 0; i < haystack.length && needleIndex < needle.length; i++) {
            if (haystack[i] !== needle[needleIndex])
                continue;

            let charScore = 1;
            if (lastMatchIndex === i - 1) {
                consecutiveRun++;
                charScore += consecutiveRun * 3;
            } else {
                consecutiveRun = 0;
            }

            const prev = i > 0 ? haystack[i - 1] : "";
            if (i === 0 || prev === " " || prev === "-" || prev === "_" || prev === ".")
                charScore += 4;

            score += charScore;
            lastMatchIndex = i;
            needleIndex++;
        }

        if (needleIndex < needle.length)
            return -1;

        const span = lastMatchIndex + 1;
        score += Math.max(0, 20 - (span - needle.length));
        return score;
    }

    // Row of key-cap chips: spelled-out keys, no macOS symbols.
    component KeyCaps: Row {
        id: caps

        property var keys: []
        property int fontSize: Theme.fontSize
        spacing: 4

        Repeater {
            model: caps.keys

            Rectangle {
                id: cap

                required property string modelData
                height: capLabel.implicitHeight + 8
                width: Math.max(height, capLabel.implicitWidth + 14)
                radius: 6
                color: Theme.surface2
                border.width: 1
                border.color: Theme.surface1

                Text {
                    id: capLabel

                    anchors.centerIn: parent
                    text: cap.modelData
                    color: Theme.text
                    font.family: Theme.fontFamily
                    font.pixelSize: caps.fontSize
                    renderType: root.textRendering
                }
            }
        }
    }

    // ---- Frecency + learned search terms (ideas/app-launcher-omacast.md 1, 2) ----
    // visits: { [desktopId]: { anchor: <epoch s>, terms: [{ term, at: <epoch s> }] } }
    // Frecency ported from oma-cast core/Frecency.js: score decays with a
    // 10-day half-life, each launch adds 100. `anchor` is the moment the
    // score decays to 1, so no per-item timestamp churn.
    readonly property real frecencyLambda: Math.LN2 / 10
    readonly property int termMax: 20
    readonly property real termTtl: 17 * 86400
    property var visits: ({})

    function frecency(id, now) {
        const v = root.visits[id];
        if (!v)
            return 1;
        return Math.max(1, Math.exp(root.frecencyLambda * (v.anchor - now) / 86400));
    }

    function recordVisit(entry, rawQuery) {
        const now = Date.now() / 1000;
        const next = Object.assign({}, root.visits);
        const old = next[entry.id];
        const score = root.frecency(entry.id, now) + 100;
        const rec = {
            anchor: now + 86400 * Math.log(score) / root.frecencyLambda,
            terms: (old && old.terms ? old.terms : []).filter(t => now - t.at < root.termTtl)
        };
        const term = rawQuery.trim().toLowerCase();
        if (term && term !== (entry.name || "").toLowerCase()) {
            rec.terms = rec.terms.filter(t => t.term !== term);
            rec.terms.unshift({ term: term, at: now });
            rec.terms = rec.terms.slice(0, root.termMax);
        }
        next[entry.id] = rec;
        root.visits = next;
        root.save();
    }

    // ---- Favorites + hidden entries (omacast rows 6, 7) ----
    // favorites: ordered desktop ids, shown first in results.
    // hidden: desktop ids excluded from results (qs ipc call launcher unhideAll).
    property var favorites: []
    property var hidden: []
    // Hidden-apps mode: lists only hidden apps (even before typing) so they
    // can be restored with the same key that hides.
    property bool showHidden: false

    // ---- Search history on Up (omacast row 9) ----
    // history: most-recent-first queries that launched something.
    property var history: []
    property int historyIndex: -1

    // ---- Views (launcher-views.md): full-size keyboard-driven screens ----
    // A view is a component with `hints`, handleKey(event) and
    // closeRequested(); while one is open it receives every key.
    // The view that exists ("" = none). It lives until it is closed: it may be
    // hidden on another workspace, or covered by the search (`searching`).
    property string viewName: ""
    readonly property bool viewExists: root.viewName !== ""
    // The search is shown over a view that lives on another workspace.
    property bool searching: false
    // A view is on screen (not parked, not covered by the search).
    readonly property bool viewActive: root.viewExists && !root.searching

    function openView(name) {
        root.actionsOpen = false;
        root.webLocked = false;
        searchInput.text = "";
        root.query = "";
        // Focus-or-launch for views: the view already exists on another
        // workspace, so go there instead of starting a second one. The
        // workspace change shows it (onHomeWorkspaceIdChanged).
        if (root.viewExists && root.viewName === name && root.viewWorkspaceId >= 0 && root.homeWorkspaceId !== root.viewWorkspaceId) {
            Quickshell.execDetached(["hyprctl", "dispatch", `hl.dsp.focus({ workspace = ${root.viewWorkspaceId} })`]);
            return;
        }
        root.viewWorkspaceId = root.homeWorkspaceId;
        root.searching = false;
        root.viewName = name;
    }

    // UI scale (Ctrl +/-/0), persisted in launcher.json.
    property real zoom: 1

    // Ctrl +/-/0; returns true when the key was a zoom key.
    function zoomKey(key) {
        if (key !== Qt.Key_Plus && key !== Qt.Key_Equal && key !== Qt.Key_Minus && key !== Qt.Key_0)
            return false;
        root.setZoom(key === Qt.Key_0 ? 1 : root.zoom + (key === Qt.Key_Minus ? -0.1 : 0.1));
        return true;
    }

    // Native glyphs are rasterised once and pixelate when scaled; the
    // distance-field renderer stays sharp at any zoom.
    readonly property int textRendering: root.zoom === 1 ? Text.NativeRendering : Text.QtRendering

    function setZoom(z) {
        root.zoom = Math.max(0.6, Math.min(2, Math.round(z * 100) / 100));
        root.save();
        ToastManager.show("Launcher zoom " + Math.round(root.zoom * 100) + "%", "\uf002");
    }
    readonly property int historyMax: 20
    property bool ctrlHeld: false

    function recordHistory(q) {
        const term = q.trim();
        if (!term)
            return;
        root.history = [term].concat(root.history.filter(h => h !== term)).slice(0, root.historyMax);
    }

    // Up in an empty search (or on the first result row while browsing)
    // steps to the next older query.
    function historyStep() {
        if (root.history.length === 0)
            return;
        root.historyIndex = Math.min(root.historyIndex + 1, root.history.length - 1);
        searchInput.text = root.history[root.historyIndex];
        searchInput.cursorPosition = searchInput.text.length;
    }

    function save() {
        visitsAdapter.visits = root.visits;
        visitsAdapter.favorites = root.favorites;
        visitsAdapter.hidden = root.hidden;
        visitsAdapter.history = root.history;
        visitsAdapter.zoom = root.zoom;
        visitsFile.writeAdapter();
        chmodProc.running = true;
    }

    // Keep the highlight on the same app after the result list reorders.
    function reselect(id) {
        const i = root.filtered.findIndex(e => e.id === id);
        root.selectedIndex = i < 0 ? 0 : i;
    }

    function toggleFavorite() {
        const e = root.selectedEntry;
        if (!e)
            return;
        root.favorites = root.favorites.includes(e.id) ? root.favorites.filter(id => id !== e.id) : root.favorites.concat([e.id]);
        root.save();
        root.reselect(e.id);
    }

    // Swap the selected favorite with its neighbouring favorite in the results.
    function moveFavorite(delta) {
        const e = root.selectedEntry;
        const other = root.filtered[root.selectedIndex + delta];
        if (!e || !other)
            return;
        const a = root.favorites.indexOf(e.id);
        const b = root.favorites.indexOf(other.id);
        if (a < 0 || b < 0)
            return;
        const next = root.favorites.slice();
        next[a] = other.id;
        next[b] = e.id;
        root.favorites = next;
        root.save();
        root.reselect(e.id);
    }

    // Hides the selected app, or restores it when in hidden-apps mode.
    function toggleHidden() {
        const e = root.selectedEntry;
        if (!e)
            return;
        const idx = root.selectedIndex;
        if (root.showHidden) {
            root.hidden = root.hidden.filter(id => id !== e.id);
        } else {
            root.hidden = root.hidden.concat([e.id]);
            root.favorites = root.favorites.filter(id => id !== e.id);
        }
        root.save();
        root.selectedIndex = Math.min(idx, root.filtered.length - 1);
    }

    // State dir 0700 / file 0600 (omacast row 18). Re-run after each write.
    property var chmodProc: Process {
        command: ["sh", "-c", "chmod 700 \"$HOME/.local/state/quickshell\" && chmod 600 \"$HOME/.local/state/quickshell/launcher.json\""]
    }

    property var mkdirProc: Process {
        running: true
        command: ["mkdir", "-p", "-m", "700", Quickshell.env("HOME") + "/.local/state/quickshell"]
    }

    property var visitsFile: FileView {
        id: visitsFile
        path: Quickshell.env("HOME") + "/.local/state/quickshell/launcher.json"
        printErrors: false
        onLoaded: {
            root.visits = visitsAdapter.visits ?? ({});
            root.favorites = visitsAdapter.favorites ?? [];
            root.hidden = visitsAdapter.hidden ?? [];
            root.history = visitsAdapter.history ?? [];
            root.zoom = visitsAdapter.zoom > 0 ? visitsAdapter.zoom : 1;
        }

        JsonAdapter {
            id: visitsAdapter
            property var visits: ({})
            property var favorites: []
            property var hidden: []
            property var history: []
            property real zoom: 1
        }
    }

    // Inline calculator (omacast row 13). A clear calculation replaces the
    // app results; Enter copies the result.
    readonly property var calc: (root.showHidden || root.webLocked) ? null : Calculator.evaluate(root.query)

    function copyCalc() {
        const c = root.calc;
        if (!c)
            return;
        root.recordHistory(root.query);
        root.save();
        root.copyText(c.copy);
        ToastManager.show("Copied " + c.copy, "\uf0c5");
        root.close();
    }

    // "yt cats": a provider prefix searches that provider directly and, like
    // a calculation, replaces the app results.
    // URLs and existing paths (omacast row 15). Existence of a typed path is
    // checked asynchronously; a row appears only once it is known to exist.
    readonly property string homeDir: Quickshell.env("HOME")
    property var pathInfo: ({ path: "", kind: "" })

    readonly property var loc: {
        if (root.showHidden || root.webLocked || root.calc)
            return null;
        const q = root.query.trim();
        const u = Locations.classifyUrl(q);
        if (u)
            return u;
        if (Locations.isPathLike(q)) {
            const p = Locations.expand(q, root.homeDir);
            if (root.pathInfo.path === p && root.pathInfo.kind)
                return { kind: root.pathInfo.kind, path: p, text: Locations.display(p, root.homeDir) };
        }
        return null;
    }

    onQueryChanged: {
        if (Locations.isPathLike(root.query.trim()))
            pathTimer.restart();
    }

    Timer {
        id: pathTimer

        interval: 100
        onTriggered: {
            if (pathProc.running) {
                pathTimer.restart();
                return;
            }
            pathProc.target = Locations.expand(root.query.trim(), root.homeDir);
            pathProc.running = true;
        }
    }

    Process {
        id: pathProc

        property string target: ""

        command: ["sh", "-c", 'if [ -d "$1" ]; then echo dir; elif [ -e "$1" ]; then echo file; else echo none; fi', "sh", pathProc.target]
        stdout: StdioCollector {
            onStreamFinished: {
                const k = text.trim();
                root.pathInfo = { path: pathProc.target, kind: k === "none" ? "" : k };
            }
        }
    }

    // Qt sends a position event when a row appears under a stationary pointer.
    // The first event after opening is taken as the baseline, and only real
    // movement afterwards selects, so results don't steal the selection.
    property point lastPointer: Qt.point(-1, -1)

    function hoverSelect(item, mouse, index) {
        if (root.actionsOpen)
            return;
        const p = item.mapToItem(null, mouse.x, mouse.y);
        const baseline = root.lastPointer.x < 0;
        const moved = Math.abs(p.x - root.lastPointer.x) > 1 || Math.abs(p.y - root.lastPointer.y) > 1;
        root.lastPointer = p;
        if (!baseline && moved)
            root.selectedIndex = index;
    }

    function openLoc() {
        const l = root.loc;
        if (!l)
            return;
        root.recordHistory(root.query);
        root.save();
        if (l.kind === "url")
            Apps.openUrl(l.url);
        else
            Apps.openFile(l.path);
        root.close();
    }

    function activateInline() {
        if (root.calc)
            root.copyCalc();
        else if (root.loc)
            root.openLoc();
        else if (root.web)
            root.openSearch(root.web.provider, root.web.text);
    }

    // ---- File search (omacast row 22): "f <fzf query>" ----
    // fd lists $HOME into a tmpfs cache once per mode entry; every keystroke
    // runs `fzf --filter` over it, so ranking and query syntax match the
    // terminal. Paths are passed as argv, never built into shell text.
    readonly property var fileMatch: /^f\s(.*)$/i.exec(root.query)
    readonly property bool fileMode: root.fileMatch !== null && !root.showHidden && !root.webLocked
    readonly property string fileTerm: root.fileMode ? root.fileMatch[1].trim() : ""
    readonly property string filesPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/quickshell-launcher-files.txt"
    property var fileResults: []
    property bool fileIndexReady: false
    property real fileIndexAt: 0

    readonly property string fileMissingReason: Dependencies.why("fd") || Dependencies.why("fzf")

    readonly property var selectedFile: {
        if (!root.fileMode)
            return null;
        const rel = root.fileResults[root.selectedIndex];
        if (!rel)
            return null;
        const isDir = rel.endsWith("/");
        const clean = isDir ? rel.slice(0, -1) : rel;
        const cut = clean.lastIndexOf("/");
        const abs = clean.startsWith("/");
        return {
            kind: isDir ? "dir" : "file",
            path: abs ? clean : root.homeDir + "/" + clean,
            text: abs ? clean : "~/" + clean,
            name: clean.slice(cut + 1),
            dir: abs ? (cut > 0 ? clean.slice(0, cut) : "/") : (cut < 0 ? "~" : "~/" + clean.slice(0, cut))
        };
    }

    // Skips caches, VCS data and big app/game data that would drown results.
    // Sorted because fd's parallel output order would make ties between
    // equal-scoring results flip on every rebuild.
    // File search settings, read from launcher-config.json next to shell.qml
    // and applied live (the index is rebuilt when they change):
    //   fileRoots          extra roots besides $HOME, absolute or ~/ paths
    //                      outside $HOME (default ["/etc"]); roots inside
    //                      $HOME are ignored, $HOME is always indexed
    //   fileExcludes       replaces the default exclude list below
    //   fileExtraExcludes  added to the (default or replaced) list
    // Excludes are fd globs, relative to the searched root.
    readonly property var defaultFileExcludes: [".git", ".cfg", "node_modules", ".cache", ".npm", ".cargo", ".rustup", ".var", ".wine", "Cache*", "GPUCache", "Code Cache", "__pycache__", ".local/share/Steam*", ".local/share/pnpm", ".local/share/mise", ".local/share/icons", ".local/share/pi", ".local/share/nvim*", ".local/share/copilot", ".local/share/Trash", ".local/share/flatpak", ".config/mozilla", ".config/zen", ".config/discord"]

    // JsonAdapter lists are not real JS arrays (Array.isArray is false), so
    // normalise through JSON first.
    function strings(v) {
        if (v === null || v === undefined)
            return [];
        const a = JSON.parse(JSON.stringify(v));
        return Array.isArray(a) ? a.filter(x => typeof x === "string" && x !== "") : [];
    }

    readonly property var fileRoots: root.strings(filesCfg.fileRoots).map(r => r === "~" ? root.homeDir : (r.startsWith("~/") ? root.homeDir + r.slice(1) : r)).map(r => r.length > 1 ? r.replace(/\/+$/, "") : r).filter(r => r.startsWith("/") && r !== root.homeDir && !r.startsWith(root.homeDir + "/"))
    readonly property var fileExcludes: (filesCfg.fileExcludes !== null && filesCfg.fileExcludes !== undefined ? root.strings(filesCfg.fileExcludes) : root.defaultFileExcludes).concat(root.strings(filesCfg.fileExtraExcludes))
    readonly property var bluetoothIcons: {
        const v = filesCfg.bluetoothIcons;
        if (v === null || v === undefined)
            return {};
        const o = JSON.parse(JSON.stringify(v));
        return o && typeof o === "object" && !Array.isArray(o) ? o : {};
    }
    property bool fileIndexDirty: false

    onFileRootsChanged: root.reindexFiles()
    onFileExcludesChanged: root.reindexFiles()

    function reindexFiles() {
        root.fileIndexAt = 0;
        if (!root.fileMode)
            return;
        if (fileIndexProc.running)
            root.fileIndexDirty = true;
        else
            fileIndexProc.running = true;
    }

    property var filesCfgFile: FileView {
        path: Quickshell.shellPath("launcher-config.json")
        watchChanges: true
        printErrors: false
        onFileChanged: reload()

        JsonAdapter {
            id: filesCfg

            property var fileRoots: ["/etc"]
            property var fileExcludes: null
            property var fileExtraExcludes: []
            // Bluetooth view: device name -> theme icon name, e.g.
            // { "WH-1000XM4": "audio-headphones" }
            property var bluetoothIcons: ({})
        }
    }

    // Roots and excludes travel in the environment (newline separated), never
    // inside the script text.
    readonly property string fileIndexScript: [
        'umask 077',
        'home="$1"; out="$2"',
        'tmp="$out.$$"',
        'cd "$home" || exit 1',
        'set --',
        'while IFS= read -r e; do [ -n "$e" ] && set -- "$@" --exclude "$e"; done <<EOF',
        '$QS_EXCLUDES',
        'EOF',
        'scan() {',
        '  if [ -n "$root" ]; then "$QS_FD" --hidden --max-results 1000000 "$@" . "$root"; else "$QS_FD" --hidden --max-results 1000000 "$@" .; fi',
        '}',
        '{',
        '  root=""; scan "$@"',
        '  while IFS= read -r root; do [ -n "$root" ] && scan "$@"; done <<EOF',
        '$QS_ROOTS',
        'EOF',
        '} 2>/dev/null | LC_ALL=C sort > "$tmp"',
        'mv "$tmp" "$out"'
    ].join("\n")

    onFileModeChanged: {
        if (root.fileMode) {
            Dependencies.recheckIfMissing("fd");
            Dependencies.recheckIfMissing("fzf");
        }
        if (root.fileMode && !fileIndexProc.running && Date.now() - root.fileIndexAt > 120000)
            fileIndexProc.running = true;
        if (root.fileMode) {
            root.purgeFileVisits();
            fileTimer.restart();
        } else {
            root.fileResults = [];
        }
    }

    onFileTermChanged: fileTimer.restart()
    onFileResultsChanged: root.selectedIndex = 0

    Process {
        id: fileIndexProc

        command: ["sh", "-c", root.fileIndexScript, "sh", root.homeDir, root.filesPath]
        environment: ({
                QS_FD: Dependencies.bin("fd"),
                QS_ROOTS: root.fileRoots.join("\n"),
                QS_EXCLUDES: root.fileExcludes.join("\n")
            })
        onExited: code => {
            root.fileIndexReady = code === 0;
            root.fileIndexAt = Date.now();
            if (root.fileIndexDirty) {
                root.fileIndexDirty = false;
                root.reindexFiles();
                return;
            }
            if (root.fileMode)
                fileTimer.restart();
        }
    }

    Timer {
        id: fileTimer

        interval: 60
        onTriggered: {
            if (root.fileMode && root.fileTerm === "") {
                root.fileResults = root.frecentFiles();
                return;
            }
            if (!root.fileMode || !root.fileIndexReady) {
                if (root.fileResults.length > 0)
                    root.fileResults = [];
                return;
            }
            if (fileProc.running)
                return;
            fileProc.target = root.fileTerm;
            fileProc.running = true;
        }
    }

    Process {
        id: fileProc

        property string target: ""

        command: ["sh", "-c", 'fzf --filter "$1" --scheme=path --tiebreak=pathname,length < "$2" | head -n 200', "sh", fileProc.target, root.filesPath]
        stdout: StdioCollector {
            onStreamFinished: root.fileResults = root.rankFiles(text.split("\n").filter(l => l !== ""))
        }
        onExited: {
            if (root.fileMode && fileProc.target !== root.fileTerm)
                fileTimer.restart();
        }
    }

    // ---- File preview (omacast row 23) ----
    // First output line is the kind (#dir | #text | #image | #info), the rest
    // is the body. Nothing is executed; large files are only described.
    readonly property string previewScript: [
        'p="$1"',
        'if [ -d "$p" ]; then',
        '  echo "#dir"',
        '  { eza -1 --color=never --group-directories-first -- "$p" 2>/dev/null || ls -1 -- "$p"; } | head -n 100',
        'else',
        '  m=$(file --brief --mime-type -- "$p" 2>/dev/null)',
        '  sz=$(stat -c %s -- "$p" 2>/dev/null || echo 0)',
        '  case "$m" in',
        '    image/*) echo "#image";;',
        '    application/pdf)',
        '      d="${XDG_RUNTIME_DIR:-/tmp}"; rm -f "$d"/quickshell-preview-*.png "$d"/quickshell-preview-*.jpg; o="$d/quickshell-preview-$$"',
        '      if command -v pdftoppm >/dev/null 2>&1 && pdftoppm -png -r 90 -f 1 -l 1 -singlefile -- "$p" "$o" 2>/dev/null; then echo "#imagefile"; echo "$o.png"',
        '      else echo "#info"; file --brief -- "$p"; stat -c "Size: %s bytes" -- "$p"; fi;;',
        '    text/*|application/json|application/xml|application/javascript|inode/x-empty)',
        '      if [ "$sz" -gt 5000000 ]; then echo "#info"; file --brief -- "$p"; echo "Size: $sz bytes (too large to preview)"',
        '      else echo "#text"; { bat --color=always --theme=ansi --style=numbers --paging=never --wrap=never --line-range :300 -- "$p" 2>/dev/null || head -n 300 -- "$p"; } | head -c 60000; fi;;',
        '    audio/*|video/*|application/ogg)',
        '      if ! command -v ffprobe >/dev/null 2>&1; then echo "#info"; file --brief -- "$p"; stat -c "Size: %s bytes" -- "$p"; else',
        '        d="${XDG_RUNTIME_DIR:-/tmp}"; rm -f "$d"/quickshell-preview-*.png "$d"/quickshell-preview-*.jpg; o="$d/quickshell-preview-$$.jpg"',
        '        case "$m" in',
        '          video/*) dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 -- "$p" 2>/dev/null); dur=${dur%.*}; case "$dur" in "") dur=0;; *[!0-9]*) dur=0;; esac',
        '            ffmpeg -v error -y -ss "$((dur / 10))" -i "$p" -frames:v 1 -vf scale=640:-2 "$o" </dev/null 2>/dev/null;;',
        '          *) ffmpeg -v error -y -i "$p" -an -frames:v 1 -vf scale=640:-2 "$o" </dev/null 2>/dev/null;;',
        '        esac',
        '        echo "#media"; if [ -s "$o" ]; then echo "$o"; else echo; fi',
        '        ffprobe -v error -show_entries format=duration,bit_rate,format_long_name:format_tags=title,artist,album,date,genre,track:stream=codec_type,codec_name,width,height,sample_rate,channels,r_frame_rate -of default -- "$p" 2>/dev/null',
        '      fi;;',
        '    application/zip|application/x-tar|application/gzip|application/x-xz|application/x-bzip2|application/x-7z-compressed|application/vnd.rar|application/x-rar|application/zstd|application/x-lzma|application/java-archive|application/x-iso9660-image|application/x-cpio)',
        '      l=$({ bsdtar -tf "$p" || unzip -Z1 "$p" || 7z l -ba "$p"; } 2>/dev/null | head -n 201)',
        '      if [ -n "$l" ]; then echo "#archive"; file --brief -- "$p"; echo; printf "%s\\n" "$l" | head -n 200; [ "$(printf "%s\\n" "$l" | wc -l)" -gt 200 ] && echo "…"',
        '      else echo "#info"; file --brief -- "$p"; stat -c "Size: %s bytes" -- "$p"; fi;;',
        '    *) echo "#info"; file --brief -- "$p"; stat -c "Size: %s bytes" -- "$p"; stat -c "Modified: %y" -- "$p";;',
        '  esac',
        'fi'
    ].join("\n")

    readonly property string selectedFilePath: root.selectedFile ? root.selectedFile.path : ""
    property string previewKind: ""
    property string previewBody: ""
    property string previewImage: ""
    property string previewShown: ""

    onSelectedFilePathChanged: {
        root.previewKind = "";
        previewTimer.restart();
    }

    Timer {
        id: previewTimer

        interval: 120
        onTriggered: {
            if (root.selectedFilePath === "")
                return;
            if (previewProc.running) {
                previewTimer.restart();
                return;
            }
            previewProc.target = root.selectedFilePath;
            previewProc.running = true;
        }
    }

    Process {
        id: previewProc

        property string target: ""

        command: ["sh", "-c", root.previewScript, "sh", previewProc.target]
        stdout: StdioCollector {
            onStreamFinished: {
                const nl = text.indexOf("\n");
                const kind = nl < 0 ? text.trim() : text.slice(0, nl).trim();
                const body = nl < 0 ? "" : text.slice(nl + 1);
                root.previewShown = previewProc.target;
                root.previewKind = kind.slice(1);
                if (kind === "#media") {
                    const n2 = body.indexOf("\n");
                    root.previewImage = n2 < 0 ? "" : body.slice(0, n2).trim();
                    root.previewBody = MediaInfo.format(n2 < 0 ? "" : body.slice(n2 + 1));
                } else {
                    root.previewImage = "";
                    root.previewBody = kind === "#text" ? Ansi.toHtml(body) : body;
                }
            }
        }
        onExited: {
            if (previewProc.target !== root.selectedFilePath)
                previewTimer.restart();
        }
    }

    readonly property bool fileSearching: fileProc.running || fileTimer.running || fileIndexProc.running

    // Key of a file in the frecency store: its path relative to $HOME (or
    // absolute outside it), with a trailing slash for folders like the index.
    function fileKey(l) {
        const h = root.homeDir + "/";
        const rel = l.path.startsWith(h) ? l.path.slice(h.length) : l.path;
        return "file:" + rel + (l.kind === "dir" ? "/" : "");
    }

    // fzf order, moved up by frecency: one recent open is worth ~80 places.
    function rankFiles(list) {
        const now = Date.now() / 1000;
        return list.map((rel, i) => ({ rel: rel, score: i - 12 * Math.log2(root.frecency("file:" + rel, now)) })).sort((a, b) => a.score - b.score).map(x => x.rel);
    }

    // What "f " shows before typing: the most frecent files and folders.
    function frecentFiles() {
        const now = Date.now() / 1000;
        return Object.keys(root.visits).filter(k => k.startsWith("file:")).map(k => ({ rel: k.slice(5), f: root.frecency(k, now) })).filter(x => x.f > 1.5).sort((a, b) => b.f - a.f).slice(0, 20).map(x => x.rel);
    }

    function scrollPreview(dir) {
        const f = previewFlick;
        f.contentY = Math.max(0, Math.min(f.contentHeight - f.height, f.contentY + dir * f.height * 0.8));
    }

    // Frecency records of files that no longer exist (or have fully decayed)
    // are dropped, at most every 10 minutes and only when "f " is entered.
    property real purgedAt: 0
    property var purgeKeys: []

    function dropVisits(keys) {
        const next = Object.assign({}, root.visits);
        for (const k of keys)
            delete next[k];
        root.visits = next;
        root.save();
    }

    function purgeFileVisits() {
        if (purgeProc.running || Date.now() - root.purgedAt < 600000)
            return;
        const now = Date.now() / 1000;
        const keys = Object.keys(root.visits).filter(k => k.startsWith("file:"));
        const decayed = keys.filter(k => root.frecency(k, now) <= 1.05);
        if (decayed.length > 0)
            root.dropVisits(decayed);
        root.purgeKeys = keys.filter(k => !decayed.includes(k));
        if (root.purgeKeys.length === 0)
            return;
        root.purgedAt = Date.now();
        purgeProc.running = true;
    }

    Process {
        id: purgeProc

        command: ["sh", "-c", 'home="$1"; shift; for k in "$@"; do p="${k#file:}"; case "$p" in /*) ;; *) p="$home/$p";; esac; [ -e "${p%/}" ] || printf "%s\\n" "$k"; done', "sh", root.homeDir].concat(root.purgeKeys)
        stdout: StdioCollector {
            onStreamFinished: {
                const gone = text.split("\n").filter(l => l !== "");
                if (gone.length === 0)
                    return;
                root.dropVisits(gone);
                if (root.fileMode && root.fileTerm === "")
                    fileTimer.restart();
            }
        }
    }

    function openPath(l) {
        root.recordHistory(root.query);
        root.recordVisit({ id: root.fileKey(l), name: l.name ?? "" }, root.fileMode ? root.fileTerm : "");
        Apps.openFile(l.path);
        root.close();
    }

    function openFileAt(i) {
        const keep = root.selectedIndex;
        root.selectedIndex = i;
        const f = root.selectedFile;
        if (f)
            root.openPath(f);
        else
            root.selectedIndex = keep;
    }

    // Shared by URL/path rows and file results.
    function pathActions(l) {
        const list = [{ title: l.kind === "url" ? "Open in browser" : (l.kind === "dir" ? "Open folder" : "Open file"), keys: ["\u21b5"], run: () => l.kind === "url" ? root.openLoc() : root.openPath(l) }];
        if (l.kind !== "url") {
            const dir = l.kind === "dir" ? l.path : (l.path.replace(/\/[^\/]*$/, "") || "/");
            const act = (title, fn) => list.push({ title: title, keys: [], run: () => {
                fn();
                root.close();
            } });
            act("Open in terminal", () => Apps.openInTerminal(dir));
            if (Dependencies.has("yazi"))
                act("Open in yazi", () => Apps.openInYazi(l.path));
            if (l.kind === "file") {
                act("Open in editor", () => Apps.openInEditor(l.path));
                act("Open folder in file manager", () => Apps.openFile(dir));
            }
            act("Reveal in file manager", () => Apps.revealInFileManager(l.path));
        }
        list.push({ title: l.kind === "url" ? "Copy URL" : "Copy path", keys: [], run: () => {
            root.copyText(l.kind === "url" ? l.url : l.path);
            root.close();
        } });
        return list;
    }

    // While the provider list is open the typed text is a web search term:
    // editing it must not switch to app results or the calculator.
    property bool webLocked: false
    property var lockedProvider: null

    readonly property var webPrefix: (root.showHidden || root.calc || root.webLocked) ? null : WebSearch.parsePrefix(root.query.trim())

    // Web search row: a prefix query, or the default provider when nothing
    // else matched.
    readonly property var web: {
        const q = root.query.trim();
        if (root.webLocked)
            return { provider: root.lockedProvider, text: q, fallback: true };
        if (!q || root.showHidden || root.calc || root.loc || root.fileMode)
            return null;
        if (root.webPrefix)
            return root.webPrefix;
        if (Locations.isPathLike(q))
            return null;
        return root.filtered.length === 0 ? { provider: WebSearch.defaultProvider(), text: q, fallback: true } : null;
    }

    // What the row under the pill shows: calculation or web search.
    readonly property var inlineRow: {
        if (root.fileMode && root.fileResults.length === 0)
            return {
                title: "Files in ~",
                text: root.fileMissingReason !== "" ? root.fileMissingReason : (root.fileTerm === "" ? "Type to search" : (root.fileSearching ? "Searching\u2026" : "No matches")),
                hint: ""
            };
        if (root.calc)
            return { title: root.calc.expr, text: "= " + root.calc.text, hint: "copy" };
        if (root.loc)
            return {
                title: root.loc.kind === "url" ? "Open in browser" : (root.loc.kind === "dir" ? "Open folder" : "Open file"),
                text: root.loc.text,
                hint: "open"
            };
        if (root.web)
            return {
                title: root.web.fallback ? root.web.provider.name + "  \u00b7  Ctrl+K for others" : "Search " + root.web.provider.name,
                text: root.web.text,
                hint: "search"
            };
        return null;
    }

    function openSearch(provider, text) {
        if (!text.trim())
            return;
        root.recordHistory(root.query);
        root.save();
        Apps.openUrl(WebSearch.url(provider, text));
        root.close();
    }

    readonly property var filtered: {
        const q = root.query.trim().toLowerCase();
        if ((!q && !root.showHidden) || root.calc || root.loc || root.webPrefix || root.webLocked || root.fileMode)
            return [];

        const now = Date.now() / 1000;
        const scored = [];
        for (const e of root.candidates) {
            if (root.hidden.includes(e.id) !== root.showHidden)
                continue;
            const name = (e.name || "").toLowerCase();
            const generic = (e.genericName || "").toLowerCase();
            const comment = (e.comment || "").toLowerCase();
            const keywords = (e.keywords || []).join(" ").toLowerCase();

            // Terms that previously launched this app act like an exact/prefix hit.
            let learned = -1;
            const vrec = root.visits[e.id];
            if (vrec && vrec.terms) {
                for (const t of vrec.terms) {
                    if (now - t.at >= root.termTtl)
                        continue;
                    if (t.term === q) {
                        learned = 1100;
                        break;
                    }
                    if (t.term.startsWith(q))
                        learned = Math.max(learned, 850);
                }
            }

            let score = -1;
            if (learned >= 0)
                score = learned;
            else if (name === q)
                score = 1000;
            else if (name.startsWith(q))
                score = 800;
            else if (name.includes(q))
                score = 500;
            else if (generic.includes(q) || keywords.includes(q))
                score = 300;
            else if (comment.includes(q))
                score = 100;
            else {
                const fuzzy = root.fuzzyScore(q, name);
                if (fuzzy >= 0)
                    score = 50 + Math.min(fuzzy, 40);
            }

            if (score >= 0) {
                // Frecency: small additive bonus (<= 40) plus an exact tie-breaker below.
                const f = root.frecency(e.id, now);
                score += Math.min(40, 8 * Math.log2(f));
                scored.push({ entry: e, score: score, frec: f });
            }
        }
        // Pins only outrank other results for real name matches (score >= 500);
        // a weak fuzzy hit on a pinned app must not beat a better match.
        const favRank = x => {
            const i = x.score >= 500 ? root.favorites.indexOf(x.entry.id) : -1;
            return i < 0 ? Infinity : i;
        };
        scored.sort((a, b) => (favRank(a) - favRank(b)) || b.score - a.score || b.frec - a.frec || a.entry.name.localeCompare(b.entry.name));
        return scored.map(s => s.entry);
    }

    // The launcher opens on the monitor that has the focus (the bar's monitor when that is unknown), `preferMain`
    // forces the bar's monitor. It never moves while it is on screen or while a view exists: the view (also one
    // parked on another workspace) belongs to its monitor and its workspace. A window cannot change screen
    // smoothly while it is visible either (Capture.qml does the same).
    function retarget(preferMain) {
        if (root.visible || root.viewExists)
            return;
        const name = preferMain ? "" : Hyprland.focusedMonitor?.name;
        const match = name ? Quickshell.screens.find(s => s.name === name) : null;
        root.screen = match ?? Env.targetScreen();
    }

    function open(preferMain) {
        root.retarget(preferMain === true);
        root.query = "";
        // searchInput.text isn't bound to root.query, so clear it separately or a
        // stale query lingers on reopen.
        searchInput.text = "";
        root.selectedIndex = 0;
        root.showHidden = false;
        // A view parked on another workspace survives: the search is shown
        // over it. Otherwise the launcher starts clean.
        if (root.viewExists && root.viewWorkspaceId >= 0 && root.homeWorkspaceId !== root.viewWorkspaceId) {
            root.searching = true;
        } else {
            root.viewName = "";
            root.searching = false;
        }
        root.actionsOpen = false;
        root.webLocked = false;
        root.lastPointer = Qt.point(-1, -1);
        root.historyIndex = -1;
        root.ctrlHeld = false;
        // lastIpcObject is empty until refreshed; needed for window matching.
        Hyprland.refreshToplevels();
        root.visible = true;
    }

    // A ringing timer / alarm always shows on the bar's monitor, wherever the focus is.
    function showClock() {
        if (root.visible && root.viewActive && root.viewName === "clock")
            return;
        root.open(true);
        root.openView("clock");
    }

    function close() {
        if (root.searching) {
            // Only the search goes away; the view stays alive, parked.
            // Clear the query too, or its results would draw over the view
            // when it comes back.
            root.query = "";
            searchInput.text = "";
            root.searching = false;
            root.visible = false;
            return;
        }
        // Closing a view (or the plain search) ends it, so its background
        // work (collectors, visualizer) stops too.
        root.viewName = "";
        root.viewWorkspaceId = -1;
        root.visible = false;
    }

    // ---- A view stays on the workspace it was opened on ----
    // Switching this monitor to another workspace hides the launcher (no
    // input, no focus, nothing in the way) and keeps the view alive; switching
    // back shows it again as it was. PopupManager does not close the launcher
    // on a workspace switch while a view is open (persistsAcrossWorkspaces).
    readonly property var homeMonitor: Hyprland.monitorFor(root.screen)
    readonly property int homeWorkspaceId: root.homeMonitor && root.homeMonitor.activeWorkspace ? root.homeMonitor.activeWorkspace.id : -1
    property int viewWorkspaceId: -1
    readonly property bool persistsAcrossWorkspaces: root.viewActive

    onHomeWorkspaceIdChanged: {
        if (!root.viewExists || root.viewWorkspaceId < 0 || root.homeWorkspaceId < 0)
            return;
        if (root.homeWorkspaceId !== root.viewWorkspaceId) {
            // away: park the view (a search over it is closed by PopupManager)
            if (root.visible && !root.searching)
                root.visible = false;
        } else if (!root.visible || root.searching) {
            // back (or sent here by "focus view"): show it again
            root.searching = false;
            // a modifier released while hidden would stay "held"
            root.ctrlHeld = false;
            root.visible = true;
        }
    }

    PopupBehavior {
        name: "launcher"
        popup: root
        focusGrab: false
        openFn: () => root.open()
    }

    function toggle() {
        if (root.visible)
            root.close();
        else
            root.open();
    }

    IpcHandler {
        target: "launcher"

        function toggle(): void {
            root.toggle();
        }

        // Open the launcher straight into a view, e.g. `view calendar`.
        function view(name: string): void {
            // already on screen: nothing to do (do not restart it)
            if (root.visible && root.viewActive && root.viewName === name)
                return;
            root.open();
            root.openView(name);
        }

        // Effective file search settings, for checking launcher-config.json.
        function filesConfig(): string {
            return JSON.stringify({ fileRoots: root.fileRoots, fileExcludes: root.fileExcludes });
        }

        function unhideAll(): void {
            root.hidden = [];
            root.save();
        }
    }

    // DesktopEntry.execute() ignores runInTerminal, so wrap Terminal=true apps
    // in $TERMINAL (differs per machine).
    // Window classes this entry may map to (lowercase): startupClass, desktop
    // id, and the Exec binary name. Windows rarely expose the desktop id.
    function entryClasses(entry) {
        const set = new Set();
        if (entry.startupClass)
            set.add(entry.startupClass.toLowerCase());
        if (entry.id)
            set.add(entry.id.replace(/\.desktop$/, "").toLowerCase());
        const exe = (entry.command && entry.command.length) ? entry.command[0].split("/").pop().toLowerCase() : "";
        if (exe)
            set.add(exe);
        return set;
    }

    // Address of the most recently focused open window of this app, or "".
    function findWindow(entry) {
        if (entry.system)
            return "";
        const classes = root.entryClasses(entry);
        let best = null;
        for (const t of Hyprland.toplevels.values) {
            const o = t.lastIpcObject;
            if (!o || !o.address || !o.mapped)
                continue;
            const cls = (o.class || "").toLowerCase();
            const init = (o.initialClass || "").toLowerCase();
            if (!classes.has(cls) && !classes.has(init))
                continue;
            if (!best || (o.focusHistoryID ?? 1e9) < (best.focusHistoryID ?? 1e9))
                best = o;
        }
        return best ? best.address : "";
    }

    // Enter focuses an already-open window of the app; Shift+Enter (or
    // forceNew) always starts a new instance.
    function launch(index, forceNew) {
        const entry = root.filtered[index];
        if (!entry)
            return;
        root.recordHistory(root.query);
        root.recordVisit(entry, root.query);
        const addr = forceNew ? "" : root.findWindow(entry);
        if (addr) {
            Quickshell.execDetached(["hyprctl", "dispatch", `hl.dsp.focus({ window = "address:${addr}" })`]);
            root.close();
            return;
        }
        if (entry.view) {
            root.openView(entry.view);
            return;
        }
        if (entry.system) {
            entry.execute();
            root.close();
            return;
        }
        if (entry.runInTerminal) {
            Apps.runInTerminal(entry.command);
        } else {
            entry.execute();
        }
        root.close();
    }

    onVisibleChanged: {
        if (root.visible)
            Qt.callLater(() => searchInput.forceActiveFocus());
    }

    onFilteredChanged: root.selectedIndex = 0

    // Hyprland's layer_rule blur doesn't render on this Lua-config engine.
    // Fake it with a one-shot screencopy + MultiEffect, a snapshot taken when
    // the launcher opens.
    Item {
        id: blurredBackground

        anchors.fill: parent

        layer.enabled: true
        layer.effect: MultiEffect {
            autoPaddingEnabled: false
            blurEnabled: true
            blur: 1
            blurMax: 64
            blurMultiplier: 1
        }

        Loader {
            anchors.fill: parent
            active: root.visible
            sourceComponent: ScreencopyView {
                captureSource: root.screen
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        onClicked: root.close()
    }

    // The launcher sits on one screen, so give every other screen a blur-only
    // window to dim the whole desktop.
    Variants {
        model: Quickshell.screens.filter(s => s !== root.screen)

        PanelWindow {
            id: backdrop

            required property var modelData

            screen: modelData
            visible: root.visible
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore

            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            Item {
                anchors.fill: parent

                layer.enabled: true
                layer.effect: MultiEffect {
                    autoPaddingEnabled: false
                    blurEnabled: true
                    blur: 1
                    blurMax: 64
                    blurMultiplier: 1
                }

                Loader {
                    anchors.fill: parent
                    active: backdrop.visible
                    sourceComponent: ScreencopyView {
                        captureSource: backdrop.screen
                    }
                }
            }

            MouseArea {
                anchors.fill: parent
                onClicked: root.close()
            }
        }
    }

    // ---- Action panel on Ctrl+K (omacast row 10) ----
    property bool actionsOpen: false
    property int actionIndex: 0

    function copyText(text) {
        // Via stdin, not argv-built shell text.
        Quickshell.execDetached(["sh", "-c", "printf %s \"$1\" | wl-copy", "sh", text]);
    }

    readonly property var actions: {
        if (root.web) {
            // Captured now: the panel closes (and web may change) before run().
            const text = root.web.text;
            return WebSearch.ordered(root.web.provider.id).map(p => ({
                title: p.name,
                keys: [p.prefix],
                run: () => root.openSearch(p, text)
            }));
        }
        if (root.fileMode)
            return root.selectedFile ? root.pathActions(root.selectedFile) : [];
        if (root.loc)
            return root.pathActions(root.loc);
        const e = root.selectedEntry;
        if (!e)
            return [];
        const hasWindow = !!root.findWindow(e);
        const idx = root.selectedIndex;
        const list = [];
        list.push({ title: hasWindow ? "Focus window" : (e.system ? "Run" : "Open"), keys: ["\u21b5"], run: () => root.launch(idx, false) });
        if (hasWindow)
            list.push({ title: "New window", keys: ["Shift", "\u21b5"], run: () => root.launch(idx, true) });
        for (const a of (e.actions || [])) {
            list.push({ title: a.name, keys: [], run: () => {
                root.recordVisit(e, root.query);
                a.execute();
                root.close();
            } });
        }
        if (!e.runInTerminal && e.command && e.command.length)
            list.push({ title: "Run in terminal", keys: [], run: () => {
                root.recordVisit(e, root.query);
                Apps.runInTerminal(e.command);
                root.close();
            } });
        if (e.command && e.command.length)
            list.push({ title: "Copy command", keys: [], run: () => {
                root.copyText(e.command.join(" "));
                root.close();
            } });
        if (!root.showHidden)
            list.push({ title: root.favorites.includes(e.id) ? "Unpin" : "Pin", keys: ["Ctrl", "Shift", "F"], run: () => root.toggleFavorite() });
        list.push({ title: root.showHidden ? "Restore" : "Hide", keys: ["Alt", "Shift", "D"], run: () => root.toggleHidden() });
        list.push({ title: root.showHidden ? "Back to apps" : "Show hidden apps", keys: ["Alt", "Shift", "H"], run: () => {
            root.showHidden = !root.showHidden;
            root.selectedIndex = 0;
        } });
        return list;
    }

    function openActions() {
        if (!root.selectedEntry && !root.web && !root.loc && !root.selectedFile)
            return;
        root.actionIndex = 0;
        root.lockedProvider = root.web ? root.web.provider : null;
        root.webLocked = !!root.web;
        root.actionsOpen = true;
    }

    onActionsOpenChanged: {
        if (!root.actionsOpen)
            root.webLocked = false;
    }

    function runAction(i) {
        const a = root.actions[i];
        root.actionsOpen = false;
        if (a)
            a.run();
    }

    // Context-sensitive key hints under the results (omacast row 21): rows of
    // { keys: [...], text } rendered as key-cap chips.
    readonly property int hintFontSize: Theme.fontSize + 2
    readonly property var keyHints: {
        if (root.viewActive)
            return viewLoader.item ? viewLoader.item.hints : [];
        if (root.fileMode)
            return root.fileResults.length > 0 ? [[{ keys: ["\u21b5"], text: "open" }, { keys: ["PgUp", "PgDn"], text: "scroll" }, { keys: ["Ctrl", "K"], text: "actions" }]] : [];
        const e = root.selectedEntry;
        if (!e)
            return [];
        // Same three slots in the same order for every entry (the row is
        // centered, so a different width would shift it on every selection
        // change): the Enter label reserves the room of "focus window" and
        // the "new window" hint stays as an invisible placeholder.
        const running = !!root.findWindow(e);
        // a view that already lives on another workspace: Enter goes there
        const viewAway = !!e.view && root.viewExists && root.viewName === e.view && root.homeWorkspaceId !== root.viewWorkspaceId;
        return [[
                { keys: ["\u21b5"], text: viewAway ? "go to view" : (running ? "focus window" : (e.system ? "run" : "open")), slot: "focus window" },
                { keys: ["Ctrl", "K"], text: "actions" },
                { keys: ["Shift", "\u21b5"], text: "new window", ghost: !running }
            ]];
    }

    Component {
        id: calendarView

        LauncherCalendarView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: notificationsView

        LauncherNotificationsView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: systemView

        LauncherSystemView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: clipboardView

        LauncherClipboardView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: networkView

        LauncherNetworkView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: aiUsageView

        LauncherAiUsageView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: clockView

        LauncherClockView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    // A timer or alarm that rings opens the Clock view (also over another view), and a click on the
    // bar's countdown asks for it too. The service itself runs without this window.
    Connections {
        target: ClockService

        function onRingStarted() {
            root.showClock();
        }
        function onOpenRequested() {
            root.showClock();
        }
    }

    Component {
        id: gentooView

        LauncherGentooView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: keybindsView

        LauncherKeybindsView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: bluetoothView

        LauncherBluetoothView {
            textRender: root.textRendering
            iconOverrides: root.bluetoothIcons
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: audioView

        LauncherAudioView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: mediaView

        LauncherMediaView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    Component {
        id: weatherView

        LauncherWeatherView {
            textRender: root.textRendering
            onCloseRequested: root.close()
            onLeaveRequested: root.close()
        }
    }

    // Everything except the blurred backdrop is scaled around the screen
    // centre (Ctrl +/-/0), so the launcher stays readable on small screens.
    Item {
        id: content

        anchors.fill: parent
        transform: Scale {
            origin.x: content.width / 2
            origin.y: content.height / 2
            xScale: root.zoom
            yScale: root.zoom
        }

        // Container of the open view (launcher-views.md).
        Rectangle {
            id: viewBox

            visible: root.viewActive
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -30
            // A view may ask for more room (preferredWidth / preferredHeight);
            // the default is the compact size of the calendar and weather views.
            // Never larger than the screen allows (the hints sit below the box).
            width: Math.min(viewLoader.item?.preferredWidth ?? 1360, content.width - 80)
            height: Math.min(viewLoader.item?.preferredHeight ?? 780, content.height - 220)
            radius: Theme.radius
            color: Theme.surface1
            border.width: 1
            border.color: Theme.surface2

            MouseArea {
                anchors.fill: parent
            }

            Loader {
                id: viewLoader

                anchors.fill: parent
                anchors.margins: 22
                active: root.viewExists
                sourceComponent: ({ calendar: calendarView, notifications: notificationsView, weather: weatherView, media: mediaView, audio: audioView, bluetooth: bluetoothView, keybindings: keybindsView, clock: clockView, aiusage: aiUsageView, network: networkView, clipboard: clipboardView, system: systemView, gentoo: gentooView })[root.viewName] ?? null
            }
        }

        Rectangle {
            id: pill

            // Kept (not hidden) so the search input keeps keyboard focus.
            opacity: root.viewActive ? 0 : 1
            anchors.horizontalCenter: parent.horizontalCenter
            y: parent.height * 0.32 - height / 2
            width: root.pillWidth
            height: root.pillHeight
            radius: root.pillHeight / 2.5
            color: Theme.surface1
            border.width: 1
            border.color: Theme.surface2

            // Swallow clicks so they don't reach the dismiss MouseArea behind.
            MouseArea {
                anchors.fill: parent
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 20
                anchors.rightMargin: 20
                spacing: 14

                Text {
                    Layout.alignment: Qt.AlignVCenter
                    verticalAlignment: Text.AlignVCenter
                    text: "\uf002"
                    color: Theme.subtext1
                    font.family: Theme.fontFamily
                    font.pixelSize: root.inputFontSize
                    renderType: root.textRendering
                }

                TextInput {
                    id: searchInput

                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    verticalAlignment: Text.AlignVCenter
                    color: Theme.text
                    font.family: Theme.fontFamily
                    font.pixelSize: root.inputFontSize
                    renderType: root.textRendering
                    clip: true

                    onTextChanged: {
                        root.query = text;
                        if (root.historyIndex >= 0 && text !== root.history[root.historyIndex])
                            root.historyIndex = -1;
                    }

                    // All keys are handled in onPressed: Qt emits the specific
                    // handlers (onUpPressed, onReturnPressed, ...) first and they
                    // would shadow the action panel and Ctrl+Alt+arrow combos.
                    Keys.onPressed: event => {
                        const ctrl = event.modifiers & Qt.ControlModifier;
                        const alt = event.modifiers & Qt.AltModifier;
                        const shift = event.modifiers & Qt.ShiftModifier;
                        if (event.key === Qt.Key_Control)
                            root.ctrlHeld = true;
                        if (root.viewActive) {
                            if (ctrl && !alt && root.zoomKey(event.key)) {
                            } else if (event.key === Qt.Key_Escape) {
                                // A view may use Esc to step back inside itself first;
                                // otherwise Esc (and q) close the launcher: it is one
                                // Hyprland shortcut away, so there is no step back to
                                // the search.
                                if (!(viewLoader.item && viewLoader.item.handleEscape && viewLoader.item.handleEscape()))
                                    root.close();
                            } else if (viewLoader.item) {
                                viewLoader.item.handleKey(event);
                            }
                            event.accepted = true;
                            return;
                        }
                        if (root.actionsOpen) {
                            if (event.key === Qt.Key_Escape || (ctrl && event.key === Qt.Key_K))
                                root.actionsOpen = false;
                            else if (event.key === Qt.Key_Down || (ctrl && event.key === Qt.Key_N))
                                root.actionIndex = Math.min(root.actionIndex + 1, root.actions.length - 1);
                            else if (event.key === Qt.Key_Up || (ctrl && event.key === Qt.Key_P))
                                root.actionIndex = Math.max(root.actionIndex - 1, 0);
                            else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
                                root.runAction(root.actionIndex);
                            else if (root.webLocked)
                                return;
                            event.accepted = true;
                            return;
                        }
                        if (ctrl && !alt && !shift && event.key === Qt.Key_K) {
                            root.openActions();
                            event.accepted = true;
                            return;
                        }
                        if (ctrl && !alt && root.zoomKey(event.key)) {
                    } else if (ctrl && !alt && !shift && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
                            if (root.fileMode)
                                root.openFileAt(event.key - Qt.Key_1);
                            else
                                root.launch(event.key - Qt.Key_1, false);
                        } else if (ctrl && !alt && !shift && event.key === Qt.Key_N) {
                            root.selectedIndex = Math.min(root.selectedIndex + 1, root.navCount - 1);
                        } else if (ctrl && !alt && !shift && event.key === Qt.Key_P) {
                            root.selectedIndex = Math.max(root.selectedIndex - 1, 0);
                        } else if (ctrl && shift && event.key === Qt.Key_F) {
                            root.toggleFavorite();
                        } else if (alt && shift && event.key === Qt.Key_D) {
                            root.toggleHidden();
                        } else if (alt && shift && event.key === Qt.Key_H) {
                            root.showHidden = !root.showHidden;
                            root.selectedIndex = 0;
                        } else if (ctrl && alt && (event.key === Qt.Key_Left || event.key === Qt.Key_Right)) {
                            root.moveFavorite(event.key === Qt.Key_Left ? -1 : 1);
                        } else if (root.fileMode && (event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp)) {
                            root.scrollPreview(event.key === Qt.Key_PageDown ? 1 : -1);
                        } else if (event.key === Qt.Key_Escape) {
                            root.close();
                        } else if (event.key === Qt.Key_Right) {
                            if (root.fileMode)
                                return;
                            root.selectedIndex = Math.min(root.selectedIndex + 1, root.navCount - 1);
                        } else if (event.key === Qt.Key_Left) {
                            if (root.fileMode)
                                return;
                            root.selectedIndex = Math.max(root.selectedIndex - 1, 0);
                        } else if (event.key === Qt.Key_Down) {
                            root.selectedIndex = Math.min(root.selectedIndex + root.navColumns, root.navCount - 1);
                        } else if (event.key === Qt.Key_Up) {
                            const browsing = root.historyIndex >= 0 && root.selectedIndex < root.navColumns;
                            if (!root.fileMode && !root.showHidden && (searchInput.text === "" || browsing))
                                root.historyStep();
                            else
                                root.selectedIndex = Math.max(root.selectedIndex - root.navColumns, 0);
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            if (root.fileMode) {
                                if (root.selectedFile)
                                    root.openPath(root.selectedFile);
                            } else if (ctrl && !root.loc && root.query.trim() !== "")
                                root.openSearch(WebSearch.defaultProvider(), root.query.trim());
                            else if (root.calc || root.loc || root.web)
                                root.activateInline();
                            else
                                root.launch(root.selectedIndex, shift !== 0);
                        } else {
                            return;
                        }
                        event.accepted = true;
                    }
                    Keys.onReleased: event => {
                        if (event.key === Qt.Key_Control)
                            root.ctrlHeld = false;
                    }
                }

                Text {
                    visible: root.showHidden
                    Layout.alignment: Qt.AlignVCenter
                    text: root.filtered.length > 0 ? "Hidden apps \u00b7 Alt+Shift+D restores" : "No hidden apps"
                    color: Theme.yellow
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSize
                    renderType: root.textRendering
                }
            }
        }

        // Reserves room under the pill for the calculator row.
        Item {
            id: belowPill

            anchors.top: pill.bottom
            anchors.horizontalCenter: parent.horizontalCenter
            width: 1
            height: root.inlineRow ? calcRow.height + 12 : 0
        }

        Rectangle {
            id: calcRow

            visible: root.inlineRow !== null
            anchors.top: pill.bottom
            anchors.topMargin: 12
            anchors.horizontalCenter: parent.horizontalCenter
            width: root.pillWidth
            height: 84
            radius: root.pillHeight / 2.5
            color: Theme.surface1
            border.width: 1
            border.color: Theme.surface2

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.activateInline()
            }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 24
                anchors.rightMargin: 20
                spacing: 14

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 2

                    Text {
                        Layout.fillWidth: true
                        text: root.inlineRow ? root.inlineRow.title : ""
                        elide: Text.ElideRight
                        color: Theme.subtext1
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSize
                        renderType: root.textRendering
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.inlineRow ? root.inlineRow.text : ""
                        elide: Text.ElideRight
                        color: Theme.text
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSize + 10
                        font.bold: true
                        renderType: root.textRendering
                    }
                }

                KeyCaps {
                    visible: !!root.inlineRow && root.inlineRow.hint !== ""
                    Layout.alignment: Qt.AlignVCenter
                    keys: ["\u21b5"]
                    fontSize: root.hintFontSize
                }

                Text {
                    visible: !!root.inlineRow && root.inlineRow.hint !== ""
                    Layout.alignment: Qt.AlignVCenter
                    text: root.inlineRow ? root.inlineRow.hint : ""
                    color: Theme.subtext1
                    font.family: Theme.fontFamily
                    font.pixelSize: root.hintFontSize
                    renderType: root.textRendering
                }
            }
        }

        Text {
            id: focusedDescription

            visible: root.selectedDescription.length > 0 && !root.actionsOpen && !root.viewActive
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: belowPill.bottom
            anchors.topMargin: 10
            width: root.resultsPanelWidth
            height: root.focusedDescHeight
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignTop
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            text: root.selectedDescription
            color: Theme.subtext1
            font.family: Theme.fontFamily
            font.italic: true
            font.pixelSize: root.focusedDescFontSize
            renderType: root.textRendering
        }

        Column {
            visible: (resultsPanel.visible || fileList.visible || root.viewActive) && !root.actionsOpen
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: root.viewActive ? viewBox.bottom : (root.fileMode ? fileList.bottom : resultsPanel.bottom)
            anchors.topMargin: 14
            spacing: 8
            opacity: 0.85

            Repeater {
                model: root.keyHints

                Row {
                    id: hintRow

                    required property var modelData
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 26

                    Repeater {
                        model: hintRow.modelData

                        Row {
                            id: hintItem

                            required property var modelData
                            spacing: 8
                            opacity: hintItem.modelData.ghost ? 0 : 1

                            KeyCaps {
                                anchors.verticalCenter: parent.verticalCenter
                                keys: hintItem.modelData.keys
                                fontSize: root.hintFontSize
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: hintItem.modelData.text
                                // A fixed width keeps the row from shifting when an icon label changes.
                                // A `slot` string reserves the room of that text.
                                width: hintItem.modelData.width !== undefined ? hintItem.modelData.width : Math.max(implicitWidth, slotMetrics.advanceWidth)
                                horizontalAlignment: hintItem.modelData.slot ? Text.AlignLeft : Text.AlignHCenter
                                color: Theme.subtext1
                                font.family: Theme.fontFamily
                                font.pixelSize: root.hintFontSize
                                renderType: root.textRendering

                                TextMetrics {
                                    id: slotMetrics

                                    text: hintItem.modelData.slot ?? ""
                                    font.family: Theme.fontFamily
                                    font.pixelSize: root.hintFontSize
                                }
                            }
                        }
                    }
                }
            }
        }

        // File search results: full-width rows (name, dimmed folder) so long
        // paths stay readable; apps keep their tiles.
        Item {
            id: fileList

            readonly property int rowHeight: 54

            visible: root.fileMode && root.fileResults.length > 0 && !root.actionsOpen
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: focusedDescription.bottom
            anchors.topMargin: 14
            width: root.pillWidth
            height: Math.max(Math.min(root.fileResults.length, 7), 5) * fileList.rowHeight
            clip: true

            MouseArea {
                anchors.fill: parent
            }

            ListView {
                id: fileView

                anchors.fill: parent
                clip: true
                model: root.fileMode ? root.fileResults : []
                currentIndex: root.selectedIndex
                highlightFollowsCurrentItem: false
                onCurrentIndexChanged: fileView.positionViewAtIndex(fileView.currentIndex, ListView.Contain)

                delegate: Rectangle {
                    id: fileRow

                    required property string modelData
                    required property int index

                    readonly property bool isDir: fileRow.modelData.endsWith("/")
                    readonly property string clean: fileRow.isDir ? fileRow.modelData.slice(0, -1) : fileRow.modelData
                    readonly property int cut: fileRow.clean.lastIndexOf("/")
                    readonly property var hl: FzfMatch.positions(root.fileTerm, fileRow.clean)
                    readonly property bool isAbs: fileRow.clean.charAt(0) === "/"

                    width: fileView.width
                    height: fileList.rowHeight
                    radius: Theme.radius / 2
                    color: fileRow.index === root.selectedIndex ? Theme.surface2 : "transparent"

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 14
                        anchors.rightMargin: 14
                        spacing: 12

                        Text {
                            Layout.preferredWidth: 22
                            horizontalAlignment: Text.AlignHCenter
                            text: fileRow.isDir ? "\uf07b" : "\uf15b"
                            color: fileRow.isDir ? Theme.blue : Theme.subtext1
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSize + 2
                            renderType: root.textRendering
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
                            spacing: 1

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.StyledText
                                text: FzfMatch.html(fileRow.clean.slice(fileRow.cut + 1), fileRow.hl, fileRow.cut + 1, Theme.yellow)
                                elide: Text.ElideMiddle
                                color: Theme.text
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSize + 2
                                font.bold: true
                                renderType: root.textRendering
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.StyledText
                                text: fileRow.isAbs ? FzfMatch.html(fileRow.cut > 0 ? fileRow.clean.slice(0, fileRow.cut) : "/", fileRow.hl, 0, Theme.yellow) : (fileRow.cut < 0 ? "~" : FzfMatch.html("~/" + fileRow.clean.slice(0, fileRow.cut), fileRow.hl, -2, Theme.yellow))
                                elide: Text.ElideLeft
                                color: Theme.subtext1
                                font.family: Theme.fontFamily
                                font.pixelSize: Theme.fontSize - 1
                                renderType: root.textRendering
                            }
                        }
                    }

                    MouseArea {
                        id: fileMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPositionChanged: mouse => root.hoverSelect(fileMouse, mouse, fileRow.index)
                        onClicked: root.openFileAt(fileRow.index)
                    }
                }
            }
        }

        // Preview of the selected file result (right of the list).
        Rectangle {
            id: previewPane

            visible: fileList.visible
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: fileList.right
            anchors.leftMargin: 40
            width: Math.min(780, root.width / 2 + root.width / (2 * root.zoom) - fileList.x - fileList.width - 40 - 24)
            height: Math.round(root.height / root.zoom * 0.6)
            radius: Theme.radius / 2
            color: Theme.surface1
            border.width: 1
            border.color: Theme.surface2
            clip: true

            readonly property bool current: root.previewShown === root.selectedFilePath

            Flickable {
                id: previewFlick

                visible: previewPane.current && (root.previewKind === "text" || root.previewKind === "dir" || root.previewKind === "info" || root.previewKind === "archive" || root.previewKind === "media")
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.top: parent.top
                anchors.margins: 10
                anchors.topMargin: mediaImage.visible ? mediaImage.height + 20 : 10
                contentWidth: width
                contentHeight: previewText.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Text {
                    id: previewText

                    width: previewFlick.width
                    textFormat: root.previewKind === "text" ? Text.RichText : Text.PlainText
                    wrapMode: root.previewKind === "dir" ? Text.NoWrap : Text.Wrap
                    text: root.previewBody
                    color: root.previewKind === "dir" ? Theme.blue : (root.previewKind === "info" ? Theme.subtext1 : Theme.text)
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSize + 2
                    renderType: root.textRendering
                }
            }

            Image {
                id: mediaImage

                visible: previewPane.current && root.previewKind === "media" && root.previewImage !== ""
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: 10
                height: Math.round(parent.height * 0.5)
                source: visible ? "file://" + root.previewImage : ""
                fillMode: Image.PreserveAspectFit
                asynchronous: true
            }

            Connections {
                target: root

                function onPreviewBodyChanged() {
                    previewFlick.contentY = 0;
                }
            }

            Image {
                visible: previewPane.current && (root.previewKind === "image" || root.previewKind === "imagefile")
                anchors.fill: parent
                anchors.margins: 8
                source: visible ? "file://" + (root.previewKind === "imagefile" ? root.previewBody.trim() : root.selectedFilePath) : ""
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                sourceSize.width: 1000
                sourceSize.height: 1000
            }
        }

        Item {
            id: resultsPanel

            visible: root.filtered.length > 0 && !root.viewActive
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: focusedDescription.bottom
            anchors.topMargin: 14
            width: root.resultsPanelWidth
            height: Math.min(grid.contentHeight, root.maxVisibleRows * root.tileHeight)
            clip: true

            MouseArea {
                anchors.fill: parent
            }

            GridView {
                id: grid

                anchors.fill: parent
                clip: true
                cellWidth: resultsPanel.width / root.resultColumns
                cellHeight: root.tileHeight
                model: root.filtered
                currentIndex: root.selectedIndex
                highlightFollowsCurrentItem: true

                onCurrentIndexChanged: grid.positionViewAtIndex(grid.currentIndex, GridView.Contain)

                delegate: Item {
                    id: delegateRoot

                    required property var modelData
                    required property int index

                    width: grid.cellWidth
                    height: grid.cellHeight

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 10
                        radius: Theme.radius / 2
                        color: delegateRoot.index === root.selectedIndex ? Theme.surface2 : "transparent"
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: root.tileContentMargin
                        spacing: root.tileIconSpacing

                        Item {
                            Layout.alignment: Qt.AlignHCenter
                            Layout.preferredWidth: root.tileIconSize
                            Layout.preferredHeight: root.tileIconSize

                            IconImage {
                                anchors.fill: parent
                                visible: !delegateRoot.modelData.glyph && !delegateRoot.modelData.image
                                source: Quickshell.iconPath(delegateRoot.modelData.icon, "image-missing")
                            }

                            // A system action may bring its own image (the Gentoo logo).
                            Image {
                                anchors.fill: parent
                                visible: !!delegateRoot.modelData.image
                                source: delegateRoot.modelData.image ?? ""
                                sourceSize: Qt.size(root.tileIconSize * 2, root.tileIconSize * 2)
                                fillMode: Image.PreserveAspectFit
                            }

                            // System actions have a Nerd Font glyph instead of an icon.
                            Text {
                                anchors.centerIn: parent
                                visible: !!delegateRoot.modelData.glyph
                                text: delegateRoot.modelData.glyph ?? ""
                                color: delegateRoot.modelData.color ?? Theme.text
                                font.family: Theme.fontFamily
                                font.pixelSize: root.tileIconSize * 0.75
                                renderType: root.textRendering
                            }
                        }

                        Text {
                            id: nameText

                            Layout.fillWidth: true
                            Layout.preferredHeight: root.nameBlockHeight
                            verticalAlignment: Text.AlignTop
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            maximumLineCount: 2
                            text: delegateRoot.modelData.name + (delegateRoot.modelData.active ? " \u2713" : "")
                            color: Theme.text
                            font.family: Theme.fontFamily
                            font.pixelSize: root.resultFontSize
                            renderType: root.textRendering
                            elide: Text.ElideRight

                            Binding {
                                target: root
                                property: "selectedNameTruncated"
                                value: nameText.truncated
                                when: delegateRoot.index === root.selectedIndex
                            }
                        }
                    }

                    Text {
                        visible: root.ctrlHeld && !root.actionsOpen && delegateRoot.index < 9
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.margins: 16
                        text: delegateRoot.index + 1
                        color: Theme.subtext1
                        font.family: Theme.fontFamily
                        font.pixelSize: Theme.fontSize
                        font.bold: true
                    }

                    Text {
                        visible: root.favorites.includes(delegateRoot.modelData.id)
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.margins: 16
                        text: "★"
                        color: Theme.yellow
                        font.pixelSize: root.resultFontSize
                    }

                    MouseArea {
                        id: tileMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPositionChanged: mouse => root.hoverSelect(tileMouse, mouse, delegateRoot.index)
                        onClicked: mouse => root.launch(delegateRoot.index, (mouse.modifiers & Qt.ShiftModifier) !== 0)
                    }
                }
            }
        }

        // Scrim: clicking outside the panel dismisses it.
        MouseArea {
            visible: root.actionsOpen
            anchors.fill: parent
            onClicked: root.actionsOpen = false
        }

        Rectangle {
            id: actionPanel

            visible: root.actionsOpen
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: pill.bottom
            anchors.topMargin: 12
            width: 440
            height: actionColumn.implicitHeight + 16
            radius: Theme.radius
            color: Theme.surface1
            border.width: 1
            border.color: Theme.surface2

            MouseArea {
                anchors.fill: parent
            }

            Column {
                id: actionColumn

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 8

                Text {
                    width: parent.width
                    leftPadding: 12
                    topPadding: 4
                    bottomPadding: 6
                    text: root.selectedEntry ? root.selectedEntry.name : (root.web ? "Search the web for \u201c" + root.web.text + "\u201d" : (root.loc ? root.loc.text : (root.selectedFile ? root.selectedFile.text : "")))
                    elide: Text.ElideRight
                    color: Theme.subtext1
                    font.family: Theme.fontFamily
                    font.pixelSize: Theme.fontSize
                    font.italic: true
                    renderType: root.textRendering
                }

                Repeater {
                    model: root.actions

                    Rectangle {
                        id: actionRow

                        required property var modelData
                        required property int index

                        width: actionColumn.width
                        height: 38
                        radius: Theme.radius / 2
                        color: actionRow.index === root.actionIndex ? Theme.surface2 : "transparent"

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            text: actionRow.modelData.title
                            color: Theme.text
                            font.family: Theme.fontFamily
                            font.pixelSize: Theme.fontSize + 1
                            renderType: root.textRendering
                        }

                        KeyCaps {
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            keys: actionRow.modelData.keys
                            fontSize: Theme.fontSize - 1
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: root.actionIndex = actionRow.index
                            onClicked: root.runAction(actionRow.index)
                        }
                    }
                }
            }
        }
    }
}
