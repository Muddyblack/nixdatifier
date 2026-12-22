import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "shared" as UI
import "components"

// Find a nixpkgs package or a NixOS option and copy the line for the
// configuration. Searches as you type; tools/sh/search does the work.
Item {
    id: searchTab
    required property color accentColor
    required property color textColor
    required property real fs
    required property string activeViewMode
    property var result: null       // {kind, query, items} or {kind, query, isError, value}
    property bool isSearching: false
    property string kind: "packages"
    property string opened: ""
    readonly property string query: field.text.trim()
    readonly property var items: result && !result.isError && result.kind === kind ? result.items : []
    signal searchRequested(string kind, string query)
    signal copyToClipboard(string text)

    visible: activeViewMode === "search"
    onVisibleChanged: if (visible)
        field.forceActiveFocus()
    onKindChanged: {
        opened = "";
        ask();
    }
    function ask() {
        typing.stop();
        if (query !== "")
            searchRequested(kind, query);
    }
    Timer {
        id: typing
        interval: 300
        onTriggered: searchTab.ask()
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 10
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            FieldInput {
                id: field
                objectName: "searchField"
                Layout.fillWidth: true
                placeholderText: searchTab.kind === "packages" ? qsTr("firefox, video editor…") : qsTr("services.openssh, bluetooth…")
                Accessible.name: qsTr("Search packages and options")
                accent: searchTab.accentColor
                textColor: searchTab.textColor
                fs: searchTab.fs
                onTextChanged: {
                    searchTab.opened = "";
                    typing.restart();
                }
                onAccepted: searchTab.ask()
            }
            Repeater {
                model: [
                    {
                        id: "packages",
                        label: qsTr("Packages")
                    },
                    {
                        id: "options",
                        label: qsTr("Options")
                    }
                ]
                UI.ActionButton {
                    required property var modelData
                    objectName: "searchKind-" + modelData.id
                    text: modelData.label
                    accent: searchTab.accentColor
                    primary: searchTab.kind === modelData.id
                    flatStyle: searchTab.kind !== modelData.id
                    font.pixelSize: UI.Theme.fontPx(11, searchTab.fs)
                    onClicked: searchTab.kind = modelData.id
                }
            }
        }
        Text {
            objectName: "searchHint"
            Layout.fillWidth: true
            visible: searchTab.items.length === 0 && !(searchTab.result && searchTab.result.isError)
            text: searchTab.isSearching ? qsTr("Searching… The first time fetches the list for your NixOS release (about 12 MB), which can take half a minute.") : searchTab.query !== "" && searchTab.result && searchTab.result.query === searchTab.query && searchTab.result.kind === searchTab.kind ? qsTr("Nothing matches. Every word must appear in the name or the description.") : qsTr("Type a name or what it does. What you search for stays on this computer.")
            color: UI.Theme.muted
            font.pixelSize: UI.Theme.fontPx(11, searchTab.fs)
            wrapMode: Text.Wrap
            lineHeight: 1.25
        }
        Notice {
            objectName: "searchError"
            Layout.fillWidth: true
            visible: !!searchTab.result && !!searchTab.result.isError
            glyph: "ic_warning"
            tone: UI.Theme.changed
            emphasis: true
            fs: searchTab.fs
            text: searchTab.result && searchTab.result.isError ? searchTab.result.value : ""
        }
        ListView {
            id: list
            objectName: "searchResults"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.rightMargin: -12
            rightMargin: 12
            clip: true
            spacing: 6
            opacity: searchTab.isSearching ? .6 : 1
            boundsBehavior: Flickable.StopAtBounds
            model: searchTab.items
            ScrollBar.vertical: UI.ScrollBar {
                policy: ScrollBar.AsNeeded
            }
            delegate: ToolRow {
                id: row
                required property var modelData
                readonly property bool isPackage: searchTab.kind === "packages"
                objectName: "searchRow-" + modelData.name
                width: list.width - 12
                glyph: isPackage ? "ic_outline_box" : "ic_settings"
                title: modelData.name
                detail: isPackage ? [modelData.version, modelData.description].filter(t => t).join("  ·  ") : modelData.description || modelData.type
                monoDetail: false
                expanded: searchTab.opened === modelData.name
                textColor: searchTab.textColor
                fs: searchTab.fs
                UI.ActionButton {
                    objectName: "searchCopy-" + row.modelData.name
                    glyph: Qt.resolvedUrl("assets/ic_copy.svg")
                    flatStyle: true
                    tip: qsTr("Copy the line for your configuration")
                    onClicked: searchTab.copyToClipboard(row.modelData.snippet)
                }
                UI.DisclosureButton {
                    objectName: "searchOpen-" + row.modelData.name
                    expanded: row.expanded
                    tip: row.expanded ? qsTr("Hide details") : qsTr("Show details")
                    onClicked: searchTab.opened = row.expanded ? "" : row.modelData.name
                }
                details: Loader {
                    Layout.fillWidth: true
                    active: row.expanded
                    sourceComponent: ColumnLayout {
                        spacing: 9
                        Text {
                            Layout.fillWidth: true
                            visible: text !== ""
                            text: row.modelData.description || ""
                            textFormat: Text.PlainText
                            color: searchTab.textColor
                            font.pixelSize: UI.Theme.fontPx(11, searchTab.fs)
                            wrapMode: Text.Wrap
                            lineHeight: 1.25
                        }
                        InfoRows {
                            Layout.fillWidth: true
                            visible: !row.isPackage
                            fs: searchTab.fs
                            rows: row.isPackage ? [] : [
                                {
                                    label: qsTr("Type"),
                                    value: row.modelData.type
                                },
                                {
                                    label: qsTr("Default"),
                                    value: row.modelData.default || "—"
                                }
                            ]
                        }
                        CodeBlock {
                            Layout.fillWidth: true
                            label: qsTr("For your configuration")
                            text: row.modelData.snippet
                            textColor: searchTab.textColor
                            accent: searchTab.accentColor
                            fs: searchTab.fs
                            copyTip: qsTr("Copy")
                            onCopyRequested: t => searchTab.copyToClipboard(t)
                        }
                        CodeBlock {
                            Layout.fillWidth: true
                            visible: row.isPackage
                            label: qsTr("Try it without installing")
                            text: "nix shell nixpkgs#" + row.modelData.name
                            textColor: searchTab.textColor
                            accent: searchTab.accentColor
                            fs: searchTab.fs
                            copyTip: qsTr("Copy command")
                            onCopyRequested: t => searchTab.copyToClipboard(t)
                        }
                        UI.ActionButton {
                            visible: /^https?:\/\//i.test(row.modelData.homepage || "")
                            text: qsTr("Homepage")
                            glyph: "go-up-right"
                            flatStyle: true
                            font.pixelSize: UI.Theme.fontPx(11, searchTab.fs)
                            onClicked: Qt.openUrlExternally(row.modelData.homepage)
                        }
                    }
                }
            }
        }
    }
}
