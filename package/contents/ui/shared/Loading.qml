import QtQuick
import QtQuick.Layouts

// A turning icon with a line of text, for anything that takes a moment.
RowLayout {
    id: loading
    property string text: ""
    property real fs: 1
    property bool motion: true
    property color accent: Theme.highlightColor
    spacing: 8
    Accessible.role: Accessible.StaticText
    Accessible.name: text
    Icon {
        implicitWidth: 13 * loading.fs
        implicitHeight: 13 * loading.fs
        source: Qt.resolvedUrl("../assets/ic_refresh.svg")
        isMask: true
        color: loading.accent
        RotationAnimator on rotation {
            running: loading.motion && Theme.effectivelyVisible(loading)
            from: 0
            to: 360
            duration: 1100
            loops: Animation.Infinite
        }
    }
    Text {
        Layout.fillWidth: true
        text: loading.text
        color: loading.accent
        font.pixelSize: 11 * loading.fs
        wrapMode: Text.Wrap
    }
}
