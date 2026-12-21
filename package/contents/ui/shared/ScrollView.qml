import QtQuick.Controls.Basic as Controls

Controls.ScrollView {
    id: control
    // Room on the right for the bar, so it never covers the content. Views that set it
    // reach that far into the page margin and stay aligned with what is above them.
    property real gutter: 0
    rightPadding: gutter

    // Custom bars need the viewport geometry normally supplied by the style.
    Controls.ScrollBar.vertical: ScrollBar {
        parent: control
        x: control.mirrored ? 0 : control.width - width
        y: control.topPadding
        height: control.availableHeight
        active: control.Controls.ScrollBar.horizontal.active
    }
    Controls.ScrollBar.horizontal: ScrollBar {
        parent: control
        x: control.leftPadding
        y: control.height - height
        width: control.availableWidth
        active: control.Controls.ScrollBar.vertical.active
    }
}
