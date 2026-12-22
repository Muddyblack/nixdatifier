import QtQuick
import QtQuick.Controls.impl

Item {
    id: icon
    property string source: ""
    property bool isMask: false
    property color color: Theme.textColor
    // Decode off the UI thread; for large pictures, where a moment's delay is fine.
    property bool background: false
    readonly property var fallbackIcons: ({
            "window-pin": "ic_pin",
            "view-refresh": "ic_refresh",
            "utilities-terminal": "ic_terminal",
            "package-x-generic": "ic_package_added",
            "go-up-right": "ic_external",
            "go-previous": "ic_back",
            "edit-find": "ic_search",
            "configure": "ic_settings",
            "view-history": "ic_history",
            "view-grid": "ic_grid",
            "drive-harddisk": "ic_disk",
            "user-identity": "ic_user",
            "clock": "ic_clock",
            "view-calendar": "ic_calendar",
            "dialog-warning": "ic_warning",
            "view-hidden": "ic_hidden",
            "view-visible": "ic_visible",
            "document-edit": "ic_edit"
        })
    readonly property string fallbackSource: fallbackIcons[source] ? Qt.resolvedUrl("../assets/" + fallbackIcons[source] + ".svg").toString() : ""
    implicitWidth: 18
    implicitHeight: 18
    Loader {
        id: native
        anchors.fill: parent
        active: Theme.iconDelegate !== null && icon.source.indexOf("/") < 0 && !icon.fallbackSource
        sourceComponent: Theme.iconDelegate
        onLoaded: {
            item.source = Qt.binding(function () {
                return icon.source;
            });
            item.isMask = Qt.binding(function () {
                return icon.isMask;
            });
            item.color = Qt.binding(function () {
                return icon.color;
            });
        }
    }
    // Tints the picture once when it loads. A MultiEffect per icon kept an
    // offscreen texture and its own shader passes for every one of them.
    IconImage {
        anchors.fill: parent
        asynchronous: icon.background
        source: native.active ? "" : icon.source.indexOf("/") >= 0 ? icon.source : (icon.fallbackSource || Theme.iconResolver(icon.source))
        sourceSize: Qt.size(Math.max(1, icon.width * 2), Math.max(1, icon.height * 2))
        fillMode: Image.PreserveAspectFit
        visible: !native.active
        color: icon.isMask ? icon.color : "transparent"
    }
}
