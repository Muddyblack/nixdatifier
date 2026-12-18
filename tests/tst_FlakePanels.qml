import QtQuick
import QtTest
import "../package/contents/ui" as App
import "../package/contents/ui/FlakePanels.js" as Panels

Item {
    id: scene
    property var commands: []
    Component {
        id: runner
        QtObject {
            function exec(cmd, cb) {
                scene.commands.push(cmd);
                destroy();
            }
        }
    }
    Component {
        id: panel
        App.Engine {
            settings: App.Settings {
                flakePath: "/test"
            }
            executor: runner
            autoStart: false
            isNixOS: true
            sharePanelChecks: true
        }
    }
    TestCase {
        name: "FlakePanels"
        when: windowShown
        property string updates: "nixpkgs\tok\tabc\tghi\t0\thttps://example.invalid\tgithub:NixOS/nixpkgs/ghi"

        function init() {
            scene.commands = [];
        }

        function test_polling() {
            const a = createTemporaryObject(panel, scene);
            const b = createTemporaryObject(panel, scene);
            verify(a.pollLeader && !b.pollLeader);
            b.settings.checkInterval = 120;
            verify(!a.pollLeader && b.pollLeader);
            Panels.check(b, false);
            Panels.check(a, false);
            compare(scene.commands.length, 1);
            b.destroy();
            tryVerify(() => a.pollLeader);
        }

        function test_updates() {
            const a = createTemporaryObject(panel, scene);
            const b = createTemporaryObject(panel, scene);
            a.settings.showNotifications = false;
            a.parseFlakeProbe(updates, false);
            compare(scene.commands.length, 0);
            b.parseFlakeProbe(updates, false);
            verify(scene.commands[0].startsWith("notify-send"));
            a.settings.showNotifications = true;
            a.parseFlakeProbe(updates, false);
            compare(scene.commands.length, 1);
            b.parseFlakeProbe(updates.replace("ghi", "xyz"), false);
            compare(scene.commands.length, 2);
            a.settings.ignoredInputs = "other";
            verify(a.pollLeader && b.pollLeader);
            a.parseFlakeProbe(updates, false);
            compare(scene.commands.length, 3);
            a.parseFlakeProbe("", false);
            a.parseFlakeProbe(updates, false);
            compare(scene.commands.length, 4);
        }
    }
}
