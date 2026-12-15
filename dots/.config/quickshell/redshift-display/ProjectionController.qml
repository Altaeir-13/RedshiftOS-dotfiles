pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io

Scope {
    id: root

    required property QtObject palette
    required property font bodyFont
    required property font titleFont
    required property Component iconComponent
    required property real radius
    required property real rowRadius
    required property int spacing
    required property int duration
    property string language: Qt.locale().name
    property var translate: text => text

    readonly property string executable: (Quickshell.env("XDG_BIN_HOME")
        || (Quickshell.env("HOME") + "/.local/bin")) + "/redshift-display"
    property bool requested: false
    property bool loaded: false
    property string openingScreen: ""
    property string projectionScreen: ""
    signal advance()

    function open(): string {
        if (!requested) {
            openingScreen = Hyprland.focusedMonitor?.name ?? "";
            projectionScreen = openingScreen;
            loaded = true;
            requested = true;
        }
        return "ok";
    }

    function close(): void {
        requested = false;
    }

    IpcHandler {
        target: "redshiftDisplay"

        function open(): string {
            return root.open();
        }

        function toggle(): string {
            if (root.requested)
                root.close();
            else
                root.open();
            return "ok";
        }

        function cycle(): string {
            if (root.requested)
                root.advance();
            else
                root.open();
            return "ok";
        }
    }

    LazyLoader {
        active: root.loaded
        component: ProjectionPanel {
            controller: root
        }
    }
}
