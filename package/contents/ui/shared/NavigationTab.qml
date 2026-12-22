import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

AbstractButton {
    id: tab
    property string glyph: ""
    property bool selected: false
    property int count: -1
    property color accent: Theme.highlightColor
    property real scaleFactor: 1
    property bool showIcon: true
    readonly property color labelColor: selected ? accent : hovered || down ? Theme.textColor : Theme.muted
    implicitWidth: labelRow.implicitWidth + 2
    implicitHeight: 42 * scaleFactor
    padding: 0
    hoverEnabled: true
    Accessible.role: Accessible.PageTab
    Accessible.name: text
    Accessible.description: selected ? qsTr("Selected") : ""
    // The label brightens under the pointer; a filled box would sit against the
    // text and the underline. Keyboard focus gets a ring around the label.
    background: Item {
        Rectangle {
            anchors.fill: parent
            anchors.leftMargin: -7
            anchors.rightMargin: -7
            anchors.topMargin: 6
            anchors.bottomMargin: 7
            radius: 7
            color: "transparent"
            border.color: tab.accent
            visible: tab.visualFocus
        }
        Rectangle {
            objectName: "selectionUnderline"
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 2
            radius: 1
            visible: tab.selected
            color: tab.accent
        }
    }
    contentItem: RowLayout {
        id: labelRow
        spacing: 6
        Icon {
            visible: tab.showIcon
            source: tab.glyph
            isMask: true
            color: tab.labelColor
            implicitWidth: 14
            implicitHeight: 14
        }
        Text {
            text: tab.text
            color: tab.labelColor
            font.pixelSize: 12 * tab.scaleFactor
        }
        Rectangle {
            visible: tab.count >= 0
            implicitWidth: badge.implicitWidth + 9
            implicitHeight: 15 * tab.scaleFactor
            radius: 4
            color: Theme.wash(tab.accent, .12)
            Text {
                id: badge
                anchors.centerIn: parent
                text: tab.count
                color: tab.accent
                font.pixelSize: 10 * tab.scaleFactor
            }
        }
    }
}
