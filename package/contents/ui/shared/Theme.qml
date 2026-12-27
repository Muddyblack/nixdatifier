pragma Singleton
import QtQuick

QtObject {
    property color textColor: "#e6ecf5"
    property color systemTextColor: "#e6ecf5"
    property color systemBackgroundColor: "#131923"
    property color backgroundColor: "#131923"
    property color highlightColor: "#91bcff"
    // What the text sits on, set by the main view: a see-through window shows
    // whatever is behind it, and a light desktop theme has dark text.
    property bool translucent: false
    property bool onLight: false
    // Second level: labels and explanations.
    readonly property color muted: onLight ? "#46536a" : translucent ? "#ccd5e2" : "#a9b5c8"
    // Third level: units, paths, hints under something already explained.
    readonly property color faint: onLight ? "#5b6880" : translucent ? "#b3bfd0" : "#8796ab"
    readonly property color positive: "#6ee7b7"
    readonly property color negative: "#fb858f"
    readonly property color changed: "#f2cc70"
    readonly property color line: onLight ? "#22000000" : translucent ? "#26ffffff" : "#17ffffff"
    readonly property color card: onLight ? "#0a000000" : translucent ? "#0effffff" : "#08ffffff"
    readonly property color popup: "#1b2330"
    property font fixedWidthFont: Qt.font({
        family: "monospace",
        pixelSize: 11
    })
    property Component iconDelegate: null
    property var iconResolver: function (name) {
        return "";
    }
    // Built-in icon styles, shipped with the package.
    property var iconStyles: [
        {
            "name": "classic",
            "path": Qt.resolvedUrl("../../../icons/styles/classic.svg").toString()
        },
        {
            "name": "simple",
            "path": Qt.resolvedUrl("../../../icons/styles/simple.svg").toString()
        },
        {
            "name": "flat",
            "path": Qt.resolvedUrl("../../../icons/styles/flat.svg").toString()
        },
        {
            "name": "nixos",
            "path": Qt.resolvedUrl("../../../icons/styles/nixos.svg").toString()
        },
        {
            "name": "nyaxowos",
            "path": Qt.resolvedUrl("../../../icons/styles/nyaxowos.svg").toString()
        }
    ]
    function iconStylePath(name) {
        const list = iconStyles;
        const wanted = name || "classic";
        for (const entry of list)
            if (entry.name === wanted)
                return entry.path;
        for (const entry of list)
            if (entry.name === "classic")
                return entry.path;
        return list.length ? list[0].path : "";
    }
    // Item.visible is local to the item: children of a hidden page or a closed
    // popup still have visible=true. Animations must stop when any ancestor is
    // hidden, or a spinner nobody sees keeps repainting the whole window.
    function effectivelyVisible(item) {
        for (let node = item; node; node = node.parent)
            if (node.visible === false)
                return false;
        return true;
    }
    function luminance(value) {
        const c = Qt.color(value);
        const linear = v => v <= .04045 ? v / 12.92 : Math.pow((v + .055) / 1.055, 2.4);
        return .2126 * linear(c.r) + .7152 * linear(c.g) + .0722 * linear(c.b);
    }
    function contrast(a, b) {
        const x = luminance(a), y = luminance(b);
        return (Math.max(x, y) + .05) / (Math.min(x, y) + .05);
    }
    function textOn(surface, preferred) {
        if (contrast(surface, preferred) >= 4.5)
            return preferred;
        return contrast(surface, textColor) >= 4.5 ? textColor : "#17202d";
    }
    function wash(c, alpha) {
        return Qt.rgba(c.r, c.g, c.b, alpha);
    }
    // Scaled pixel size with a 10px floor so small labels stay legible.
    function fontPx(size, scale) {
        return Math.round(Math.max(10, size) * scale);
    }
    // Human-readable byte count; "" for unknown or zero.
    function formatBytes(bytes) {
        if (!bytes || bytes <= 0)
            return "";
        const units = ["B", "KB", "MB", "GB", "TB"];
        let i = 0, v = bytes;
        while (v >= 1024 && i < units.length - 1) {
            v /= 1024;
            i++;
        }
        return (i >= 3 ? v.toFixed(1) : Math.round(v)) + " " + units[i];
    }
    // Paths from the impermanence helper escape backslashes and control
    // characters as \\ and \xHH so each stays on one line; this reverses it.
    function unescapePath(text) {
        return String(text || "").replace(/\\(\\|x[0-9a-fA-F]{2})/g, (m, g) => g === "\\" ? "\\" : String.fromCharCode(parseInt(g.slice(1), 16)));
    }
}
