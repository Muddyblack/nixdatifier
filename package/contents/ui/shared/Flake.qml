import QtQuick

Icon {
    id: flake
    property bool working: false
    property bool motion: true
    property string style: "colored"
    property string variant: "classic"
    property color accent: Theme.highlightColor
    readonly property bool animating: working && motion && Theme.effectivelyVisible(flake)
    source: Theme.iconStylePath(variant)
    background: true
    isMask: style !== "colored"
    color: style === "white" ? "white" : style === "black" ? "black" : accent
    // Run the rotation on the render thread: the GUI thread stays free for
    // clicks, scrolling and data updates while the icon spins.
    RotationAnimator on rotation {
        running: flake.animating
        from: 0
        to: 360
        duration: 1800
        loops: Animation.Infinite
        onRunningChanged: if (!running)
            flake.rotation = 0
    }
}
