import QtQuick
import QtQuick.Layouts
import "shared" as UI
import "components"

Item {
    id: root
    property bool enableGlow: true
    required property color accentColor
    required property color textColor
    required property real fs
    required property var generations
    required property var detailsCache
    required property var pairDiffCache
    required property bool isLoadingPairDiff
    required property string diffViewMode
    required property var iconCache
    required property var metaCache
    required property bool showPackageIcons
    required property string activeViewMode
    property var storePathCache: ({})
    property var whyCache: ({})
    signal storePathRequested(var pkg)
    signal whyRequested(var pkg, bool all)
    signal compareRequested(int genA, int genB)
    signal backRequested
    signal copyToClipboard(string text)
    signal diffViewModePicked(string mode)
    readonly property int genA: target.currentValue || -1
    readonly property int genB: source.currentValue || -1
    readonly property var result: pairDiffCache[genA + "_" + genB]
    function selectPair(a, b) {
        target.currentIndex = generations.findIndex(g => g.number === a);
        source.currentIndex = generations.findIndex(g => g.number === b);
    }
    // Picking a pair is the request; a pair that failed is only retried by hand.
    property string lastAsked: ""
    function compare() {
        const key = genA + "_" + genB;
        if (!visible || genA <= 0 || genB <= 0 || genA === genB || result || isLoadingPairDiff || lastAsked === key)
            return;
        lastAsked = key;
        compareRequested(genA, genB);
    }
    function swap() {
        selectPair(genB, genA);
        compare();
    }
    onIsLoadingPairDiffChanged: if (!isLoadingPairDiff)
        Qt.callLater(compare)
    onVisibleChanged: {
        lastAsked = "";
        if (visible)
            Qt.callLater(compare);
    }
    anchors.fill: parent
    visible: activeViewMode === "diff"
    UI.DetailWindow {
        id: detailWindow
        objectName: "compareWindow"
        title: qsTr("Compare generations — Nixdatifier")
        detailItem: compareContent
    }
    UI.ScrollView {
        id: scroll
        anchors.fill: parent
        gutter: 12
        clip: true
        contentWidth: availableWidth
        ColumnLayout {
            id: compareContent
            width: scroll.availableWidth
            spacing: 12
            RowLayout {
                Layout.fillWidth: true
                spacing: 6
                UI.ActionButton {
                    objectName: "compareBack"
                    visible: !detailWindow.visible
                    glyph: "go-previous"
                    flatStyle: true
                    tip: qsTr("Back to generations")
                    onClicked: root.backRequested()
                }
                Text {
                    Layout.fillWidth: true
                    text: qsTr("Compare generations")
                    color: root.textColor
                    font.pixelSize: 13 * root.fs
                    font.weight: Font.Medium
                }
                UI.ActionButton {
                    objectName: "openCompare"
                    visible: !detailWindow.visible
                    glyph: Qt.resolvedUrl("assets/ic_external.svg")
                    tip: qsTr("Open in larger window")
                    onClicked: detailWindow.open()
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.minimumWidth: 0
                    Text {
                        text: qsTr("From")
                        color: UI.Theme.muted
                        font.pixelSize: 10 * root.fs
                    }
                    UI.GenerationPicker {
                        id: source
                        objectName: "compare-source"
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        model: root.generations
                        textColor: root.textColor
                        accentColor: root.accentColor
                        fs: root.fs
                        Accessible.name: qsTr("From generation")
                        currentIndex: root.generations.length > 1 ? 1 : 0
                        onActivated: root.compare()
                    }
                }
                UI.ActionButton {
                    objectName: "compareSwap"
                    Layout.alignment: Qt.AlignBottom
                    glyph: Qt.resolvedUrl("assets/ic_swap.svg")
                    flatStyle: true
                    tip: qsTr("Swap the two generations")
                    enabled: root.genA > 0 && root.genB > 0
                    onClicked: root.swap()
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    Layout.minimumWidth: 0
                    Text {
                        text: qsTr("To")
                        color: UI.Theme.muted
                        font.pixelSize: 10 * root.fs
                    }
                    UI.GenerationPicker {
                        id: target
                        objectName: "compare-target"
                        Layout.fillWidth: true
                        Layout.preferredWidth: 1
                        model: root.generations
                        textColor: root.textColor
                        accentColor: root.accentColor
                        fs: root.fs
                        Accessible.name: qsTr("To generation")
                        onActivated: root.compare()
                    }
                }
            }
            PackageList {
                objectName: "comparePackages"
                searchPlaceholder: qsTr("Search apps / packages…")
                Layout.fillWidth: true
                visible: root.genA === root.genB || !!root.result
                packages: root.result && root.genA !== root.genB ? root.result.diff || [] : []
                maximumHeight: Math.max(120, (detailWindow.visible ? detailWindow.height : root.height) - 160)
                viewMode: root.diffViewMode
                textColor: root.textColor
                accentColor: root.accentColor
                fs: root.fs
                iconCache: root.iconCache
                metaCache: root.metaCache
                showPackageIcons: root.showPackageIcons
                enableGlow: root.enableGlow
                storePathCache: root.storePathCache
                whyCache: root.whyCache
                onStorePathRequested: pkg => root.storePathRequested(pkg)
                onWhyRequested: (pkg, all) => root.whyRequested(pkg, all)
                onCopyToClipboard: text => root.copyToClipboard(text)
            }
            Text {
                visible: !root.result && root.genA !== root.genB
                Layout.fillWidth: true
                text: root.isLoadingPairDiff ? qsTr("Loading package changes…") : qsTr("No comparison for these two generations yet.")
                wrapMode: Text.WordWrap
                color: UI.Theme.muted
                font.pixelSize: 11 * root.fs
            }
            UI.ActionButton {
                objectName: "compareRetry"
                visible: !root.result && !root.isLoadingPairDiff && root.genA > 0 && root.genB > 0 && root.genA !== root.genB
                text: qsTr("Compare")
                primary: true
                onClicked: root.compareRequested(root.genA, root.genB)
            }
        }
    }
}
