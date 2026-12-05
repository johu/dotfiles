import QtQuick
import Quickshell
import Quickshell.Io

Text {
    id: root

    // sunsetr (geo mode) runs as sunsetr.service and follows sunrise/sunset.
    // This toggle is a manual override via presets (~/.config/sunsetr/presets):
    //   neutral = static 6500K (night light off), warm = static 4500K (on).
    // `sunsetr preset default` returns to the geo schedule, which we do once
    // the next scheduled transition has passed. Game mode (SUPER + F2) forces
    // the neutral preset.
    property bool active: false
    property bool present: false
    property bool gameModeActive: false
    property string activePreset: "default"
    property string pendingPreset: ""
    // Epoch-ms of the next scheduled transition after the last manual click;
    // -1 means follow the schedule.
    property real overrideUntil: -1
    property real nextPeriodMs: -1

    function setPreset(name) {
        presetProc.command = ["sunsetr", "preset", name];
        presetProc.running = true;
    }

    function toggle() {
        if (gameModeActive || !present)
            return;
        active = !active;
        overrideUntil = nextPeriodMs;
        setPreset(active ? "warm" : "neutral");
    }

    function refresh() {
        if (!statusProc.running)
            statusProc.running = true;
    }

    function resync() {
        if (gameModeActive) {
            if (activePreset !== "neutral")
                setPreset("neutral");
            return;
        }
        if (overrideUntil >= 0 && Date.now() >= overrideUntil) {
            overrideUntil = -1;
            setPreset("default");
        }
        refresh();
    }

    Timer {
        interval: 10000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.resync()
    }

    // Game mode (SUPER + F2, see hypr/keybinds.lua) touches/removes this file.
    Timer {
        interval: 2000
        running: true
        repeat: true
        onTriggered: gameModeCheck.running = true
    }

    Process {
        id: gameModeCheck
        command: ["sh", "-c", "test -f ~/.cache/gamemode && echo 1 || echo 0"]
        stdout: StdioCollector {
            onStreamFinished: {
                const nowActive = this.text.trim() === "1";
                if (nowActive === root.gameModeActive)
                    return;
                root.gameModeActive = nowActive;
                if (nowActive) {
                    root.overrideUntil = -1;
                    root.active = false;
                    root.setPreset("neutral");
                } else {
                    root.setPreset("default");
                }
            }
        }
    }

    Process {
        id: presetProc
        onRunningChanged: if (!running) root.refresh()
    }

    Process {
        id: statusProc
        command: ["sunsetr", "status", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const st = JSON.parse(this.text);
                    root.present = true;
                    root.activePreset = st.active_preset || "default";
                    root.nextPeriodMs = st.next_period ? Date.parse(st.next_period) : -1;
                    root.active = st.current_temp < 6400;
                } catch (e) {
                    root.present = false;
                }
            }
        }
    }

    text: root.active ? "\uf186" : "\uf185"
    color: root.present ? (root.active ? Theme.yellow : Theme.subtext1) : Theme.crust
    font.family: Theme.fontFamily
    font.pixelSize: Theme.fontSize
    renderType: Text.NativeRendering
    font.bold: true
    verticalAlignment: Text.AlignVCenter

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            root.toggle();
        }
    }
}
