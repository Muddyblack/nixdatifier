import QtQuick
import QtQuick.Layouts
import "../shared" as UI

// Why a rebuild failed, from tools/sh/explain-failure: what broke, where, the
// lines that say so, and the next thing to try.
Rectangle {
    id: card
    property var failure: null
    property real fs: 1
    property color textColor: UI.Theme.textColor
    property color accentColor: UI.Theme.highlightColor
    signal copyRequested(string text)
    implicitHeight: column.implicitHeight + 24
    radius: 8
    color: UI.Theme.wash(UI.Theme.negative, .06)
    border.color: UI.Theme.wash(UI.Theme.negative, .25)
    ColumnLayout {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 12
        spacing: 8
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            UI.Icon {
                Layout.alignment: Qt.AlignTop
                source: Qt.resolvedUrl("../assets/ic_warning.svg")
                implicitWidth: 15
                implicitHeight: 15
                isMask: true
                color: UI.Theme.negative
            }
            Text {
                objectName: "failureTitle"
                Layout.fillWidth: true
                text: card.failure ? card.failure.title : ""
                textFormat: Text.PlainText
                color: UI.Theme.negative
                font.pixelSize: UI.Theme.fontPx(12, card.fs)
                font.weight: Font.Medium
                wrapMode: Text.Wrap
            }
        }
        Text {
            objectName: "failureLocation"
            Layout.fillWidth: true
            visible: text !== ""
            text: card.failure ? card.failure.location : ""
            textFormat: Text.PlainText
            color: card.accentColor
            font.family: UI.Theme.fixedWidthFont.family
            font.pixelSize: UI.Theme.fontPx(11, card.fs)
            wrapMode: Text.WrapAnywhere
        }
        Text {
            Layout.fillWidth: true
            visible: text !== ""
            text: card.failure ? card.failure.explanation : ""
            textFormat: Text.PlainText
            color: card.textColor
            font.pixelSize: UI.Theme.fontPx(11, card.fs)
            wrapMode: Text.Wrap
            lineHeight: 1.25
        }
        CodeBlock {
            objectName: "failureLines"
            Layout.fillWidth: true
            visible: text !== ""
            maximumHeight: 170 * card.fs
            text: card.failure ? (card.failure.lines || []).join("\n") : ""
            fs: card.fs
            accent: card.accentColor
            copyTip: qsTr("Copy these lines")
            onCopyRequested: t => card.copyRequested(t)
        }
        CodeBlock {
            objectName: "failureCommand"
            Layout.fillWidth: true
            visible: text !== ""
            label: card.failure && card.failure.kind === "hash" ? qsTr("The hash it got") : card.failure && card.failure.kind === "refused" ? qsTr("For your configuration") : qsTr("Next")
            text: card.failure ? card.failure.command : ""
            fs: card.fs
            accent: card.accentColor
            copyTip: qsTr("Copy")
            onCopyRequested: t => card.copyRequested(t)
        }
    }
}
