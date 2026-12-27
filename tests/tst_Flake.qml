import QtQuick
import QtQuick.Window
import QtTest
import "../package/contents/ui/shared" as UI

TestCase {
    id: testCase
    name: "Flake"
    when: windowShown
    Window {
        id: window
        width: 200
        height: 200
        visible: true
        Item {
            id: holder
            anchors.fill: parent
            UI.Flake {
                id: flake
                anchors.centerIn: parent
                implicitWidth: 64
                implicitHeight: 64
                motion: testCase.motion
                working: testCase.working
                variant: "simple"
            }
        }
    }
    property bool working: true
    property bool motion: true
    function test_spinner_stops_when_hidden_or_motion_off() {
        verify(flake.animating);
        holder.visible = false;
        tryCompare(flake, "animating", false);
        holder.visible = true;
        tryCompare(flake, "animating", true);
        testCase.motion = false;
        tryCompare(flake, "animating", false);
        testCase.motion = true;
        testCase.working = false;
        tryCompare(flake, "animating", false);
    }
}
