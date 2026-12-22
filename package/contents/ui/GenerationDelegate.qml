import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import "shared" as UI
import "components"

Item {
    id: genDelegate
    property var storePathCache: ({})
    property var whyCache: ({})
    property var changeCounts: null
    // Marked as good: no cleanup deletes it. The note says why.
    property bool kept: false
    property string keptNote: ""
    property bool canKeep: true
    signal keepRequested(int genNum, bool keep, string note)
    property date referenceDate: new Date()
    signal storePathRequested(var pkg)
    signal whyRequested(var pkg, bool all)

    property var gen: ({})
    // See FullView.uiActive — false while the popup is closed.
    property bool uiActive: true
    property color accentColor: "transparent"
    property color timelineColor: "transparent"
    property color textColor: "white"
    property real fs: 1.0
    property int selectedGenNum: -1
    property bool isLoadingDetails: false
    property bool isBusy: false
    property var detailsCache: ({})
    property string diffMode: "booted"
    property bool showDeleteButton: false
    property bool diffFilterEnabled: true
    property int bootedGenNum: -1
    property var iconCache: ({})
    property var metaCache: ({})
    property bool showPackageIcons: true
    property string iconStyle: "colored"
    property bool enableLiveSwitch: true
    property bool enableGlow: true
    property bool enableMotion: true
    property string diffViewMode: "compact"
    signal geometryChanged
    // Full generations list, used to populate the right-click "Compare with…" menu.
    property var allGenerations: []
    property var configDiffCache: ({})

    signal selectGen(int genNum)
    signal collapseGen
    signal requestAction(int genNum, string action)
    signal diffModeToggle(int genNum)
    signal copyToClipboard(string text)
    signal compareWithRequested(int genA, int genB)

    function svg(name) {
        return Qt.resolvedUrl("assets/" + name + ".svg");
    }

    function fpx(n) {
        return UI.Theme.fontPx(n, fs);
    }

    function friendlyTimestamp(value, now) {
        const m = String(value || "").match(/^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})/);
        if (!m)
            return value || "";
        const date = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]));
        const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
        const yesterday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1);
        const time = Qt.formatTime(date, "hh:mm");
        if (date >= today && date < new Date(today.getFullYear(), today.getMonth(), today.getDate() + 1))
            return qsTr("Today, %1").arg(time);
        if (date >= yesterday && date < today)
            return qsTr("Yesterday, %1").arg(time);
        return Qt.formatDateTime(date, date.getFullYear() === now.getFullYear() ? "dd MMM, hh:mm" : "dd MMM yyyy, hh:mm");
    }

    readonly property bool isExpanded: gen.number === selectedGenNum
    readonly property var details: detailsCache[gen.number] || ({})
    readonly property bool awaitingDetails: isLoadingDetails && (!details.diff || !!details.partial)
    // Parse a size string like "+45.6 MiB" or "-12 KiB" into bytes.
    function parseSizeStr(s) {
        if (!s)
            return 0;
        const m = s.trim().match(/^([+-]?\d[\d.,]*)\s*(B|KB?|KiB|MB?|MiB|GB?|GiB|TB?|TiB)?$/i);
        if (!m)
            return 0;
        const num = parseFloat(m[1].replace(/,/g, ""));
        const unit = (m[2] || "B").toUpperCase();
        const mult = ({
                "B": 1,
                "K": 1024,
                "KB": 1024,
                "KIB": 1024,
                "M": 1048576,
                "MB": 1048576,
                "MIB": 1048576,
                "G": 1073741824,
                "GB": 1073741824,
                "GIB": 1073741824,
                "T": 1099511627776,
                "TB": 1099511627776,
                "TIB": 1099511627776
            });
        return Math.round(num * (mult[unit] || 1));
    }

    readonly property var changeSummary: {
        if (changeCounts && changeCounts.status === "ok")
            return changeCounts;
        if (details.partial || !Array.isArray(details.diff) || (details.diffMode === "booted" && !gen.booted))
            return null;
        const added = details.diff.filter(p => p.type === "added");
        const removed = details.diff.filter(p => p.type === "removed");
        const addedBytes = added.reduce((acc, p) => acc + Math.max(0, parseSizeStr(p.size)), 0);
        const removedBytes = removed.reduce((acc, p) => acc + Math.max(0, -parseSizeStr(p.size)), 0);
        return {
            added: added.length,
            removed: removed.length,
            changed: details.diff.filter(p => p.type !== "added" && p.type !== "removed").length,
            addedBytes: addedBytes,
            removedBytes: removedBytes
        };
    }

    readonly property var changeBadgeModel: {
        if (!changeSummary)
            return [];
        const s = changeSummary;
        const hasBytes = s.addedBytes > 0 || s.removedBytes > 0;
        return [
            {
                text: "+" + (hasBytes && s.addedBytes > 0 ? UI.Theme.formatBytes(s.addedBytes) : s.added),
                color: UI.Theme.positive
            },
            {
                text: "−" + (hasBytes && s.removedBytes > 0 ? UI.Theme.formatBytes(s.removedBytes) : s.removed),
                color: UI.Theme.negative
            },
            {
                text: "~" + s.changed,
                color: UI.Theme.changed
            }
        ];
    }

    readonly property string changeTip: {
        if (!changeSummary)
            return qsTr("Package counts are not available yet");
        const s = changeSummary;
        const hasBytes = s.addedBytes > 0 || s.removedBytes > 0;
        let tip = qsTr("Changes from the previous generation: %1 added, %2 removed, %3 changed").arg(s.added).arg(s.removed).arg(s.changed);
        if (hasBytes)
            tip += "\n" + qsTr("+%1 / −%2 store size").arg(UI.Theme.formatBytes(s.addedBytes) || "0 B").arg(UI.Theme.formatBytes(s.removedBytes) || "0 B");
        return tip;
    }

    readonly property var configDiff: configDiffCache[gen.number] || ({})
    readonly property real headerH: Math.max((oneLine ? 41 : 56) * fs, headerContents.implicitHeight + 16 * fs)
    // Wide and closed: number, date, kernel and counts share one line.
    readonly property bool oneLine: !isExpanded && generationHeader.width >= 440 * fs
    readonly property bool compactActions: generationHeader.width < 470 * fs
    readonly property real nodeX: 14
    readonly property real nodeY: 8 * fs + headerTools.height / 2
    readonly property string kernelLabel: {
        const value = details.kernelVer || "";
        if (!value)
            return "";
        const version = value.match(/(\d+\.\d+(?:\.\d+)?(?:[-+][^\s]*)?)$/);
        if (/cachyos/i.test(value))
            return "CachyOS" + (version ? " " + version[1] : "");
        return version ? "Linux " + version[1] : value;
    }
    readonly property string releaseLabel: {
        const value = details.nixosVer || "";
        if (!value)
            return "";
        const release = value.match(/^\d{2}\.\d{2}/);
        const date = value.match(/(\d{4})-?(\d{2})-?(\d{2})/);
        const day = date ? Qt.formatDate(new Date(Number(date[1]), Number(date[2]) - 1, Number(date[3])), "dd MMM") : "";
        return "NixOS " + (release ? release[0] : value) + (release && day ? " · " + day : "");
    }
    readonly property color statusColor: gen.booted ? UI.Theme.positive : gen.active ? UI.Theme.changed : timelineColor
    implicitHeight: detailWindow.opened ? headerH : generationContent.implicitHeight
    height: implicitHeight
    onHeightChanged: geometryChanged()
    onYChanged: geometryChanged()
    Item {
        id: generationContent
        width: genDelegate.width
        implicitHeight: genDelegate.headerH + (genDelegate.isExpanded ? expandedPanel.implicitHeight + 20 : 0)
        height: implicitHeight
        Rectangle {
            x: genDelegate.nodeX - 4
            y: genDelegate.nodeY - 4
            width: 8
            height: 8
            radius: 4
            color: genDelegate.statusColor
            Rectangle {
                anchors.centerIn: parent
                width: 18
                height: 18
                radius: 9
                color: "transparent"
                border.color: UI.Theme.wash(genDelegate.statusColor, .65)
                visible: genDelegate.gen.booted && genDelegate.enableGlow
            }
        }
        Rectangle {
            x: 30
            width: Math.max(0, parent.width - 30)
            height: parent.height - 3
            radius: 10
            color: genDelegate.isExpanded ? UI.Theme.wash(genDelegate.accentColor, .055) : hover.hovered ? "#08ffffff" : "transparent"
            border.color: genDelegate.isExpanded ? UI.Theme.wash(genDelegate.accentColor, .2) : "transparent"
        }
        HoverHandler {
            id: hover
        }
        Item {
            id: generationHeader
            x: 39
            width: Math.max(0, parent.width - 45)
            height: genDelegate.headerH
            // Under the content so action buttons get their own clicks.
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: mouse => {
                    if (mouse.button === Qt.RightButton) {
                        genDelegate.popupMenu(generationMenu);
                        return;
                    }
                    const p = mapToItem(headerActions, mouse.x, mouse.y);
                    if (headerActions.visible && p.x >= 0 && p.x <= headerActions.width && p.y >= 0 && p.y <= headerActions.height)
                        return;
                    if (genDelegate.isExpanded)
                        genDelegate.collapseGen();
                    else
                        genDelegate.selectGen(genDelegate.gen.number);
                }
            }
            GridLayout {
                id: headerContents
                columns: 3
                columnSpacing: 14
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: 8 * genDelegate.fs
                rowSpacing: 3 * genDelegate.fs
                RowLayout {
                    Layout.row: 0
                    Layout.column: 0
                    Layout.columnSpan: genDelegate.oneLine ? 1 : 2
                    Layout.fillWidth: !genDelegate.oneLine
                    // The same width in every row, so dates line up.
                    Layout.preferredWidth: genDelegate.oneLine ? 124 * genDelegate.fs : -1
                    spacing: 7
                    Text {
                        text: "#" + genDelegate.gen.number
                        color: genDelegate.gen.booted || genDelegate.gen.active ? genDelegate.statusColor : genDelegate.textColor
                        font.pixelSize: 13 * genDelegate.fs
                        font.weight: Font.Medium
                    }
                    Rectangle {
                        visible: genDelegate.gen.booted || genDelegate.gen.active
                        implicitWidth: statusLabel.implicitWidth + 12
                        implicitHeight: statusLabel.implicitHeight + 6
                        radius: 4
                        color: UI.Theme.wash(genDelegate.statusColor, .1)
                        Text {
                            id: statusLabel
                            anchors.centerIn: parent
                            text: genDelegate.gen.booted ? qsTr("Booted") : qsTr("Next boot")
                            color: genDelegate.statusColor
                            font.pixelSize: 10 * genDelegate.fs
                        }
                    }
                    UI.Icon {
                        objectName: "keptMark-" + genDelegate.gen.number
                        visible: genDelegate.kept
                        source: genDelegate.svg("ic_star")
                        implicitWidth: 14
                        implicitHeight: 14
                        isMask: true
                        color: UI.Theme.changed
                        HoverHandler {
                            id: keptHover
                        }
                        ToolTip.visible: keptHover.hovered
                        ToolTip.text: genDelegate.keptNote ? qsTr("Kept: %1").arg(genDelegate.keptNote) : qsTr("Kept: no cleanup deletes it")
                    }
                    Item {
                        Layout.fillWidth: true
                    }
                }
                RowLayout {
                    id: headerTools
                    Layout.row: 0
                    Layout.column: 2
                    Layout.alignment: Qt.AlignRight
                    spacing: 7
                    RowLayout {
                        id: headerActions
                        visible: genDelegate.isExpanded
                        spacing: 5
                        UI.ActionButton {
                            objectName: "activate-" + genDelegate.gen.number
                            visible: genDelegate.enableLiveSwitch
                            text: genDelegate.compactActions ? "" : qsTr("Activate")
                            glyph: genDelegate.svg("ic_activate")
                            tip: qsTr("Activate generation #%1 now").arg(genDelegate.gen.number)
                            primary: true
                            accent: genDelegate.accentColor
                            implicitHeight: 25 * genDelegate.fs
                            font.pixelSize: 10 * genDelegate.fs
                            enabled: !genDelegate.isBusy
                            onClicked: genDelegate.requestAction(genDelegate.gen.number, "switch")
                        }
                        UI.ActionButton {
                            objectName: "setBoot-" + genDelegate.gen.number
                            text: genDelegate.compactActions ? "" : qsTr("Set boot")
                            glyph: genDelegate.svg("ic_nextboot")
                            tip: qsTr("Use generation #%1 on next boot").arg(genDelegate.gen.number)
                            primary: true
                            accent: UI.Theme.changed
                            implicitHeight: 25 * genDelegate.fs
                            font.pixelSize: 10 * genDelegate.fs
                            enabled: !genDelegate.isBusy
                            onClicked: genDelegate.requestAction(genDelegate.gen.number, "rollback")
                        }
                        UI.ActionButton {
                            objectName: "delete-" + genDelegate.gen.number
                            visible: genDelegate.showDeleteButton
                            text: genDelegate.compactActions ? "" : qsTr("Delete")
                            glyph: genDelegate.svg("ic_delete")
                            tip: genDelegate.gen.active || genDelegate.gen.booted ? qsTr("The booted and next-boot generations are protected") : genDelegate.kept ? qsTr("Kept: remove the star to delete it") : qsTr("Delete generation #%1").arg(genDelegate.gen.number)
                            primary: true
                            accent: UI.Theme.negative
                            implicitHeight: 25 * genDelegate.fs
                            font.pixelSize: 10 * genDelegate.fs
                            enabled: !genDelegate.isBusy && !genDelegate.gen.active && !genDelegate.gen.booted && !genDelegate.kept
                            onClicked: genDelegate.requestAction(genDelegate.gen.number, "delete")
                        }
                    }
                    UI.ActionButton {
                        objectName: "openGeneration-" + genDelegate.gen.number
                        visible: !detailWindow.opened
                        glyph: genDelegate.svg("ic_external")
                        flatStyle: true
                        // Quiet until the row is pointed at; the place stays reserved.
                        opacity: genDelegate.isExpanded || hover.hovered || activeFocus ? 1 : 0
                        tip: qsTr("Open in larger window")
                        implicitHeight: 25 * genDelegate.fs
                        onClicked: {
                            if (!genDelegate.isExpanded)
                                genDelegate.selectGen(genDelegate.gen.number);
                            detailWindow.open();
                        }
                    }
                    Row {
                        objectName: "generationChanges-" + genDelegate.gen.number
                        visible: !genDelegate.isExpanded || generationHeader.width > 560 * genDelegate.fs
                        spacing: 6
                        Text {
                            visible: !genDelegate.changeSummary
                            text: genDelegate.changeCounts && genDelegate.changeCounts.status === "loading" ? "…" : "—"
                            color: UI.Theme.muted
                            font.pixelSize: 11 * genDelegate.fs
                        }
                        Repeater {
                            model: genDelegate.changeBadgeModel
                            Text {
                                required property var modelData
                                text: modelData.text
                                color: modelData.color
                                font.pixelSize: 10 * genDelegate.fs
                            }
                        }
                        HoverHandler {
                            id: countsHover
                        }
                        ToolTip.visible: countsHover.hovered
                        ToolTip.text: genDelegate.changeTip
                    }
                    UI.DisclosureButton {
                        objectName: "toggleGeneration-" + genDelegate.gen.number
                        expanded: genDelegate.isExpanded
                        enableMotion: genDelegate.uiActive && genDelegate.enableMotion
                        implicitHeight: 25 * genDelegate.fs
                        tip: genDelegate.isExpanded ? qsTr("Collapse generation #%1").arg(genDelegate.gen.number) : qsTr("Expand generation #%1").arg(genDelegate.gen.number)
                        onClicked: genDelegate.isExpanded ? genDelegate.collapseGen() : genDelegate.selectGen(genDelegate.gen.number)
                    }
                }
                Flow {
                    Layout.row: genDelegate.oneLine ? 0 : 1
                    Layout.column: genDelegate.oneLine ? 1 : 0
                    Layout.columnSpan: genDelegate.oneLine ? 1 : 3
                    Layout.fillWidth: true
                    // On one line, what does not fit is left out rather than wrapped.
                    Layout.preferredHeight: genDelegate.oneLine ? dateLabel.height : implicitHeight
                    clip: genDelegate.oneLine
                    spacing: 14
                    Text {
                        id: dateLabel
                        objectName: "generationDate-" + genDelegate.gen.number
                        width: genDelegate.oneLine ? Math.max(98 * genDelegate.fs, implicitWidth) : implicitWidth
                        text: genDelegate.friendlyTimestamp(genDelegate.gen.timestamp, genDelegate.referenceDate)
                        color: UI.Theme.muted
                        font.pixelSize: 11 * genDelegate.fs
                        HoverHandler {
                            id: dateHover
                        }
                        ToolTip.visible: dateHover.hovered
                        ToolTip.text: genDelegate.gen.timestamp || ""
                    }
                    Repeater {
                        model: [
                            {
                                label: genDelegate.kernelLabel,
                                value: genDelegate.details.kernelVer || "",
                                kind: "kernel"
                            },
                            {
                                label: genDelegate.releaseLabel,
                                value: genDelegate.details.nixosVer || "",
                                kind: "nixos"
                            }
                        ]
                        Item {
                            id: spec
                            required property var modelData
                            objectName: modelData.kind + "Badge-" + genDelegate.gen.number
                            visible: modelData.value !== ""
                            width: Math.min(generationHeader.width, specLabel.implicitWidth)
                            height: specLabel.implicitHeight
                            Text {
                                id: specLabel
                                anchors.fill: parent
                                text: spec.modelData.label
                                textFormat: Text.PlainText
                                color: UI.Theme.faint
                                font.pixelSize: 11 * genDelegate.fs
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                            }
                            Accessible.role: Accessible.StaticText
                            Accessible.name: modelData.kind === "kernel" ? qsTr("Kernel: %1").arg(modelData.value) : "NixOS " + modelData.value
                            HoverHandler {
                                id: specHover
                            }
                            ToolTip.visible: specHover.hovered
                            ToolTip.text: modelData.value
                            ToolTip.delay: 450
                        }
                    }
                }
            }
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("Generation %1").arg(genDelegate.gen.number)
            Accessible.onPressAction: genDelegate.isExpanded ? genDelegate.collapseGen() : genDelegate.selectGen(genDelegate.gen.number)
        }
        // Built while open only: most rows stay closed, and the panel is most of a row.
        Loader {
            id: expandedPanel
            x: 40
            y: genDelegate.headerH
            width: Math.max(0, parent.width - 52)
            active: genDelegate.isExpanded
            visible: active
            sourceComponent: ColumnLayout {
                spacing: 10
                UI.Loading {
                    objectName: "detailsLoading-" + genDelegate.gen.number
                    visible: genDelegate.awaitingDetails
                    Layout.fillWidth: true
                    text: qsTr("Loading generation details…")
                    accent: genDelegate.accentColor
                    motion: genDelegate.enableMotion && genDelegate.uiActive
                    fs: genDelegate.fs
                }
                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: genDelegate.details.closureBytes ? qsTr("Closure size: %1").arg(UI.Theme.formatBytes(genDelegate.details.closureBytes)) : ""
                        color: UI.Theme.muted
                        font.pixelSize: genDelegate.fpx(10)
                    }
                    UI.ActionButton {
                        text: genDelegate.diffMode === "prev" ? qsTr("vs. previous") : qsTr("vs. booted")
                        tip: qsTr("Change comparison baseline")
                        onClicked: genDelegate.diffModeToggle(genDelegate.gen.number)
                    }
                    UI.ActionButton {
                        objectName: "keep-" + genDelegate.gen.number
                        visible: genDelegate.canKeep
                        text: genDelegate.compactActions ? "" : genDelegate.kept ? qsTr("Kept") : qsTr("Keep")
                        tip: genDelegate.kept ? qsTr("Stop keeping it, so a cleanup may delete it") : qsTr("Mark it as good: no cleanup in Nixdatifier deletes it")
                        glyph: genDelegate.svg("ic_star")
                        primary: genDelegate.kept
                        accent: UI.Theme.changed
                        onClicked: genDelegate.keepRequested(genDelegate.gen.number, !genDelegate.kept, "")
                    }
                    UI.ActionButton {
                        text: genDelegate.compactActions ? "" : qsTr("Compare with…")
                        tip: qsTr("Compare with another generation")
                        glyph: genDelegate.svg("ic_outline_compare")
                        onClicked: genDelegate.popupMenu(compareMenuComponent)
                    }
                }
                FieldInput {
                    objectName: "keptNote-" + genDelegate.gen.number
                    Layout.fillWidth: true
                    visible: genDelegate.kept && genDelegate.canKeep
                    placeholderText: qsTr("Why keep it? For example: last one before the new kernel")
                    Accessible.name: qsTr("Note for this generation")
                    accent: genDelegate.accentColor
                    textColor: genDelegate.textColor
                    fs: genDelegate.fs
                    readonly property string saved: genDelegate.keptNote
                    onSavedChanged: text = saved
                    Component.onCompleted: text = saved
                    onEditingFinished: if (genDelegate.kept && text.trim() !== saved)
                        genDelegate.keepRequested(genDelegate.gen.number, true, text.trim())
                }
                // The panel opens at once, its list fills in over the next frames.
                Loader {
                    Layout.fillWidth: true
                    Layout.preferredHeight: status === Loader.Ready ? implicitHeight : 120 * genDelegate.fs
                    asynchronous: true
                    // An empty list would claim that nothing changed.
                    active: !genDelegate.awaitingDetails
                    visible: active
                    sourceComponent: PackageList {
                        storePathCache: genDelegate.storePathCache
                        whyCache: genDelegate.whyCache
                        onStorePathRequested: pkg => genDelegate.storePathRequested(pkg)
                        onWhyRequested: (pkg, all) => genDelegate.whyRequested(pkg, all)
                        packages: genDelegate.details.diff || []
                        iconCache: genDelegate.iconCache
                        metaCache: genDelegate.metaCache
                        showPackageIcons: genDelegate.showPackageIcons
                        enableGlow: genDelegate.enableGlow
                        filterEnabled: genDelegate.diffFilterEnabled
                        textColor: genDelegate.textColor
                        accentColor: genDelegate.accentColor
                        fs: genDelegate.fs
                        viewMode: genDelegate.diffViewMode
                        onCopyToClipboard: text => genDelegate.copyToClipboard(text)
                    }
                }
                Disclosure {
                    Layout.fillWidth: true
                    visible: !!genDelegate.configDiff.status && genDelegate.configDiff.status !== "missing"
                    title: qsTr("Configuration changes")
                    TextEdit {
                        width: parent.width
                        readOnly: true
                        selectByMouse: true
                        wrapMode: TextEdit.NoWrap
                        text: genDelegate.configDiff.diff || genDelegate.configDiff.message || qsTr("No configuration changes")
                        color: genDelegate.textColor
                        font.family: UI.Theme.fixedWidthFont.family
                        font.pixelSize: genDelegate.fpx(10)
                    }
                }
            }
        }
    }
    UI.LazyWindow {
        id: detailWindow
        windowName: "generationWindow-" + genDelegate.gen.number
        title: qsTr("Generation #%1 — Nixdatifier").arg(genDelegate.gen.number)
        detailItem: generationContent
    }
    // Made when asked for: "Compare with…" alone has an entry per generation, so
    // menus kept in every row would grow with the square of the list.
    function popupMenu(component) {
        (component.createObject(genDelegate) as Menu).popup();
    }
    Component {
        id: generationMenu
        Menu {
            onClosed: destroy()
            MenuItem {
                text: qsTr("Open in larger window")
                onTriggered: {
                    genDelegate.selectGen(genDelegate.gen.number);
                    detailWindow.open();
                }
            }
            MenuItem {
                text: qsTr("Activate now")
                visible: genDelegate.enableLiveSwitch
                height: visible ? implicitHeight : 0
                enabled: !genDelegate.isBusy
                onTriggered: genDelegate.requestAction(genDelegate.gen.number, "switch")
            }
            MenuItem {
                text: qsTr("Use on next boot")
                enabled: !genDelegate.isBusy
                onTriggered: genDelegate.requestAction(genDelegate.gen.number, "rollback")
            }
            MenuItem {
                text: genDelegate.kept ? qsTr("Stop keeping it") : qsTr("Keep it")
                visible: genDelegate.canKeep
                height: visible ? implicitHeight : 0
                onTriggered: genDelegate.keepRequested(genDelegate.gen.number, !genDelegate.kept, "")
            }
            MenuItem {
                text: qsTr("Delete generation")
                visible: genDelegate.showDeleteButton
                height: visible ? implicitHeight : 0
                enabled: !genDelegate.isBusy && !genDelegate.gen.active && !genDelegate.gen.booted && !genDelegate.kept
                onTriggered: genDelegate.requestAction(genDelegate.gen.number, "delete")
            }
            MenuItem {
                text: qsTr("Compare with…")
                onTriggered: genDelegate.popupMenu(compareMenuComponent)
            }
        }
    }
    Component {
        id: compareMenuComponent
        Menu {
            id: compareMenu
            onClosed: destroy()
            Instantiator {
                model: genDelegate.allGenerations
                delegate: MenuItem {
                    required property var modelData
                    text: "#" + modelData.number
                    enabled: modelData.number !== genDelegate.gen.number
                    onTriggered: genDelegate.compareWithRequested(genDelegate.gen.number, modelData.number)
                }
                onObjectAdded: (index, object) => compareMenu.insertItem(index, object)
                onObjectRemoved: (index, object) => compareMenu.removeItem(object)
            }
        }
    }
}
