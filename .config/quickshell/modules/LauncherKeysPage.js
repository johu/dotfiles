.pragma library
.import "WebSearch.js" as WebSearch

// Second page of the Keybindings view: the keys of the app launcher itself, which `hyprctl binds`
// cannot list. Same shape as LauncherKeybindsView.buildHyprPage() returns. Hand written (experiment,
// 2026-11-21): keep it in step with the key handling in Launcher.qml (Keys.onPressed) and with
// WebSearch.js (the web rows are generated from its providers). `c` = section colours from the view.
function row(keys, text) {
    return { keys: keys, alts: [keys], text: text };
}

function build(c) {
    var web = WebSearch.PROVIDERS.map(function (p) {
        return row([p.prefix + " …"], "Search " + p.name);
    });
    return {
        id: "launcher",
        title: "Launcher",
        sections: [
            {
                title: "Search and run",
                color: c.mauve,
                rows: [
                    row(["↑ ↓ ← →"], "Move the selection"),
                    row(["Ctrl", "N P"], "Next / previous result"),
                    row(["↵"], "Launch, or focus the open window"),
                    row(["Shift", "↵"], "Launch a new window"),
                    row(["Ctrl", "1…9"], "Launch result 1–9"),
                    row(["↑"], "Browse the search history (empty search)")
                ]
            },
            {
                title: "Actions and favourites",
                color: c.green,
                rows: [
                    row(["Ctrl", "K"], "Actions of the selected result"),
                    row(["Ctrl", "Shift", "F"], "Add / remove favourite"),
                    row(["Ctrl", "Alt", "← →"], "Move a favourite"),
                    row(["Alt", "Shift", "D"], "Hide / unhide the selected entry"),
                    row(["Alt", "Shift", "H"], "Show hidden entries")
                ]
            },
            {
                title: "Display",
                color: c.teal,
                rows: [
                    row(["Ctrl", "+"], "Zoom in"),
                    row(["Ctrl", "−"], "Zoom out"),
                    row(["Ctrl", "0"], "Reset the zoom")
                ]
            },
            {
                title: "Inside a view",
                color: c.blue,
                rows: [
                    row(["q"], "Close the launcher"),
                    row(["Esc"], "Step back, or close the launcher")
                ]
            },
            {
                title: "Type instead of search",
                color: c.yellow,
                breakBefore: true,
                rows: [
                    row(["2*3+1"], "Calculator, ↵ copies the result"),
                    row(["f …"], "Find files (fzf), ↵ opens"),
                    row(["PgUp PgDn"], "Scroll the file preview"),
                    row(["URL / path"], "Open a link or a folder, ↵"),
                    row(["Ctrl", "↵"], "Web search with the default engine")
                ].concat(web)
            }
        ]
    };
}
