import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import "shared" as UI
import "components"

Item {
    id: timelineTab
    property var storePathCache: ({})
    property var whyCache: ({})
    property var generationCounts: ({})
    property var keptGenerations: ({})
    property bool canKeep: true
    signal keepRequested(int genNum, bool keep, string note)
    signal generationCountsRequested(int genNum)
    signal storePathRequested(var pkg)
    signal whyRequested(var pkg, bool all)

    // ── Required properties ───────────────────────────────────────────────────
    // See FullView.uiActive — false while the popup is closed.
    property bool uiActive: true
    property bool enableGlow: true
    property bool enableMotion: true
    property date referenceDate: new Date()
    property var railSegments: []
    Timer {
        interval: 60000
        repeat: true
        running: timelineTab.uiActive && timelineTab.visible
        onTriggered: timelineTab.referenceDate = new Date()
    }
    property bool enableLiveSwitch: true
    property string diffViewMode: "compact"
    required property color accentColor
    required property color timelineColor
    required property color textColor
    required property real fs
    required property bool isLoadingGens
    required property bool isLoadingDetails
    required property bool isBusy
    required property var generations
    required property int selectedGenNum
    required property int bootedGenNum
    required property int activeGenNum
    required property var detailsCache
    required property string diffMode
    required property bool showDeleteButton
    required property bool diffFilterEnabled
    required property var iconCache
    required property var metaCache
    required property bool showPackageIcons
    required property string iconStyle
    required property string iconVariant
    required property var configDiffCache
    required property string activeViewMode

    function fpx(n) {
        return UI.Theme.fontPx(n, fs);
    }

    signal selectGen(int genNum)
    signal collapseGen
    signal requestAction(int genNum, string action)
    signal diffModeToggle(int genNum)
    signal copyToClipboard(string text)
    signal compareWithRequested(int genA, int genB)
    signal compareOpened
    signal refreshRequested
    signal configureRequested
    // Why the list is empty: the doctor checklist (Engine.diagnose).
    property var doctorResult: null
    property bool isDiagnosing: false
    property string doctorReport: ""
    signal diagnoseRequested
    signal toolsRequested

    visible: activeViewMode === "timeline"
    focus: visible
    activeFocusOnTab: true

    // Live free-text filter. Matches against gen number, timestamp, the cached
    // nixos version, the kernel string, and any package name in the diff.
    property string searchText: ""

    // Keyboard navigation. Up/Down moves selection through the filtered list,
    // Enter toggles expand, Delete requests removal, `/` focuses search, Esc clears.
    function moveSelection(delta) {
        const list = timelineTab.filteredGenerations;
        if (list.length === 0)
            return;
        let idx = list.findIndex(g => g.number === timelineTab.selectedGenNum);
        if (idx < 0)
            idx = delta > 0 ? -1 : list.length;
        const next = Math.max(0, Math.min(list.length - 1, idx + delta));
        timelineTab.selectGen(list[next].number);
        genListView.positionViewAtIndex(next, ListView.Contain);
    }
    Keys.onPressed: event => {
        if (timelineSearch.activeFocus)
            return;
        if (event.key === Qt.Key_Down || event.key === Qt.Key_J) {
            timelineTab.moveSelection(1);
            event.accepted = true;
        } else if (event.key === Qt.Key_Up || event.key === Qt.Key_K) {
            timelineTab.moveSelection(-1);
            event.accepted = true;
        } else if (event.key === Qt.Key_Home) {
            if (timelineTab.filteredGenerations.length > 0) {
                timelineTab.selectGen(timelineTab.filteredGenerations[0].number);
                genListView.positionViewAtBeginning();
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_End) {
            const list = timelineTab.filteredGenerations;
            if (list.length > 0) {
                timelineTab.selectGen(list[list.length - 1].number);
                genListView.positionViewAtEnd();
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            if (timelineTab.selectedGenNum > 0) {
                // Toggle by re-selecting (handler in main collapses if same).
                timelineTab.collapseGen();
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Delete && timelineTab.selectedGenNum > 0 && timelineTab.showDeleteButton) {
            timelineTab.requestAction(timelineTab.selectedGenNum, "delete");
            event.accepted = true;
        } else if (event.key === Qt.Key_Slash) {
            timelineSearch.forceActiveFocus();
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape) {
            timelineSearch.text = "";
            event.accepted = true;
        }
    }

    function genMatches(g) {
        const q = timelineTab.searchText.trim().toLowerCase();
        if (!q)
            return true;
        if (("#" + g.number).indexOf(q) !== -1)
            return true;
        if ((g.timestamp || "").toLowerCase().indexOf(q) !== -1)
            return true;
        const d = timelineTab.detailsCache[g.number];
        if (d) {
            if ((d.nixosVer || "").toLowerCase().indexOf(q) !== -1)
                return true;
            if ((d.kernelVer || "").toLowerCase().indexOf(q) !== -1)
                return true;
            if (d.diff) {
                for (let i = 0; i < d.diff.length; i++) {
                    if ((d.diff[i].name || "").toLowerCase().indexOf(q) !== -1)
                        return true;
                }
            }
        }
        return false;
    }

    readonly property var filteredGenerations: {
        if (!timelineTab.searchText.trim())
            return timelineTab.generations;
        return timelineTab.generations.filter(timelineTab.genMatches);
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 4

        // Search bar, with the count inside it and Compare beside it
        RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            spacing: 8
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 32 * timelineTab.fs
                radius: 7
                color: Qt.rgba(1, 1, 1, 0.025)
                border.color: timelineSearch.activeFocus ? Qt.rgba(timelineTab.accentColor.r, timelineTab.accentColor.g, timelineTab.accentColor.b, 0.55) : Qt.rgba(1, 1, 1, 0.10)
                border.width: 1
                Behavior on border.color {
                    ColorAnimation {
                        duration: 110
                    }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 6
                    spacing: 6

                    UI.Icon {
                        source: Qt.resolvedUrl("assets/ic_search.svg")
                        implicitWidth: 12
                        implicitHeight: 12
                        color: UI.Theme.muted
                        isMask: true
                    }
                    TextInput {
                        id: timelineSearch
                        objectName: "generationSearch"
                        Layout.fillWidth: true
                        font.pixelSize: timelineTab.fpx(10)
                        color: timelineTab.textColor
                        clip: true
                        onTextChanged: timelineTab.searchText = text
                        KeyNavigation.priority: KeyNavigation.BeforeItem
                        Keys.onEscapePressed: text = ""

                        Text {
                            anchors.fill: parent
                            visible: timelineSearch.text === ""
                            text: qsTr("Search generations, packages, dates…")
                            color: UI.Theme.faint
                            elide: Text.ElideRight
                            font.pixelSize: timelineTab.fpx(10)
                            verticalAlignment: Text.AlignVCenter
                        }
                    }
                    Text {
                        objectName: "generationCount"
                        visible: timelineSearch.text === "" && timelineTab.generations.length > 0
                        text: qsTr("%1 generations").arg(timelineTab.generations.length)
                        color: UI.Theme.faint
                        font.pixelSize: 10 * timelineTab.fs
                    }
                    // Result count
                    Text {
                        visible: timelineSearch.text !== ""
                        text: qsTr("%1 / %2").arg(timelineTab.filteredGenerations.length).arg(timelineTab.generations.length)
                        color: timelineTab.textColor
                        opacity: 0.45
                        font.pixelSize: timelineTab.fpx(10)
                        font.family: UI.Theme.fixedWidthFont.family
                    }
                    // Clear button
                    Text {
                        visible: timelineSearch.text !== ""
                        text: "×"
                        color: timelineTab.textColor
                        opacity: clearMa.containsMouse ? 0.85 : 0.55
                        font.pixelSize: timelineTab.fpx(13)
                        font.bold: true
                        MouseArea {
                            id: clearMa
                            anchors.fill: parent
                            anchors.margins: -4
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: timelineSearch.text = ""
                        }
                    }
                }
            }
            UI.ActionButton {
                objectName: "openCompareView"
                visible: timelineTab.generations.length > 1
                text: timelineTab.width >= 400 * timelineTab.fs ? qsTr("Compare") : ""
                tip: qsTr("Compare the packages of two generations")
                glyph: Qt.resolvedUrl("assets/ic_outline_compare.svg")
                implicitHeight: 32 * timelineTab.fs
                font.pixelSize: 11 * timelineTab.fs
                onClicked: timelineTab.compareOpened()
            }
        }

        ListView {
            id: genListView
            objectName: "generationList"
            Layout.fillWidth: true
            Layout.fillHeight: true
            model: timelineTab.filteredGenerations
            clip: true
            spacing: 0
            onContentYChanged: timelineTab.updateTravel()
            onContentHeightChanged: Qt.callLater(timelineTab.updateTravel)
            onWidthChanged: Qt.callLater(timelineTab.updateTravel)
            onHeightChanged: Qt.callLater(timelineTab.updateTravel)
            onModelChanged: Qt.callLater(timelineTab.updateTravel)
            onCountChanged: Qt.callLater(timelineTab.updateTravel)
            ScrollBar.vertical: UI.ScrollBar {
                policy: ScrollBar.AsNeeded
            }

            delegate: GenerationDelegate {
                referenceDate: timelineTab.referenceDate
                changeCounts: timelineTab.generationCounts[modelData.number] || null
                kept: timelineTab.keptGenerations[modelData.number] !== undefined
                keptNote: timelineTab.keptGenerations[modelData.number] || ""
                canKeep: timelineTab.canKeep
                onKeepRequested: (genNum, keep, note) => timelineTab.keepRequested(genNum, keep, note)
                storePathCache: timelineTab.storePathCache
                whyCache: timelineTab.whyCache
                onStorePathRequested: pkg => timelineTab.storePathRequested(pkg)
                onWhyRequested: (pkg, all) => timelineTab.whyRequested(pkg, all)
                enableLiveSwitch: timelineTab.enableLiveSwitch
                enableGlow: timelineTab.enableGlow
                enableMotion: timelineTab.enableMotion
                diffViewMode: timelineTab.diffViewMode
                onGeometryChanged: Qt.callLater(timelineTab.updateTravel)
                Component.onCompleted: Qt.callLater(timelineTab.updateTravel)
                Component.onDestruction: Qt.callLater(timelineTab.updateTravel)
                uiActive: timelineTab.uiActive
                width: genListView.width
                gen: modelData
                accentColor: timelineTab.accentColor
                timelineColor: timelineTab.timelineColor
                textColor: timelineTab.textColor
                fs: timelineTab.fs
                selectedGenNum: timelineTab.selectedGenNum
                isLoadingDetails: timelineTab.isLoadingDetails
                isBusy: timelineTab.isBusy
                detailsCache: timelineTab.detailsCache
                diffMode: timelineTab.diffMode
                showDeleteButton: timelineTab.showDeleteButton
                diffFilterEnabled: timelineTab.diffFilterEnabled
                bootedGenNum: timelineTab.bootedGenNum
                iconCache: timelineTab.iconCache
                metaCache: timelineTab.metaCache
                showPackageIcons: timelineTab.showPackageIcons
                iconStyle: timelineTab.iconStyle
                allGenerations: timelineTab.generations
                configDiffCache: timelineTab.configDiffCache

                onSelectGen: n => timelineTab.selectGen(n)
                onCollapseGen: () => timelineTab.collapseGen()
                onRequestAction: (n, a) => timelineTab.requestAction(n, a)
                onDiffModeToggle: n => timelineTab.diffModeToggle(n)
                onCopyToClipboard: t => timelineTab.copyToClipboard(t)
                onCompareWithRequested: (a, b) => timelineTab.compareWithRequested(a, b)
            }
        }
    }

    property point travelStart: Qt.point(0, 0)
    property point travelEnd: Qt.point(0, 0)
    property bool travelAvailable: false
    property real travelProgress: 0
    readonly property color travelColor: {
        const start = UI.Theme.positive, end = UI.Theme.changed;
        const p = Math.max(0, Math.min(1, travelProgress));
        return Qt.rgba(start.r + (end.r - start.r) * p, start.g + (end.g - start.g) * p, start.b + (end.b - start.b) * p, 1);
    }
    onUiActiveChanged: {
        referenceDate = new Date();
        Qt.callLater(updateTravel);
    }
    onVisibleChanged: {
        referenceDate = new Date();
        Qt.callLater(updateTravel);
    }
    onTimelineColorChanged: Qt.callLater(updateTravel)
    onActiveGenNumChanged: Qt.callLater(updateTravel)
    onBootedGenNumChanged: Qt.callLater(updateTravel)
    function updateTravel() {
        // Use actual delegate positions, including expanded cards and filtered lists.
        const nodes = [];
        for (let i = 0; i < genListView.count; ++i) {
            const row = genListView.itemAtIndex(i) as GenerationDelegate;
            if (!row)
                continue;
            const point = row.mapToItem(genListView, row.nodeX, row.nodeY);
            nodes.push({
                x: point.x,
                y: point.y,
                color: row.statusColor,
                top: point.y - row.nodeY,
                bottom: point.y - row.nodeY + row.height
            });
            if (uiActive && visible && point.y - row.nodeY < genListView.height && point.y - row.nodeY + row.height > 0)
                generationCountsRequested(row.gen.number);
        }
        const segments = [];
        if (nodes.length) {
            const first = nodes[0], last = nodes[nodes.length - 1];
            segments.push({
                x: first.x,
                y: first.top,
                endY: first.y,
                startColor: UI.Theme.wash(first.color, .18),
                endColor: UI.Theme.wash(first.color, .7)
            });
            for (let i = 1; i < nodes.length; ++i) {
                const a = nodes[i - 1], b = nodes[i];
                segments.push({
                    x: a.x,
                    y: a.y,
                    endY: b.y,
                    startColor: UI.Theme.wash(a.color, .7),
                    endColor: UI.Theme.wash(b.color, .7)
                });
            }
            segments.push({
                x: last.x,
                y: last.y,
                endY: last.bottom,
                startColor: UI.Theme.wash(last.color, .7),
                endColor: UI.Theme.wash(last.color, 0)
            });
        }
        railSegments = segments;
        let boot = -1, next = -1;
        for (let i = 0; i < filteredGenerations.length; ++i) {
            if (filteredGenerations[i].number === bootedGenNum)
                boot = i;
            if (filteredGenerations[i].number === activeGenNum)
                next = i;
        }
        const a = boot >= 0 ? (genListView.itemAtIndex(boot) as GenerationDelegate) : null;
        const b = next >= 0 ? (genListView.itemAtIndex(next) as GenerationDelegate) : null;
        if (!a || !b || boot === next) {
            travelAvailable = false;
            return;
        }
        const pa = a.mapToItem(genListView, a.nodeX, a.nodeY);
        const pb = b.mapToItem(genListView, b.nodeX, b.nodeY);
        travelStart = pa;
        travelEnd = pb;
        // Keep traveling through the clipped edge when one endpoint is offscreen.
        // Assign once so scrolling/resizing doesn't restart the animation each frame.
        travelAvailable = Math.max(pa.y, pb.y) >= 0 && Math.min(pa.y, pb.y) <= genListView.height;
    }
    Item {
        parent: genListView
        anchors.fill: parent
        z: -1
        Repeater {
            model: timelineTab.railSegments
            Rectangle {
                required property var modelData
                x: modelData.x - 1
                y: modelData.y
                width: 2
                height: Math.max(0, modelData.endY - modelData.y)
                gradient: Gradient {
                    id: segmentGradient
                    GradientStop {
                        position: 0
                        color: modelData.startColor
                    }
                    GradientStop {
                        position: 1
                        color: modelData.endColor
                    }
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 6
                    height: parent.height
                    gradient: segmentGradient
                    opacity: .08
                    visible: timelineTab.enableGlow
                }
            }
        }
    }
    Rectangle {
        objectName: "travelingMarker"
        parent: genListView
        z: 5
        visible: timelineTab.travelAvailable && timelineTab.uiActive && timelineTab.visible
        x: timelineTab.travelStart.x - 4
        y: timelineTab.travelStart.y + (timelineTab.travelEnd.y - timelineTab.travelStart.y) * timelineTab.travelProgress - 4
        width: 8
        height: 8
        radius: 4
        color: timelineTab.travelColor
        Rectangle {
            anchors.centerIn: parent
            visible: timelineTab.enableGlow
            width: 20
            height: 20
            radius: 10
            color: UI.Theme.wash(timelineTab.travelColor, .08)
            border.color: UI.Theme.wash(timelineTab.travelColor, .6)
        }
        Rectangle {
            anchors.centerIn: parent
            visible: timelineTab.enableGlow
            width: 28
            height: 28
            radius: 14
            color: UI.Theme.wash(timelineTab.travelColor, .035)
        }
    }
    // One trip to the next boot and back, then a rest: a loop without end would
    // redraw the window at full frame rate for as long as it is open.
    readonly property bool travelWanted: uiActive && visible && enableMotion && travelAvailable
    onTravelWantedChanged: {
        travelRest.stop();
        if (travelWanted) {
            travelTrip.restart();
        } else {
            travelTrip.stop();
            travelProgress = 0;
        }
    }
    Timer {
        id: travelRest
        interval: 6000
        onTriggered: if (timelineTab.travelWanted)
            travelTrip.restart()
    }
    SequentialAnimation {
        id: travelTrip
        onFinished: travelRest.restart()
        NumberAnimation {
            target: timelineTab
            property: "travelProgress"
            from: 0
            to: 1
            duration: 1400
            easing.type: Easing.InOutSine
        }
        PauseAnimation {
            duration: 300
        }
        NumberAnimation {
            target: timelineTab
            property: "travelProgress"
            from: 1
            to: 0
            duration: 1400
            easing.type: Easing.InOutSine
        }
    }

    // Loading spinner
    UI.Flake {
        anchors.centerIn: parent
        visible: timelineTab.isLoadingGens && timelineTab.generations.length === 0
        width: 64
        height: 64
        working: visible && timelineTab.uiActive
        motion: timelineTab.enableMotion
        style: timelineTab.iconStyle
        variant: timelineTab.iconVariant
        accent: timelineTab.accentColor
    }

    Rectangle {
        objectName: "emptyTimelineRail"
        parent: genListView
        x: 13
        y: 10
        width: 2
        height: Math.min(parent.height - y, Math.max(64, emptyState.implicitHeight + 16))
        visible: emptyScroll.visible
        gradient: Gradient {
            GradientStop {
                position: 0
                color: UI.Theme.wash(UI.Theme.changed, .6)
            }
            GradientStop {
                position: .3
                color: UI.Theme.wash(UI.Theme.positive, .45)
            }
            GradientStop {
                position: 1
                color: UI.Theme.wash(timelineTab.timelineColor, .18)
            }
        }
    }

    // Keep the rail present even when a search has no matching generations.
    // No generations at all: say what was checked, with a fix for each failure.
    UI.ScrollView {
        id: emptyScroll
        objectName: "emptyTimeline"
        parent: genListView
        anchors.fill: parent
        anchors.topMargin: 30
        readonly property bool noGenerations: timelineTab.generations.length === 0 && !timelineTab.isLoadingGens
        readonly property bool noMatches: timelineTab.generations.length > 0 && timelineTab.filteredGenerations.length === 0 && timelineTab.searchText.trim() !== ""
        visible: noGenerations || noMatches
        clip: true
        contentWidth: availableWidth
        Column {
            id: emptyState
            x: Math.round((emptyScroll.availableWidth - width) / 2)
            spacing: 8
            width: Math.max(0, emptyScroll.availableWidth - 58)
            Text {
                width: parent.width
                text: emptyScroll.noMatches ? qsTr("No matching generations.") : qsTr("No generations found.")
                color: UI.Theme.muted
                font.pixelSize: 12 * timelineTab.fs
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            Text {
                width: parent.width
                text: emptyScroll.noMatches ? qsTr("Try a generation number, package, or date.") : qsTr("Below is what was checked and how to fix what failed.")
                color: UI.Theme.muted
                font.pixelSize: 11 * timelineTab.fs
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }
            RowLayout {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 8
                UI.ActionButton {
                    visible: emptyScroll.noMatches
                    objectName: "clearGenerationSearch"
                    text: qsTr("Clear search")
                    flatStyle: true
                    font.pixelSize: 10 * timelineTab.fs
                    onClicked: timelineSearch.text = ""
                }
                UI.ActionButton {
                    visible: !emptyScroll.noMatches
                    text: qsTr("Refresh")
                    onClicked: timelineTab.refreshRequested()
                }
                UI.ActionButton {
                    visible: !emptyScroll.noMatches
                    text: qsTr("Configure…")
                    onClicked: timelineTab.configureRequested()
                }
            }
            Item {
                width: 1
                height: 6
                visible: diagnosis.visible
            }
            Diagnosis {
                id: diagnosis
                objectName: "timelineDiagnosis"
                width: parent.width
                wanted: emptyScroll.noGenerations && timelineTab.visible
                result: timelineTab.doctorResult
                busy: timelineTab.isDiagnosing
                report: timelineTab.doctorReport
                fs: timelineTab.fs
                textColor: timelineTab.textColor
                accentColor: timelineTab.accentColor
                onRunRequested: timelineTab.diagnoseRequested()
                onCopyRequested: text => timelineTab.copyToClipboard(text)
                onActionRequested: action => action === "tools" ? timelineTab.toolsRequested() : timelineTab.configureRequested()
            }
        }
    }
}
