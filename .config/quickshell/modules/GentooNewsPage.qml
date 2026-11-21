import QtQuick
import Quickshell
import "GentooParse.js" as P

// News page: item list on the left, the selected item's text on the right. Two sources, Tab switches:
// "portage" = the news that applies to installed packages; the state lives in /var/lib/gentoo/news (read /
// unread lists, group-writable, no root needed), "hidden" items are known to portage but not in eselect's list
// (purged). "planet" = the blog posts of planet.gentoo.org (scripts/gentoo.py planet), read state in
// ~/.local/state/quickshell/gentoo-planet.json; Enter opens a post in the browser, y copies its link.
Item {
    id: page

    property var view

    property string source: "portage"
    readonly property bool planet: page.source === "planet"
    property bool showHidden: false
    property bool confirmPurge: false
    property int cur: 0
    property string curId: ""

    readonly property var all: view.newsD.items
    readonly property var items: page.planet ? view.planetD.items : (showHidden ? all : all.filter(i => i.state !== "hidden"))
    readonly property var sel: items.length > 0 ? items[Math.min(cur, items.length - 1)] : null
    readonly property string planetNote: "blog posts of Gentoo developers · " + view.planetD.items.length + " posts, " + view.planetD.unread + " unread" + (view.planetD.checkedEpoch > 0 ? " · fetched " + view.ageText(view.planetD.checkedEpoch) : "") + (view.planetD.error !== "" ? " · " + view.planetD.error : "")
    readonly property string note: page.planet ? page.planetNote : "items that apply to installed packages · " + (view.newsD.read + view.newsD.unread) + " items, " + view.newsD.unread + " unread" + (view.newsD.hidden > 0 ? " · " + view.newsD.hidden + " hidden" : "")

    readonly property var hints: page.planet ? [[
                { keys: ["j", "k"], text: "move" },
                { keys: ["PgDn"], text: "scroll text" },
                { keys: ["↵"], text: "open in browser" },
                { keys: ["y"], text: "copy link" },
                { keys: ["m"], text: "read / unread" },
                { keys: ["A"], text: "all read" },
                { keys: ["Tab"], text: "portage" },
                { keys: ["Esc"], text: "back" }
            ]] : confirmPurge ? [[
                { keys: ["y"], text: "purge" },
                { keys: ["Esc"], text: "cancel" }
            ]] : [[
                { keys: ["j", "k"], text: "move" },
                { keys: ["PgDn"], text: "scroll text" },
                { keys: ["m"], text: "read / unread" },
                { keys: ["A"], text: "all read" },
                { keys: ["d"], text: "hide item", ghost: !sel || sel.state !== "read" },
                { keys: ["P"], text: "purge read" },
                { keys: ["h"], text: showHidden ? "hide hidden" : "show hidden" },
                { keys: ["Tab"], text: "planet" },
                { keys: ["Esc"], text: "back" }
            ]]

    onItemsChanged: {
        const i = page.items.findIndex(x => x.id === page.curId);
        page.cur = i >= 0 ? i : Math.min(page.cur, Math.max(0, page.items.length - 1));
        page.curId = page.items.length > 0 ? page.items[page.cur].id : "";
        // A reload replaces the list model, which scrolls the list back to the top while the selection keeps its
        // index (it then looks as if the selection jumped to the top): bring the selected row back into view.
        Qt.callLater(() => list.positionViewAtIndex(page.cur, ListView.Contain));
    }

    onCurChanged: {
        // from the index, not from `sel`: that binding may not have been re-evaluated yet when this handler runs,
        // and a stale id made the selection snap back to the previous item on the next reload
        if (page.items.length > 0)
            page.curId = page.items[Math.min(page.cur, page.items.length - 1)].id;
        list.positionViewAtIndex(page.cur, ListView.Contain);
        flick.contentY = 0;
    }

    function scrollBy(dy) {
        flick.contentY = Math.max(0, Math.min(Math.max(0, flick.contentHeight - flick.height), flick.contentY + dy));
    }

    // m: toggles read / unread; marking an item read moves on to the next one (mail style), marking it unread stays
    function toggleRead() {
        const sel = page.sel;
        if (!sel)
            return;
        const toRead = sel.state !== "read";
        if (page.planet)
            view.markPlanet(toRead ? "read" : "unread", [sel.id]);
        else
            view.markNews(toRead ? "read" : "unread", [sel.id]);
        if (toRead && page.cur < page.items.length - 1)
            page.cur++;
    }

    function setSource(s) {
        page.source = s;
        page.cur = 0;
        page.curId = page.items.length > 0 ? page.items[0].id : "";
        flick.contentY = 0;
    }

    // keys of the planet tab (the shared ones, j / k / PgDn / g, stay in handleKey)
    function planetKey(event, shift) {
        const ctrl = event.modifiers & Qt.ControlModifier;
        const sel = page.sel;
        switch (event.key) {
        case Qt.Key_M:
            page.toggleRead();
            return true;
        case Qt.Key_A:
            if (shift && view.planetD.unread > 0)
                view.markPlanet("allread", []);
            return true;
        case Qt.Key_Return:
        case Qt.Key_Enter:
        case Qt.Key_O:
            if (sel && sel.link) {
                // opening does not mark the post read: that is done by hand with m
                Quickshell.execDetached(["xdg-open", sel.link]);
            }
            return true;
        case Qt.Key_Y:
            if (sel && sel.link) {
                Quickshell.execDetached(["wl-copy", sel.link]);
                view.toast("Link copied");
            }
            return true;
        // portage-only keys: nothing to purge or hide here
        case Qt.Key_D:
            return !ctrl;
        case Qt.Key_P:
        case Qt.Key_H:
            return true;
        }
        return false;
    }

    function handleEscape() {
        if (page.confirmPurge) {
            page.confirmPurge = false;
            return true;
        }
        return false;
    }

    function handleKey(event) {
        const shift = event.modifiers & Qt.ShiftModifier;
        const ctrl = event.modifiers & Qt.ControlModifier;
        if (page.confirmPurge) {
            if (event.key === Qt.Key_Y) {
                view.markNews("purgeall", []);
                page.confirmPurge = false;
            }
            return true;
        }
        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            page.setSource(page.planet ? "portage" : "planet");
            return true;
        }
        if (page.planet && page.planetKey(event, shift))
            return true;
        switch (event.key) {
        case Qt.Key_J:
        case Qt.Key_Down:
            page.cur = Math.min(page.items.length - 1, page.cur + 1);
            return true;
        case Qt.Key_K:
        case Qt.Key_Up:
            page.cur = Math.max(0, page.cur - 1);
            return true;
        case Qt.Key_PageDown:
            page.scrollBy(flick.height * 0.8);
            return true;
        case Qt.Key_PageUp:
            page.scrollBy(-flick.height * 0.8);
            return true;
        case Qt.Key_D:
            if (ctrl) {
                page.scrollBy(flick.height / 2);
                return true;
            }
            if (page.sel && page.sel.state === "read")
                view.markNews("purge", [page.sel.id]);
            return true;
        case Qt.Key_U:
            if (ctrl) {
                page.scrollBy(-flick.height / 2);
                return true;
            }
            return false;
        case Qt.Key_M:
            page.toggleRead();
            return true;
        case Qt.Key_A:
            if (shift && view.newsD.unread > 0)
                view.markNews("allread", []);
            return true;
        case Qt.Key_P:
            if (shift && view.newsD.read > 0)
                page.confirmPurge = true;
            return true;
        case Qt.Key_H:
            page.showHidden = !page.showHidden;
            return true;
        case Qt.Key_G:
            page.cur = shift ? Math.max(0, page.items.length - 1) : 0;
            return true;
        }
        return false;
    }

    // ---- list ----
    // source tabs with their unread counts
    Row {
        x: 0
        y: 0
        height: 30
        spacing: 8

        Repeater {
            model: [{ id: "portage", label: "Portage", n: view.newsD.unread }, { id: "planet", label: "Planet", n: view.planetD.unread }]

            Rectangle {
                id: chip

                required property var modelData
                readonly property bool on: modelData.id === page.source

                width: chipText.implicitWidth + 28
                height: 30
                radius: 15
                color: chip.on ? GentooStyle.rowSelected : "transparent"
                border.width: 1
                border.color: chip.on ? Theme.mauve : Theme.surface2

                GText {
                    id: chipText

                    anchors.centerIn: parent
                    text: chip.modelData.label
                    strong: chip.on
                    color: chip.on ? Theme.text : view.dim
                    size: Theme.fontSize
                    // the count: only when something is unread
                    textFormat: Text.StyledText
                    elide: Text.ElideNone
                    Component.onCompleted: text = Qt.binding(() => chip.modelData.label + (chip.modelData.n > 0 ? "  <font color=\"" + Theme.mauve + "\">" + chip.modelData.n + "</font>" : ""))
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: page.setSource(chip.modelData.id)
                }
            }
        }
    }

    Rectangle {
        x: 0
        y: 36
        width: Math.round(page.width * 0.4)
        height: 1
        color: Theme.surface2
    }

    ListView {
        id: list

        x: 0
        y: 44
        width: Math.round(page.width * 0.4)
        height: page.height - 44
        clip: true
        interactive: false
        model: page.items

        delegate: Item {
            id: row

            required property var modelData
            required property int index

            readonly property bool isSel: index === page.cur

            width: ListView.view.width
            height: 56

            Rectangle {
                anchors.fill: parent
                radius: 10
                color: row.isSel ? GentooStyle.rowSelected : "transparent"
            }

            Rectangle {
                x: 14
                y: 24
                width: 10
                height: 10
                radius: 5
                color: modelData.state === "unread" ? Theme.mauve : (modelData.state === "read" ? Theme.surface2 : "transparent")
                border.width: modelData.state === "hidden" ? 1 : 0
                border.color: GentooStyle.faint
            }

            GText {
                x: 40
                y: 4
                width: parent.width - 56
                height: 20
                text: page.planet ? modelData.posted + " · " + modelData.author : modelData.posted + (modelData.repo !== "gentoo" ? " · " + modelData.repo : "")
                color: view.dim
                size: Theme.fontSize - 2
            }

            GText {
                x: 40
                y: 24
                width: parent.width - 56
                height: 28
                text: modelData.title
                strong: modelData.state === "unread" || row.isSel
                color: modelData.state === "hidden" ? view.dim : Theme.text
            }

            MouseArea {
                anchors.fill: parent
                onClicked: page.cur = row.index
            }
        }
    }

    EmptyState {
        visible: page.items.length === 0
        x: 0
        y: 44
        width: Math.round(page.width * 0.4)
        height: page.height - 44
        illustration: "news.svg"
        imageSize: 150
        title: page.planet ? (view.planetD.error !== "" ? "Feed not available" : (view.planetD.checkedEpoch > 0 ? "No posts" : "Loading posts")) : "No news"
        hint: page.planet ? (view.planetD.error !== "" ? view.planetD.error + " · r tries again" : "planet.gentoo.org") : (view.newsD.hidden > 0 ? "h shows " + view.newsD.hidden + " hidden items" : "nothing applies to this system")
        textRender: view.textRender
    }

    // ---- reader ----
    Rectangle {
        id: reader

        x: Math.round(page.width * 0.4 + 40)
        y: 0
        width: page.width - x
        height: page.height
        radius: 16
        color: GentooStyle.cardColor
        border.width: 1
        border.color: Theme.surface2

        GText {
            x: 30
            y: 16
            width: parent.width - 60
            height: 36
            text: page.sel ? page.sel.title : ""
            strong: true
            size: Theme.fontSize + 6
        }

        GText {
            x: 30
            y: 54
            width: parent.width - 60
            height: 24
            color: view.dim
            size: Theme.fontSize - 1
            text: !page.sel ? "" : (page.planet ? page.sel.author + " · " + page.sel.host + " · posted " + page.sel.posted + " · " + page.sel.state : page.sel.author.replace(/\s*<.*>/, "") + " · posted " + page.sel.posted + (page.sel.revision !== "" ? " · revision " + page.sel.revision : "") + " · " + page.sel.state)
        }

        Rectangle {
            x: 30
            y: 88
            width: parent.width - 60
            height: 1
            color: Theme.surface2
        }

        Flickable {
            id: flick

            x: 30
            y: 100
            width: parent.width - 60
            height: parent.height - 130
            clip: true
            contentWidth: width
            contentHeight: bodyCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: bodyCol

                width: flick.width

                Repeater {
                    model: page.sel ? P.newsLines(page.sel.body) : []

                    GText {
                        required property var modelData

                        width: parent.width
                        height: 24
                        text: modelData.text === "" ? " " : modelData.text
                        color: modelData.heading ? Theme.blue : Theme.text
                        strong: modelData.heading
                        elide: Text.ElideNone
                        size: Theme.fontSize + 1
                    }
                }
            }
        }

        Rectangle {
            visible: page.confirmPurge
            x: 30
            y: parent.height - 110
            width: parent.width - 60
            height: 88
            radius: 12
            color: Theme.base
            border.width: 1
            border.color: Theme.yellow

            GText {
                x: 18
                y: 8
                width: parent.width - 36
                height: 26
                text: "Purge " + view.newsD.read + " read news items?"
                color: Theme.yellow
                strong: true
            }

            GText {
                x: 18
                y: 34
                width: parent.width - 36
                height: 46
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
                size: Theme.fontSize - 1
                color: view.dim
                text: "Like `eselect news purge`: read items leave the list (they stay known to portage, h shows them). Unread items stay.   y confirm   Esc cancel"
            }
        }
    }
}
