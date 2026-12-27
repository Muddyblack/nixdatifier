import QtQuick
import QtQuick.Layouts
import "shared" as UI
import "components"

// Commit everything in the config repository and push it: what will be sent,
// one message, one button. `nixdatifier push` does the work; when git refuses
// it says why and which command fixes it.
FocusScope {
    id: view
    property string repo: ""
    property var status: null
    property bool isLoading: false
    property bool isPushing: false
    property bool isPulling: false
    signal pullRequested
    signal rebuildRequested
    readonly property bool canPull: readable && !detached && !neverPushed && behind > 0
    readonly property bool pulled: !!result && result.ok && !!result.pull && !isPulling
    property var result: null
    property bool isBusy: false
    property color textColor: UI.Theme.textColor
    property color accentColor: UI.Theme.highlightColor
    property real fs: 1
    property bool working: false
    property bool enableMotion: true
    property string iconStyle: "colored"
    property string iconVariant: "classic"
    property bool showAll: false
    property bool showOutput: false

    readonly property bool readable: !!status && !status.isError
    readonly property var files: readable ? status.files : []
    readonly property int ahead: readable ? status.ahead : 0
    readonly property int behind: readable ? status.behind : 0
    readonly property bool detached: readable && status.branch === ""
    readonly property bool neverPushed: readable && !detached && status.upstream === ""
    readonly property bool upToDate: readable && !detached && !neverPushed && files.length === 0 && ahead === 0
    readonly property bool canPush: readable && !detached && !upToDate
    // Fixed in a terminal since: the old failure no longer means anything.
    readonly property bool failed: !!result && !result.ok && !isPushing && !isPulling && (!upToDate || !!result.pull)
    readonly property int collapsedRows: 7

    readonly property string headline: {
        if (!status)
            return qsTr("Looking for changes…");
        if (!readable)
            return qsTr("Cannot read this repository");
        if (files.length)
            return files.length === 1 ? qsTr("1 changed file") : qsTr("%1 changed files").arg(files.length);
        if (ahead)
            return ahead === 1 ? qsTr("1 commit to push") : qsTr("%1 commits to push").arg(ahead);
        return upToDate ? qsTr("Everything is pushed") : qsTr("Nothing to commit");
    }
    readonly property string explanation: {
        if (!status)
            return "";
        if (!readable)
            return status.value;
        if (detached)
            return qsTr("No branch is checked out. Switch to one to push.");
        if (neverPushed)
            return qsTr("The branch %1 has not been pushed anywhere yet.").arg(status.branch);
        if (upToDate)
            return behind ? qsTr("Nothing of yours is waiting.") : qsTr("%1 and %2 are the same.").arg(status.branch).arg(status.upstream);
        if (files.length && ahead)
            return ahead === 1 ? qsTr("Saved as one commit and sent to %1, along with 1 earlier commit.").arg(status.upstream) : qsTr("Saved as one commit and sent to %1, along with %2 earlier commits.").arg(status.upstream).arg(ahead);
        return files.length ? qsTr("Saved as one commit and sent to %1.").arg(status.upstream) : qsTr("Already committed here, not yet on %1.").arg(status.upstream);
    }

    signal closeRequested
    signal statusRequested
    signal pushRequested(string message)
    signal copyRequested(string text)

    function focusBack() {
        pageHeader.focusBack();
    }
    // A porcelain "XY path" row as words: what happened, to which file, where.
    function describe(file) {
        const s = file.status;
        const kind = s === "??" || s.indexOf("A") >= 0 ? [qsTr("New"), UI.Theme.positive] : s.indexOf("U") >= 0 ? [qsTr("Conflict"), UI.Theme.negative] : s.indexOf("D") >= 0 ? [qsTr("Deleted"), UI.Theme.negative] : s.indexOf("R") >= 0 ? [qsTr("Renamed"), view.accentColor] : [qsTr("Modified"), UI.Theme.changed];
        const path = file.path.split(" -> ").pop().replace(/^"(.*)"$/, "$1");
        const cut = path.lastIndexOf("/") + 1;
        return {
            label: kind[0],
            tone: kind[1],
            folder: path.slice(0, cut),
            name: path.slice(cut)
        };
    }
    onVisibleChanged: if (visible && repo)
        statusRequested()
    onResultChanged: {
        showOutput = false;
        if (result && result.ok)
            messageField.text = "";
    }
    Keys.onEscapePressed: event => {
        view.closeRequested();
        event.accepted = true;
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0
        PageHeader {
            id: pageHeader
            Layout.fillWidth: true
            backName: "pushBack"
            title: qsTr("Push and pull")
            margin: view.width < 440 ? 16 : 21
            working: view.working && view.visible
            enableMotion: view.enableMotion
            iconStyle: view.iconStyle
            iconVariant: view.iconVariant
            textColor: view.textColor
            accentColor: view.accentColor
            fs: view.fs
            onBackRequested: view.closeRequested()
        }
        UI.ScrollView {
            id: scroll
            objectName: "pushScroll"
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.margins: view.width < 440 ? 16 : 21
            Layout.rightMargin: Layout.margins - 12
            gutter: 12
            clip: true
            contentWidth: availableWidth
            ColumnLayout {
                width: scroll.availableWidth
                spacing: 14

                // ── Which repository ──────────────────────────────────────
                ToolRow {
                    objectName: "pushRepo"
                    Layout.fillWidth: true
                    glyph: "ic_folder"
                    title: view.repo.replace(/\/+$/, "").split("/").pop() || view.repo
                    detail: view.repo
                    textColor: view.textColor
                    fs: view.fs
                    Tag {
                        objectName: "pushBranch"
                        visible: view.readable && !view.detached
                        text: view.readable ? view.status.branch : ""
                        tone: view.accentColor
                        fs: view.fs
                    }
                    UI.ActionButton {
                        objectName: "pushRefresh"
                        glyph: Qt.resolvedUrl("assets/ic_refresh.svg")
                        flatStyle: true
                        tip: qsTr("Look for changes again")
                        enabled: !view.isLoading && !view.isPushing
                        onClicked: view.statusRequested()
                    }
                }

                // ── What went wrong ───────────────────────────────────────
                Rectangle {
                    objectName: "pushFailure"
                    visible: view.failed
                    Layout.fillWidth: true
                    implicitHeight: failure.implicitHeight + 26
                    radius: 9
                    color: UI.Theme.wash(UI.Theme.negative, .06)
                    border.color: UI.Theme.wash(UI.Theme.negative, .25)
                    ColumnLayout {
                        id: failure
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 13
                        spacing: 9
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8
                            UI.Icon {
                                source: Qt.resolvedUrl("assets/ic_warning.svg")
                                implicitWidth: 15
                                implicitHeight: 15
                                isMask: true
                                color: UI.Theme.negative
                            }
                            Text {
                                Layout.fillWidth: true
                                text: view.result && view.result.pull ? qsTr("Not pulled") : qsTr("Not pushed")
                                color: UI.Theme.negative
                                font.pixelSize: UI.Theme.fontPx(12, view.fs)
                                font.weight: Font.Medium
                            }
                        }
                        Text {
                            objectName: "pushWhy"
                            Layout.fillWidth: true
                            text: view.result && view.result.why ? view.result.why : qsTr("Git refused. Its output below says why.")
                            textFormat: Text.PlainText
                            color: "#d3dcea"
                            font.pixelSize: UI.Theme.fontPx(11, view.fs)
                            wrapMode: Text.Wrap
                            lineHeight: 1.4
                        }
                        CodeBlock {
                            objectName: "pushFix"
                            visible: text !== ""
                            Layout.fillWidth: true
                            text: view.result && view.result.fix ? view.result.fix : ""
                            fs: view.fs
                            accent: view.accentColor
                            copyTip: qsTr("Copy command")
                            onCopyRequested: t => view.copyRequested(t)
                        }
                        UI.ActionButton {
                            id: pushOutputToggle
                            objectName: "pushOutputToggle"
                            readonly property bool known: !!view.result && !!view.result.why
                            visible: known
                            text: view.showOutput ? qsTr("Hide git's output") : qsTr("Show git's output")
                            glyph: Qt.resolvedUrl(view.showOutput ? "assets/ic_chevron_up.svg" : "assets/ic_chevron_down.svg")
                            flatStyle: true
                            implicitHeight: 25 * view.fs
                            font.pixelSize: UI.Theme.fontPx(10, view.fs)
                            onClicked: view.showOutput = !view.showOutput
                        }
                        CodeBlock {
                            objectName: "pushOutput"
                            visible: text !== "" && (view.showOutput || !pushOutputToggle.known)
                            Layout.fillWidth: true
                            text: view.result ? view.result.output : ""
                            fs: view.fs
                            accent: view.accentColor
                            maximumHeight: 170 * view.fs
                            copyTip: qsTr("Copy git's output")
                            onCopyRequested: t => view.copyRequested(t)
                        }
                    }
                }

                // ── What will be sent ─────────────────────────────────────
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 4
                    spacing: 11
                    Rectangle {
                        visible: view.upToDate
                        implicitWidth: 31
                        implicitHeight: 31
                        radius: 16
                        color: UI.Theme.wash(UI.Theme.positive, .1)
                        UI.Icon {
                            anchors.centerIn: parent
                            width: 16
                            height: 16
                            source: Qt.resolvedUrl("assets/ic_check.svg")
                            isMask: true
                            color: UI.Theme.positive
                        }
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        Text {
                            objectName: "pushHeadline"
                            Layout.fillWidth: true
                            text: view.headline
                            color: view.status && !view.readable ? UI.Theme.negative : view.textColor
                            font.pixelSize: UI.Theme.fontPx(13, view.fs)
                            font.weight: Font.Medium
                            wrapMode: Text.Wrap
                        }
                        Text {
                            objectName: "pushExplanation"
                            visible: text !== ""
                            Layout.fillWidth: true
                            text: view.explanation
                            textFormat: Text.PlainText
                            color: UI.Theme.muted
                            font.pixelSize: UI.Theme.fontPx(11, view.fs)
                            wrapMode: Text.Wrap
                            lineHeight: 1.4
                        }
                    }
                }
                // ── New on the remote ─────────────────────────────────────
                Rectangle {
                    objectName: "pushBehind"
                    visible: view.canPull
                    Layout.fillWidth: true
                    implicitHeight: incoming.implicitHeight + 24
                    radius: 9
                    color: UI.Theme.wash(view.accentColor, .06)
                    border.color: UI.Theme.wash(view.accentColor, .25)
                    ColumnLayout {
                        id: incoming
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 12
                        spacing: 7
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10
                            Text {
                                Layout.fillWidth: true
                                text: !view.readable ? "" : view.behind === 1 ? qsTr("1 new commit on %1").arg(view.status.upstream) : qsTr("%1 new commits on %2").arg(view.behind).arg(view.status.upstream)
                                color: view.textColor
                                font.pixelSize: UI.Theme.fontPx(12, view.fs)
                                font.weight: Font.Medium
                                wrapMode: Text.Wrap
                            }
                            UI.ActionButton {
                                objectName: "pullButton"
                                text: view.isPulling ? qsTr("Pulling…") : qsTr("Pull")
                                tip: qsTr("Runs git pull --rebase --autostash: your changes stay on top")
                                glyph: Qt.resolvedUrl("assets/ic_pull.svg")
                                primary: true
                                accent: view.accentColor
                                font.pixelSize: UI.Theme.fontPx(11, view.fs)
                                enabled: !view.isBusy
                                onClicked: view.pullRequested()
                            }
                        }
                        Repeater {
                            model: view.readable ? (view.status.incoming || []).slice(0, 6) : []
                            Text {
                                required property var modelData
                                Layout.fillWidth: true
                                text: modelData.commit + "  " + modelData.subject
                                textFormat: Text.PlainText
                                color: UI.Theme.muted
                                font.pixelSize: UI.Theme.fontPx(11, view.fs)
                                elide: Text.ElideRight
                            }
                        }
                        Text {
                            Layout.fillWidth: true
                            text: view.canPush ? qsTr("Pull first: git refuses the push until you have them.") : qsTr("Your own changes stay as they are.")
                            color: UI.Theme.faint
                            font.pixelSize: UI.Theme.fontPx(10, view.fs)
                            wrapMode: Text.Wrap
                        }
                    }
                }
                RowLayout {
                    objectName: "pulledNext"
                    visible: view.pulled
                    Layout.fillWidth: true
                    spacing: 10
                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Pulled. Rebuild to use what came in.")
                        color: UI.Theme.positive
                        font.pixelSize: UI.Theme.fontPx(11, view.fs)
                        wrapMode: Text.Wrap
                    }
                    UI.ActionButton {
                        objectName: "pulledRebuild"
                        text: qsTr("Rebuild…")
                        glyph: Qt.resolvedUrl("assets/ic_rebuild.svg")
                        primary: true
                        accent: view.accentColor
                        font.pixelSize: UI.Theme.fontPx(11, view.fs)
                        onClicked: view.rebuildRequested()
                    }
                }
                Rectangle {
                    visible: view.files.length > 0
                    Layout.fillWidth: true
                    implicitHeight: fileList.implicitHeight + 12
                    radius: 9
                    color: UI.Theme.card
                    border.color: UI.Theme.line
                    ColumnLayout {
                        id: fileList
                        objectName: "pushFiles"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 6
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 0
                        Repeater {
                            model: view.showAll ? view.files : view.files.slice(0, view.collapsedRows)
                            RowLayout {
                                id: fileRow
                                required property var modelData
                                readonly property var info: view.describe(modelData)
                                Layout.fillWidth: true
                                Layout.preferredHeight: 26 * view.fs
                                spacing: 9
                                Rectangle {
                                    implicitWidth: 6
                                    implicitHeight: 6
                                    radius: 3
                                    color: fileRow.info.tone
                                }
                                Text {
                                    Layout.maximumWidth: fileList.width * .55
                                    text: fileRow.info.name || fileRow.info.folder
                                    textFormat: Text.PlainText
                                    color: "#d3dcea"
                                    font.pixelSize: UI.Theme.fontPx(11, view.fs)
                                    elide: Text.ElideMiddle
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: fileRow.info.name ? fileRow.info.folder : ""
                                    textFormat: Text.PlainText
                                    color: UI.Theme.faint
                                    font.pixelSize: UI.Theme.fontPx(10, view.fs)
                                    elide: Text.ElideMiddle
                                }
                                Text {
                                    text: fileRow.info.label
                                    color: fileRow.info.tone
                                    font.pixelSize: UI.Theme.fontPx(10, view.fs)
                                }
                            }
                        }
                        UI.ActionButton {
                            objectName: "pushShowAll"
                            visible: view.files.length > view.collapsedRows
                            Layout.leftMargin: -6
                            text: view.showAll ? qsTr("Show fewer") : qsTr("Show all %1").arg(view.files.length)
                            flatStyle: true
                            implicitHeight: 25 * view.fs
                            font.pixelSize: UI.Theme.fontPx(10, view.fs)
                            onClicked: view.showAll = !view.showAll
                        }
                    }
                }

                // ── Send it ───────────────────────────────────────────────
                ColumnLayout {
                    visible: view.canPush
                    Layout.fillWidth: true
                    spacing: 7
                    Text {
                        visible: messageField.visible
                        text: qsTr("Describe the change")
                        color: UI.Theme.muted
                        font.pixelSize: UI.Theme.fontPx(11, view.fs)
                    }
                    FieldInput {
                        id: messageField
                        objectName: "pushMessage"
                        visible: view.files.length > 0
                        Layout.fillWidth: true
                        fs: view.fs
                        accent: view.accentColor
                        placeholderText: "update config"
                        Accessible.name: qsTr("Commit message")
                        enabled: !view.isBusy
                        onAccepted: if (pushButton.enabled)
                            pushButton.clicked()
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: 5
                        spacing: 11
                        UI.ActionButton {
                            id: pushButton
                            objectName: "pushButton"
                            primary: true
                            accent: view.accentColor
                            glyph: Qt.resolvedUrl("assets/ic_push.svg")
                            text: view.isPushing ? qsTr("Pushing…") : view.files.length ? qsTr("Commit and push") : qsTr("Push")
                            tip: view.files.length ? qsTr("Runs git add -A, git commit and git push") : qsTr("Runs git push")
                            font.pixelSize: UI.Theme.fontPx(11, view.fs)
                            enabled: view.canPush && !view.isBusy
                            onClicked: view.pushRequested(messageField.text)
                        }
                        Text {
                            Layout.fillWidth: true
                            text: view.isBusy && !view.isPushing ? qsTr("Waiting for the running action to finish.") : qsTr("Never force-pushes.")
                            color: UI.Theme.faint
                            font.pixelSize: UI.Theme.fontPx(10, view.fs)
                            wrapMode: Text.Wrap
                        }
                    }
                }
            }
        }
    }
}
