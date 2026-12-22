import QtQuick

// A page that is built when first needed, then kept. `preload` builds it ahead
// of time, a slice per frame, so opening it later is instant; `wanted` shows it,
// finishing at once whatever is still missing. It is created hidden and shown
// after, so the page's own onVisibleChanged still runs.
Loader {
    id: page
    property bool wanted: false
    property bool preload: false
    active: false
    visible: false
    function sync() {
        if (wanted) {
            asynchronous = false;
            active = true;
        } else if (preload && !active) {
            asynchronous = true;
            active = true;
        }
        visible = wanted;
    }
    onWantedChanged: sync()
    onPreloadChanged: sync()
    Component.onCompleted: sync()
}
