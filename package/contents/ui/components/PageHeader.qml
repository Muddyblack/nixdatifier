import QtQuick
import QtQuick.Layouts
import "../shared" as UI

// Top of every full-page panel (Rebuild, Push, Commands, a tool): one way back,
// the flake that spins while something runs, and the page's name.
ColumnLayout {
    id: header
    property string title: ""
    property string backTip: qsTr("Back")
    property string backName: ""
    property bool working: false
    property bool enableMotion: true
    property string iconStyle: "colored"
    property string iconVariant: "classic"
    property color textColor: UI.Theme.textColor
    property color accentColor: UI.Theme.highlightColor
    property real fs: 1
    property real margin: 21
    signal backRequested
    function focusBack() {
        backButton.forceActiveFocus(Qt.TabFocusReason);
    }
    spacing: 0
    RowLayout {
        Layout.fillWidth: true
        Layout.leftMargin: header.margin - 6
        Layout.rightMargin: header.margin
        Layout.topMargin: 14
        Layout.bottomMargin: 12
        spacing: 9
        UI.ActionButton {
            id: backButton
            objectName: header.backName
            glyph: "go-previous"
            flatStyle: true
            tip: header.backTip
            onClicked: header.backRequested()
        }
        UI.Flake {
            implicitWidth: 22
            implicitHeight: 22
            working: header.working && header.visible
            motion: header.enableMotion
            style: header.iconStyle
            variant: header.iconVariant
            accent: header.accentColor
        }
        Text {
            Layout.fillWidth: true
            text: header.title
            textFormat: Text.PlainText
            color: header.textColor
            font.pixelSize: 15 * header.fs
            font.weight: Font.DemiBold
            elide: Text.ElideRight
        }
    }
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: UI.Theme.line
    }
}
