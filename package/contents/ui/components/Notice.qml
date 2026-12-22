import QtQuick
import QtQuick.Layouts
import "../shared" as UI

// Inline explanation, or a tinted warning when `emphasis` is set.
Rectangle {
    id: notice
    property string text: ""
    property string glyph: "ic_info"
    property color tone: UI.Theme.faint
    property bool emphasis: false
    property real fs: 1
    implicitHeight: row.implicitHeight + 16
    radius: 7
    color: emphasis ? UI.Theme.wash(tone, .06) : UI.Theme.card
    border.color: emphasis ? UI.Theme.wash(tone, .22) : UI.Theme.line
    RowLayout {
        id: row
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 10
        anchors.topMargin: 8
        spacing: 8
        UI.Icon {
            Layout.alignment: Qt.AlignTop
            source: Qt.resolvedUrl("../assets/" + notice.glyph + ".svg")
            implicitWidth: 13
            implicitHeight: 13
            isMask: true
            color: notice.tone
        }
        Text {
            Layout.fillWidth: true
            text: notice.text
            textFormat: Text.PlainText
            color: notice.tone
            font.pixelSize: UI.Theme.fontPx(10, notice.fs)
            wrapMode: Text.Wrap
            lineHeight: 1.25
        }
    }
}
