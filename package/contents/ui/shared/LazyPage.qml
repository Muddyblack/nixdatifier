import QtQuick

// A page that is built when first needed, then kept. `preload` builds it ahead
// of time, a slice per frame, so opening it later is instant; `wanted` shows it,
// finishing at once whatever is still missing. It is created hidden and shown
// after, so the page's own onVisibleChanged still runs. A `heavy` page is never
// finished in one go: it stays hidden until built, and `building` says so.
Loader {
    id: page
    property bool wanted: false
    property bool preload: false
    property bool heavy: false
    readonly property bool building: wanted && status === Loader.Loading
    active: false
    visible: false
    function sync() {
        if (wanted) {
            asynchronous = heavy;
            active = true;
        } else if (preload && !active) {
            asynchronous = true;
            active = true;
        }
        visible = wanted && (!heavy || status === Loader.Ready);
    }
    onWantedChanged: sync()
    onStatusChanged: sync()
    onPreloadChanged: sync()
    Component.onCompleted: sync()
}
