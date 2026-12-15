pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io

Scope {
    id: root

    required property string endpointId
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

    readonly property bool profiling: Quickshell.env("REDSHIFT_DISPLAY_PROFILE") === "1"

    function mark(phase: string): void {
        if (profiling)
            console.info("RD_PROFILE", Date.now() * 1000, phase, 0);
    }

    function open(): string {
        if (!requested) {
            mark("qml.open");
            openingScreen = Hyprland.focusedMonitor?.name ?? "";
            projectionScreen = openingScreen;
            loaded = true;
            requested = true;
            mark("qml.requested");
        }
        return "ok";
    }

    function close(): void {
        requested = false;
    }

    function handleAction(action: string): string {
        switch (action) {
        case "open":
            return open();
        case "toggle":
            if (requested)
                close();
            else
                open();
            return "ok";
        case "cycle":
            if (requested)
                advance();
            else
                open();
            return "ok";
        default:
            return "invalid";
        }
    }

    readonly property string projectionSocket: {
        const runtime = Quickshell.env("XDG_RUNTIME_DIR");
        const instance = Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE");
        return runtime.startsWith("/") && /^[A-Za-z0-9][A-Za-z0-9_.-]{0,115}$/.test(instance)
               ? runtime + "/hypr/" + instance + "/.rd-" + endpointId : "";
    }

    SocketServer {
        path: root.projectionSocket
        active: path !== ""
        handler: Socket {
            id: peer
            property bool replied: false
            onConnectionStateChanged: {
                if (connected) {
                    write("rd-display/1\n");
                    flush();
                }
            }
            parser: SplitParser {
                onRead: message => {
                    if (peer.replied)
                        return;
                    peer.replied = true;
                    peer.write(root.handleAction(message) + "\n");
                    peer.flush();
                    peer.connected = false;
                }
            }
            property Timer deadline: Timer {
                interval: 1000
                running: peer.connected
                onTriggered: peer.connected = false
            }
        }
    }

    IpcHandler {
        target: "redshiftDisplay"

        function open(): string { return root.handleAction("open"); }
        function toggle(): string { return root.handleAction("toggle"); }
        function cycle(): string { return root.handleAction("cycle"); }
    }

    LazyLoader {
        active: root.loaded
        component: ProjectionPanel {
            controller: root
        }
    }
}
