import QtQuick

// A DetailWindow that is only made when it is first opened. A window per row or
// card is far too expensive to build up front for something rarely used.
Loader {
    id: lazy
    required property Item detailItem
    property string title: ""
    property string windowName: ""
    readonly property DetailWindow window: item as DetailWindow
    readonly property bool opened: window !== null && window.visible
    active: false
    function open() {
        active = true;
        window.open();
    }
    sourceComponent: DetailWindow {
        objectName: lazy.windowName
        title: lazy.title
        detailItem: lazy.detailItem
    }
}
