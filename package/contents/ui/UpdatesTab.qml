import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "shared" as UI
import "components"

Item {
    id: root
    property bool enableGlow: true
    property bool enableMotion: true
    property var storePathCache: ({})
    property var whyCache: ({})
    signal storePathRequested(var pkg)
    signal whyRequested(var pkg, bool all)
    property bool uiActive: true
    required property string activeViewMode
    required property color accentColor
    required property color textColor
    required property real fs
    required property bool isCheckingFlake
    required property var flakeUpdates
    required property string lastFlakeCheckTime
    required property var dryRunCache
    property var releaseNotesCache: ({})
    required property bool isDryRunning
    required property string iconStyle
    property bool isBusy: false
    property var iconCache: ({})
    property var metaCache: ({})
    property bool showPackageIcons: true
    property var openPreviews: ({})
    // Download size (MiB) above which a preview warns; 0 turns it off.
    property int previewWarnMiB: 2048
    // One line with what an update costs, from the preview's summary:
    // "↓ 1.2 GB download · 3.4 GB unpacked · 38 to build".
    function costText(summary) {
        if (!summary)
            return "";
        const parts = [];
        if (summary.downloadBytes > 0)
            parts.push(qsTr("↓ %1 download").arg(UI.Theme.formatBytes(summary.downloadBytes)));
        else if (summary.downloadBytes < 0 && summary.toFetch > 0)
            parts.push(summary.toFetch === 1 ? qsTr("↓ 1 path to fetch") : qsTr("↓ %1 paths to fetch").arg(summary.toFetch));
        // Before the unpacked size: on a narrow card the build count is what must stay visible.
        if (summary.toBuild > 0)
            parts.push(qsTr("%1 to build").arg(summary.toBuild));
        if (summary.unpackedBytes > 0)
            parts.push(qsTr("%1 unpacked").arg(UI.Theme.formatBytes(summary.unpackedBytes)));
        return parts.length ? parts.join("  ·  ") : qsTr("Nothing to download or build");
    }
    // Known vulnerabilities an update would fix or introduce (Engine.cveDeltaCache).
    property var cveStatus: null
    property var cveDeltaCache: ({})
    property bool isScanningCve: false
    readonly property bool cveAvailable: !!cveStatus && cveStatus.scanner !== ""
    signal cveDeltaRequested(string inputName)
    function cveCountText(counts) {
        const parts = [];
        for (const [key, label] of [["critical", qsTr("%1 critical")], ["high", qsTr("%1 high")], ["medium", qsTr("%1 medium")], ["low", qsTr("%1 low")], ["unknown", qsTr("%1 without a score")]])
            if (counts && counts[key])
                parts.push(label.arg(counts[key]));
        return parts.join(", ");
    }
    function distinctIds(entries) {
        return new Set((entries || []).map(e => e.id)).size;
    }
    function cveDeltaText(delta) {
        const fixed = distinctIds(delta.fixed), introduced = distinctIds(delta.introduced);
        const fixedText = fixed === 1 ? qsTr("fixes 1 known vulnerability (%1)").arg(cveCountText(delta.fixedCounts)) : fixed ? qsTr("fixes %1 known vulnerabilities (%2)").arg(fixed).arg(cveCountText(delta.fixedCounts)) : qsTr("fixes no known vulnerabilities");
        const newText = introduced ? qsTr("introduces %1 (%2)").arg(introduced).arg(cveCountText(delta.introducedCounts)) : qsTr("introduces none");
        return qsTr("This update %1 and %2.").arg(fixedText).arg(newText);
    }
    // CveList rows: one per package, its CVEs as chips.
    function cveDeltaPackages(entries) {
        const byPackage = {};
        const order = [];
        for (const e of entries || []) {
            const key = e.package + "\n" + e.fromVersion + "\n" + e.toVersion;
            if (!byPackage[key]) {
                byPackage[key] = {
                    name: e.package,
                    version: e.fromVersion === e.toVersion ? qsTr("%1, rebuilt").arg(e.toVersion) : e.fromVersion ? e.fromVersion + " → " + e.toVersion : qsTr("%1, new").arg(e.toVersion),
                    cves: []
                };
                order.push(key);
            }
            byPackage[key].cves.push(e);
        }
        return order.map(k => byPackage[k]);
    }
    function overWarnSize(summary) {
        return !!summary && previewWarnMiB > 0 && summary.downloadBytes > previewWarnMiB * 1048576;
    }
    signal dryRunRequested(string inputName, string overrideRef)
    signal releaseNotesRequested(string inputName, bool force)
    signal updateInputRequested(string inputName)
    signal updateInputsRequested(var inputNames)
    signal ignoreInputRequested(string inputName)
    signal resumeInputRequested(string inputName)
    signal ignoreInputsRequested(var inputNames)
    signal resumeInputsRequested(var inputNames)
    property var skippedInputs: []
    property var pendingInputs: []
    property var failedInputs: []
    property string inputList: ""
    signal inputListSaved(string text)
    property var upToDateInputs: []
    signal checkRequested
    // Before the first successful check: what stands in the way (Engine.diagnose).
    property var doctorResult: null
    property bool isDiagnosing: false
    property string doctorReport: ""
    signal diagnoseRequested
    signal configureRequested
    signal toolsRequested
    // One shared pulse for every card that is waiting on the running check; it only runs while checking.
    property real pulse: 1
    SequentialAnimation on pulse {
        running: root.isCheckingFlake && root.uiActive && root.visible
        loops: Animation.Infinite
        onRunningChanged: if (!running)
            root.pulse = 1
        NumberAnimation {
            to: 0.55
            duration: 700
            easing.type: Easing.InOutSine
        }
        NumberAnimation {
            to: 1
            duration: 700
            easing.type: Easing.InOutSine
        }
    }
    signal copyToClipboard(string text)
    visible: activeViewMode === "updates"
    property var updatingInputs: []
    property var selected: ({})
    readonly property var selectedNames: flakeUpdates.map(u => u.input).filter(name => !!selected[name])
    onFlakeUpdatesChanged: {
        // drop ticks for inputs that are no longer pending
        const names = new Set(flakeUpdates.map(u => u.input));
        const stale = Object.keys(selected).filter(name => !names.has(name));
        if (stale.length === 0)
            return;
        const next = Object.assign({}, selected);
        stale.forEach(name => delete next[name]);
        selected = next;
    }
    function setSelected(name, on) {
        const next = Object.assign({}, selected);
        next[name] = on;
        selected = next;
    }
    function togglePreview(input) {
        const next = Object.assign({}, openPreviews);
        next[input.input] = !next[input.input];
        openPreviews = next;
        if (next[input.input])
            releaseNotesRequested(input.input, false);
        if (next[input.input] && input.overrideRef && !dryRunCache[input.input])
            dryRunRequested(input.input, input.overrideRef);
    }
    UI.ScrollView {
        id: scroll
        objectName: "updatesScroll"
        anchors.fill: parent
        gutter: 12
        clip: true
        contentWidth: availableWidth
        ColumnLayout {
            width: scroll.availableWidth
            spacing: 0
            RowLayout {
                objectName: "updatesHeader"
                Layout.fillWidth: true
                Layout.bottomMargin: 12
                spacing: 9
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Text {
                        objectName: "updatesTitle"
                        Layout.fillWidth: true
                        text: root.flakeUpdates.length === 0 ? qsTr("Flake inputs") : root.flakeUpdates.length === 1 ? qsTr("1 update available") : qsTr("%1 updates available").arg(root.flakeUpdates.length)
                        color: root.textColor
                        font.pixelSize: 13 * root.fs
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                    }
                    Text {
                        Layout.fillWidth: true
                        text: root.isCheckingFlake ? qsTr("Checking…") : root.lastFlakeCheckTime !== "" ? qsTr("Checked %1").arg(root.lastFlakeCheckTime) : qsTr("Not checked yet")
                        color: UI.Theme.faint
                        font.pixelSize: 10 * root.fs
                        elide: Text.ElideRight
                    }
                }
                UI.ActionButton {
                    objectName: "hideSelected"
                    visible: root.selectedNames.length > 0
                    glyph: "view-hidden"
                    flatStyle: true
                    tip: qsTr("Stop checking the selected inputs")
                    implicitHeight: 29 * root.fs
                    enabled: !root.isBusy
                    onClicked: {
                        const names = root.selectedNames;
                        root.selected = ({});
                        root.ignoreInputsRequested(names);
                    }
                }
                UI.ActionButton {
                    objectName: "checkUpdates"
                    text: qsTr("Check")
                    tip: qsTr("Check the flake inputs for updates")
                    glyph: "view-refresh"
                    flatStyle: root.flakeUpdates.length > 0
                    implicitHeight: 29 * root.fs
                    font.pixelSize: 11 * root.fs
                    enabled: !root.isCheckingFlake && !root.isBusy
                    onClicked: root.checkRequested()
                }
                // Everything, or just what is ticked.
                UI.ActionButton {
                    objectName: "updateSelected"
                    visible: root.flakeUpdates.length > 1
                    text: root.selectedNames.length ? qsTr("Update %1 selected").arg(root.selectedNames.length) : qsTr("Update all")
                    glyph: Qt.resolvedUrl("assets/ic_outline_updates.svg")
                    primary: true
                    accent: UI.Theme.positive
                    implicitHeight: 29 * root.fs
                    font.pixelSize: 11 * root.fs
                    enabled: !root.isBusy && !root.isCheckingFlake
                    onClicked: {
                        const names = root.selectedNames.length ? root.selectedNames : root.flakeUpdates.map(u => u.input);
                        root.selected = ({});
                        root.updateInputsRequested(names);
                    }
                }
            }
            Repeater {
                model: root.flakeUpdates
                Item {
                    id: card
                    required property var modelData
                    readonly property var entry: root.dryRunCache[modelData.input] || null
                    readonly property var summary: entry && entry.status === "ok" && entry.summary ? entry.summary : null
                    readonly property bool localBuilds: !!summary && summary.toBuild > 0
                    readonly property bool largeDownload: root.overWarnSize(summary)
                    // Only the comparison for this very preview (the same evaluated system).
                    readonly property var cveDelta: {
                        const d = root.cveDeltaCache[modelData.input];
                        return d && summary && entry.toplevel && d.toplevel === entry.toplevel ? d : null;
                    }
                    readonly property string dates: modelData.oldDate && modelData.newDate ? modelData.oldDate + " → " + modelData.newDate : modelData.newDate || ""
                    readonly property bool cveDeltaOk: !!cveDelta && cveDelta.status === "ok"
                    readonly property bool opened: !!root.openPreviews[modelData.input]
                    readonly property bool updating: root.updatingInputs.indexOf(modelData.input) >= 0
                    Layout.fillWidth: true
                    Layout.bottomMargin: 6
                    implicitHeight: detailWindow.opened ? 58 : contents.implicitHeight + 16
                    UI.LazyWindow {
                        id: detailWindow
                        windowName: "updateWindow-" + card.modelData.input
                        title: qsTr("Update: %1 — Nixdatifier").arg(card.modelData.input)
                        detailItem: cardSurface
                    }
                    Rectangle {
                        id: cardSurface
                        opacity: root.isCheckingFlake ? root.pulse : 1
                        width: card.width
                        implicitHeight: contents.implicitHeight + 16
                        height: implicitHeight
                        radius: 9
                        color: UI.Theme.card
                        border.color: UI.Theme.line
                        ColumnLayout {
                            id: contents
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 10
                            anchors.topMargin: 8
                            spacing: 0
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                Item {
                                    Layout.fillWidth: true
                                    // Grow with the text (the date line, larger fonts) so nothing spills out of the card.
                                    implicitHeight: Math.max(29 * root.fs, cardInfo.implicitHeight)
                                    // Declared first so the checkbox above it in z-order keeps its own clicks.
                                    MouseArea {
                                        objectName: "toggle-" + card.modelData.input
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.togglePreview(card.modelData)
                                    }
                                    RowLayout {
                                        anchors.fill: parent
                                        spacing: 10
                                        UI.CheckMark {
                                            visible: root.flakeUpdates.length > 1
                                            accent: UI.Theme.positive
                                            objectName: "select-" + card.modelData.input
                                            checked: !!root.selected[card.modelData.input]
                                            enabled: !root.isBusy
                                            onToggled: root.setSelected(card.modelData.input, checked)
                                            Accessible.name: qsTr("Select %1 for update").arg(card.modelData.input)
                                        }
                                        GridLayout {
                                            id: cardInfo
                                            readonly property bool oneLine: width >= 330 * root.fs
                                            Layout.fillWidth: true
                                            columns: oneLine ? 2 : 1
                                            columnSpacing: 12
                                            rowSpacing: 4
                                            Text {
                                                // The same width in every card, so revisions line up.
                                                Layout.fillWidth: !cardInfo.oneLine
                                                Layout.preferredWidth: cardInfo.oneLine ? 120 * root.fs : -1
                                                Layout.maximumWidth: cardInfo.oneLine ? 120 * root.fs : Infinity
                                                text: card.modelData.input
                                                color: root.textColor
                                                font.pixelSize: 12 * root.fs
                                                font.weight: Font.Medium
                                                elide: Text.ElideRight
                                            }
                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 5
                                                visible: !card.updating
                                                Text {
                                                    Layout.maximumWidth: 70 * root.fs
                                                    text: card.modelData.oldRev
                                                    color: UI.Theme.faint
                                                    font.family: UI.Theme.fixedWidthFont.family
                                                    font.pixelSize: 10 * root.fs
                                                    elide: Text.ElideRight
                                                }
                                                Text {
                                                    text: "→"
                                                    color: UI.Theme.faint
                                                    font.pixelSize: 11 * root.fs
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: root.isCheckingFlake ? qsTr("checking latest…") : card.modelData.newRev + (card.dates !== "" ? "  ·  " + card.dates : "")
                                                    color: root.accentColor
                                                    font.family: UI.Theme.fixedWidthFont.family
                                                    font.pixelSize: 10 * root.fs
                                                    elide: Text.ElideRight
                                                }
                                            }
                                            RowLayout {
                                                objectName: "cost-" + card.modelData.input
                                                Layout.columnSpan: cardInfo.columns
                                                Layout.fillWidth: true
                                                spacing: 5
                                                visible: !card.updating && !!card.summary
                                                UI.Icon {
                                                    visible: card.localBuilds || card.largeDownload
                                                    source: Qt.resolvedUrl("assets/ic_warning.svg")
                                                    implicitWidth: 10 * root.fs
                                                    implicitHeight: 10 * root.fs
                                                    isMask: true
                                                    color: UI.Theme.changed
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: root.costText(card.summary)
                                                    color: card.localBuilds || card.largeDownload ? UI.Theme.changed : UI.Theme.faint
                                                    font.pixelSize: 10 * root.fs
                                                    elide: Text.ElideRight
                                                }
                                            }
                                            Text {
                                                visible: card.updating
                                                text: qsTr("Updating input…")
                                                color: UI.Theme.positive
                                                font.pixelSize: 10 * root.fs
                                            }
                                        }
                                    }
                                }
                                RowLayout {
                                    spacing: 3
                                    UI.ActionButton {
                                        objectName: "update-" + card.modelData.input
                                        text: root.width >= 400 * root.fs ? qsTr("Update") : ""
                                        glyph: Qt.resolvedUrl("assets/ic_outline_updates.svg")
                                        implicitHeight: 27 * root.fs
                                        font.pixelSize: 11 * root.fs
                                        tip: qsTr("Update only %1").arg(card.modelData.input)
                                        accent: UI.Theme.positive
                                        primary: true
                                        enabled: !root.isBusy
                                        onClicked: root.updateInputRequested(card.modelData.input)
                                    }
                                    UI.DisclosureButton {
                                        objectName: "disclose-" + card.modelData.input
                                        expanded: card.opened
                                        enableMotion: root.uiActive
                                        tip: card.opened ? qsTr("Hide details") : qsTr("What changes, and more actions")
                                        onClicked: root.togglePreview(card.modelData)
                                    }
                                }
                            }
                            // Built while open only, so a list of closed cards stays light.
                            Loader {
                                Layout.fillWidth: true
                                Layout.topMargin: active ? 10 : 0
                                active: card.opened
                                visible: active
                                sourceComponent: ColumnLayout {
                                    spacing: 10
                                    Flow {
                                        Layout.fillWidth: true
                                        spacing: 4
                                        UI.ActionButton {
                                            objectName: "source-" + card.modelData.input
                                            text: qsTr("Source")
                                            glyph: "go-up-right"
                                            flatStyle: true
                                            font.pixelSize: 11 * root.fs
                                            tip: qsTr("Open source repository")
                                            enabled: /^https?:\/\//i.test(card.modelData.url || "")
                                            onClicked: Qt.openUrlExternally(card.modelData.url)
                                        }
                                        UI.ActionButton {
                                            objectName: "openUpdate-" + card.modelData.input
                                            visible: !detailWindow.opened
                                            text: qsTr("Larger window")
                                            glyph: Qt.resolvedUrl("assets/ic_outline_box.svg")
                                            flatStyle: true
                                            font.pixelSize: 11 * root.fs
                                            tip: qsTr("Open in larger window")
                                            onClicked: detailWindow.open()
                                        }
                                        UI.ActionButton {
                                            objectName: "ignore-" + card.modelData.input
                                            text: qsTr("Stop checking")
                                            glyph: "view-hidden"
                                            flatStyle: true
                                            font.pixelSize: 11 * root.fs
                                            tip: qsTr("Stop checking %1").arg(card.modelData.input)
                                            onClicked: root.ignoreInputRequested(card.modelData.input)
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        implicitHeight: 1
                                        color: "#08ffffff"
                                    }
                                    ReleaseNotes {
                                        objectName: "notes-" + card.modelData.input
                                        visible: !!entry
                                        Layout.fillWidth: true
                                        entry: root.releaseNotesCache[card.modelData.input] || null
                                        enableMotion: root.enableMotion && root.uiActive
                                        fs: root.fs
                                        textColor: root.textColor
                                        accentColor: root.accentColor
                                        onRetryRequested: root.releaseNotesRequested(card.modelData.input, true)
                                    }
                                    Rectangle {
                                        visible: !!root.releaseNotesCache[card.modelData.input]
                                        Layout.fillWidth: true
                                        implicitHeight: 1
                                        color: "#08ffffff"
                                    }
                                    UI.Loading {
                                        objectName: "previewLoading-" + card.modelData.input
                                        visible: !!card.entry && card.entry.status === "loading"
                                        Layout.fillWidth: true
                                        text: card.entry && card.entry.queued ? qsTr("Waiting for the preview before this one…") : qsTr("Evaluating package changes…")
                                        accent: root.accentColor
                                        motion: root.enableMotion && root.uiActive
                                        fs: root.fs
                                    }
                                    Notice {
                                        objectName: "localBuilds-" + card.modelData.input
                                        visible: card.localBuilds || card.largeDownload
                                        Layout.fillWidth: true
                                        emphasis: true
                                        glyph: "ic_warning"
                                        tone: UI.Theme.changed
                                        fs: root.fs
                                        text: !card.summary ? "" : [!card.localBuilds ? "" : card.summary.toBuild === 1 ? qsTr("1 derivation must be built locally: the binary cache has no build for it yet, so this update can take a while.") : qsTr("%1 derivations must be built locally: the binary cache has no build for them yet, so this update can take a while. Packages marked “build” are among them.").arg(card.summary.toBuild), !card.largeDownload ? "" : qsTr("Large download: %1, above your %2 warning threshold.").arg(UI.Theme.formatBytes(card.summary.downloadBytes)).arg(UI.Theme.formatBytes(root.previewWarnMiB * 1048576))].filter(t => t !== "").join("\n")
                                    }
                                    ColumnLayout {
                                        objectName: "cveDelta-" + card.modelData.input
                                        Layout.fillWidth: true
                                        visible: root.cveAvailable && !!card.summary && !!card.entry.toplevel
                                        spacing: 7
                                        Text {
                                            visible: !!card.cveDelta && card.cveDelta.status === "loading"
                                            Layout.fillWidth: true
                                            text: root.cveStatus && root.cveStatus.scanned ? qsTr("Comparing known vulnerabilities (CVEs)…") : qsTr("Scanning the running system for known vulnerabilities first. The first scan downloads the NVD database, which takes a few minutes…")
                                            color: root.accentColor
                                            font.pixelSize: 11 * root.fs
                                            wrapMode: Text.Wrap
                                        }
                                        Notice {
                                            objectName: "cveDeltaSummary-" + card.modelData.input
                                            Layout.fillWidth: true
                                            visible: card.cveDeltaOk
                                            emphasis: card.cveDeltaOk && card.cveDelta.introduced.length > 0
                                            glyph: card.cveDeltaOk && card.cveDelta.introduced.length > 0 ? "ic_warning" : card.cveDeltaOk && card.cveDelta.fixed.length > 0 ? "ic_check" : "ic_info"
                                            tone: card.cveDeltaOk && card.cveDelta.introduced.length > 0 ? UI.Theme.changed : card.cveDeltaOk && card.cveDelta.fixed.length > 0 ? UI.Theme.positive : UI.Theme.faint
                                            fs: root.fs
                                            text: card.cveDeltaOk ? root.cveDeltaText(card.cveDelta) : ""
                                        }
                                        Text {
                                            visible: card.cveDeltaOk && card.cveDelta.fixed.length > 0
                                            text: qsTr("Fixed")
                                            color: UI.Theme.positive
                                            font.pixelSize: 10 * root.fs
                                        }
                                        CveList {
                                            Layout.fillWidth: true
                                            visible: card.cveDeltaOk && card.cveDelta.fixed.length > 0
                                            packages: card.cveDeltaOk ? root.cveDeltaPackages(card.cveDelta.fixed) : []
                                            resolved: true
                                            limit: 5
                                            fs: root.fs
                                            textColor: root.textColor
                                        }
                                        Text {
                                            visible: card.cveDeltaOk && card.cveDelta.introduced.length > 0
                                            text: qsTr("Introduced")
                                            color: UI.Theme.changed
                                            font.pixelSize: 10 * root.fs
                                        }
                                        CveList {
                                            Layout.fillWidth: true
                                            visible: card.cveDeltaOk && card.cveDelta.introduced.length > 0
                                            packages: card.cveDeltaOk ? root.cveDeltaPackages(card.cveDelta.introduced) : []
                                            limit: 5
                                            fs: root.fs
                                            textColor: root.textColor
                                        }
                                        Text {
                                            visible: !!card.cveDelta && card.cveDelta.status === "error"
                                            Layout.fillWidth: true
                                            wrapMode: Text.Wrap
                                            text: card.cveDelta && card.cveDelta.errorMsg ? card.cveDelta.errorMsg : ""
                                            color: UI.Theme.negative
                                            font.pixelSize: 11 * root.fs
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            visible: !card.cveDelta || card.cveDelta.status === "error"
                                            spacing: 8
                                            UI.ActionButton {
                                                objectName: "cveCompare-" + card.modelData.input
                                                text: card.cveDelta ? qsTr("Try again") : qsTr("Compare known vulnerabilities")
                                                enabled: !root.isScanningCve
                                                onClicked: root.cveDeltaRequested(card.modelData.input)
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                visible: !card.cveDelta
                                                text: qsTr("Scans the running system with vulnix first; the first scan downloads the NVD database (a few minutes).")
                                                color: UI.Theme.muted
                                                font.pixelSize: 10 * root.fs
                                                wrapMode: Text.Wrap
                                            }
                                        }
                                    }
                                    UI.ActionButton {
                                        visible: !card.entry && !!card.modelData.overrideRef
                                        text: qsTr("Preview changes")
                                        enabled: !root.isDryRunning
                                        onClicked: root.dryRunRequested(card.modelData.input, card.modelData.overrideRef)
                                    }
                                    Text {
                                        visible: !!card.entry && card.entry.status === "error"
                                        Layout.fillWidth: true
                                        wrapMode: Text.WrapAnywhere
                                        text: card.entry ? card.entry.errorMsg || "" : ""
                                        color: UI.Theme.negative
                                        font.pixelSize: 11 * root.fs
                                    }
                                    UI.ActionButton {
                                        visible: !!card.entry && card.entry.status === "error"
                                        text: qsTr("Retry preview")
                                        enabled: !root.isDryRunning
                                        onClicked: root.dryRunRequested(card.modelData.input, card.modelData.overrideRef)
                                    }
                                    PackageList {
                                        storePathCache: root.storePathCache
                                        whyCache: root.whyCache
                                        onStorePathRequested: pkg => root.storePathRequested(pkg)
                                        onWhyRequested: (pkg, all) => root.whyRequested(pkg, all)
                                        visible: !!card.entry && card.entry.status === "ok"
                                        Layout.fillWidth: true
                                        packages: card.entry ? card.entry.packages || [] : []
                                        iconCache: root.iconCache
                                        metaCache: root.metaCache
                                        fs: root.fs
                                        textColor: root.textColor
                                        accentColor: root.accentColor
                                        showPackageIcons: root.showPackageIcons
                                        enableGlow: root.enableGlow
                                        onCopyToClipboard: text => root.copyToClipboard(text)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Text {
                visible: !root.flakeUpdates.length
                Layout.fillWidth: true
                Layout.topMargin: 25
                Layout.bottomMargin: 25
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: root.isCheckingFlake ? qsTr("Checking upstream inputs…") : root.lastFlakeCheckTime ? qsTr("Everything is up to date.") : updatesDiagnosis.visible && updatesDiagnosis.result ? qsTr("Nothing to check yet. This is what stands in the way:") : qsTr("Configure a flake directory or check for updates.")
                color: UI.Theme.muted
                font.pixelSize: 12 * root.fs
            }
            Diagnosis {
                id: updatesDiagnosis
                objectName: "updatesDiagnosis"
                Layout.fillWidth: true
                Layout.bottomMargin: 18
                // Only the problems: a healthy system before its first check needs no checklist.
                onlyProblems: true
                wanted: root.visible && !root.flakeUpdates.length && !root.isCheckingFlake && root.lastFlakeCheckTime === ""
                result: root.doctorResult
                busy: root.isDiagnosing
                report: root.doctorReport
                fs: root.fs
                textColor: root.textColor
                accentColor: root.accentColor
                onRunRequested: root.diagnoseRequested()
                onCopyRequested: text => root.copyToClipboard(text)
                onActionRequested: action => action === "tools" ? root.toolsRequested() : root.configureRequested()
            }
            InputSection {
                objectName: "upToDateSection"
                mode: "hide"
                title: qsTr("No updates")
                entries: root.upToDateInputs
                fs: root.fs
                accentColor: root.accentColor
                uiActive: root.uiActive
                onActionRequested: name => root.ignoreInputRequested(name)
                onBulkActionRequested: names => root.ignoreInputsRequested(names)
            }
            InputSection {
                objectName: "hiddenSection"
                mode: "resume"
                title: qsTr("Ignored")
                entries: root.skippedInputs.map(n => ({
                            input: n,
                            detail: qsTr("on your input list")
                        }))
                pendingInputs: root.pendingInputs
                failedInputs: root.failedInputs
                fs: root.fs
                accentColor: root.accentColor
                uiActive: root.uiActive
                onActionRequested: name => root.resumeInputRequested(name)
                onBulkActionRequested: names => root.resumeInputsRequested(names)
            }
            UI.ActionButton {
                objectName: "inputListButton"
                text: qsTr("Ignored inputs…")
                flatStyle: true
                glyph: "document-edit"
                tip: qsTr("Edit the list of ignored inputs")
                implicitHeight: 29 * root.fs
                font.pixelSize: 11 * root.fs
                onClicked: listPopup.opened ? listPopup.close() : listPopup.open()
                Popup {
                    id: listPopup
                    objectName: "inputListPopup"
                    parent: root
                    width: Math.min(420, root.width - 24)
                    x: Math.round((root.width - width) / 2)
                    y: 40
                    padding: 13
                    modal: false
                    focus: true
                    closePolicy: Popup.CloseOnEscape
                    onAboutToShow: listEdit.text = root.inputList.split(/[,\s]+/).filter(n => n !== "").join("\n")
                    background: Rectangle {
                        color: UI.Theme.popup
                        border.color: "#29a3b9de"
                        radius: 9
                    }
                    contentItem: ColumnLayout {
                        spacing: 10
                        Text {
                            text: qsTr("Ignored inputs are not checked for updates")
                            color: root.textColor
                            font.pixelSize: 13 * root.fs
                            font.weight: Font.Medium
                        }
                        Text {
                            Layout.fillWidth: true
                            text: qsTr("One name per line. Globs work, e.g. nur or my-private/*. Use wrapper/input for a wrapper flake's inputs. An empty list checks everything.")
                            color: UI.Theme.muted
                            wrapMode: Text.WordWrap
                            font.pixelSize: 11 * root.fs
                        }
                        ScrollView {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 150
                            TextArea {
                                id: listEdit
                                objectName: "inputListEdit"
                                color: root.textColor
                                selectByMouse: true
                                wrapMode: TextEdit.NoWrap
                                font.pixelSize: 12 * root.fs
                                background: Rectangle {
                                    radius: 6
                                    color: UI.Theme.card
                                    border.color: listEdit.activeFocus ? root.accentColor : UI.Theme.line
                                }
                            }
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8
                            Item {
                                Layout.fillWidth: true
                            }
                            UI.ActionButton {
                                text: qsTr("Cancel")
                                flatStyle: true
                                onClicked: listPopup.close()
                            }
                            UI.ActionButton {
                                objectName: "inputListSave"
                                text: qsTr("Save")
                                primary: true
                                onClicked: {
                                    root.inputListSaved(listEdit.text.split(/[,\s]+/).filter(n => n !== "").join(","));
                                    listPopup.close();
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
