import QtQuick
import QtQuick.Controls.Basic

// A checkbox drawn in the widget's own colors, whatever the desktop style is.
CheckBox {
    id: control
    property color accent: Theme.highlightColor
    padding: 4
    hoverEnabled: true
    opacity: enabled ? 1 : .45
    indicator: Rectangle {
        x: control.leftPadding
        y: (control.height - height) / 2
        implicitWidth: 17
        implicitHeight: 17
        radius: 5
        color: control.checked ? Theme.wash(control.accent, .22) : control.hovered ? Theme.card : "transparent"
        border.color: control.checked || control.activeFocus ? control.accent : control.hovered ? Theme.muted : Theme.faint
        Icon {
            anchors.centerIn: parent
            width: 12
            height: 12
            visible: control.checked
            source: Qt.resolvedUrl("../assets/ic_check.svg")
            isMask: true
            color: control.accent
        }
    }
    contentItem: Item {
        implicitWidth: 17
        implicitHeight: 17
    }
}
