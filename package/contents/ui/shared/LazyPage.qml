import QtQuick

// A page that is built the first time it is shown, then kept. It is created
// hidden and shown right after, so the page's own onVisibleChanged still runs.
Loader {
    id: page
    property bool wanted: false
    active: false
    visible: false
    function sync() {
        if (wanted)
            active = true;
        visible = wanted;
    }
    onWantedChanged: sync()
    Component.onCompleted: sync()
}
