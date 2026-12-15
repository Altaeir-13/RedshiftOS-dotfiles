pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "ProjectionText.js" as Words

Scope {
    id: root

    required property ProjectionController controller
    readonly property QtObject palette: controller.palette
    readonly property var modes: [
        { id: "internal", label: qsTr("PC screen only"), icon: "laptop_windows" },
        { id: "mirror", label: qsTr("Duplicate"), icon: "filter_none" },
        { id: "extend", label: qsTr("Extend"), icon: "splitscreen_right" },
        { id: "external", label: qsTr("Second screen only"), icon: "desktop_windows" }
    ]
    Component.onCompleted: controller.mark("qml.instantiated")
    property bool profiledFrame: false
    property bool leaseGranted: false
    property var state: null
    property string errorText: ""
    property int selection: 0
    property int queuedSteps: 0
    onSelectionChanged: {
        if (controller.profiling && !preview)
            controller.mark("qml.selection." + modes[selection].id);
    }
    property bool rollbackAfterApply: false
    property string startedToken: ""
    property double previewUntil: 0
    property int seconds: 0
    readonly property var preview: state?.pending ?? null
    readonly property bool confirmable: preview?.phase === "confirming" && seconds > 0
    readonly property bool adjusting: preview?.phase === "applying" || actionProcess.running
    readonly property var screenTarget: {
        const screens = Quickshell.screens;
        const independent = (state?.monitors ?? []).filter(m => m.operational && !m.mirror && m.eligible);
        for (const name of [controller.openingScreen, state?.focused, state?.primary, ...independent.map(m => m.name)]) {
            const screen = screens.find(s => s.name === name);
            if (screen && independent.some(m => m.name === name))
                return screen;
        }
        return screens.find(s => s.name === controller.openingScreen) ?? screens[0] ?? null;
    }

    onScreenTargetChanged: controller.projectionScreen = screenTarget?.name ?? controller.openingScreen

    function tr(key): string {
        return Words.resolve(controller, key);
    }

    function available(index): bool {
        return !!state?.available?.[modes[index].id];
    }

    function advance(direction): void {
        if (adjusting)
            return;
        if (confirmable) {
            selection = 1 - selection;
            return;
        }
        if (!state) {
            queuedSteps += direction;
            return;
        }
        let next = selection;
        for (let i = 0; i < modes.length; i++) {
            next = (next + direction + modes.length) % modes.length;
            if (available(next)) {
                selection = next;
                return;
            }
        }
    }

    function receive(packet): void {
        if (packet.selector === "ready") {
            leaseGranted = true;
            return;
        }
        if (packet.error) {
            if (packet.error.code === "busy") {
                controller.close();
                return;
            }
            errorText = tr(qsTr("Could not read display settings."));
            state = null;
            return;
        }
        if (packet.schema !== 1 || !packet.available)
            return;
        const initial = !state?.available;
        errorText = "";
        if (initial)
            controller.mark("qml.state");
        const oldToken = preview?.token;
        state = packet;
        if (preview?.phase === "confirming") {
            previewUntil = Date.now() + preview.remainingMs;
            seconds = Math.ceil(preview.remainingMs / 1000);
            if (oldToken !== preview.token) {
                controller.mark("qml.preview");
                selection = 0;
            }
            if (startedToken === preview.token)
                startedToken = "";
        } else if (initial || oldToken || !available(selection)) {
            const current = modes.findIndex(mode => mode.id === state.mode && state.available[mode.id]);
            selection = Math.max(0, current >= 0 ? current : modes.findIndex((_, index) => available(index)));
        }
        if (initial) {
            const direction = queuedSteps < 0 ? -1 : 1;
            const choices = confirmable ? 2 : modes.filter((_, index) => available(index)).length;
            const steps = choices > 0 ? Math.abs(queuedSteps) % choices : 0;
            for (let i = 0; i < steps; i++)
                advance(direction);
            queuedSteps = 0;
        }
    }

    function run(argumentsList): void {
        errorText = "";
        actionProcess.command = [controller.executable, "--json", ...argumentsList];
        actionProcess.running = true;
    }

    function apply(index): void {
        if (!adjusting && !preview && available(index)) {
            selection = index;
            startedToken = "";
            run(["--mode", modes[index].id]);
        }
    }

    function decide(keep): void {
        if (!adjusting && preview)
            run([keep ? "--confirm" : "--restore", "--transaction", preview.token]);
    }

    function dismissPanel(): void {
        if (actionProcess.running && actionProcess.command.includes("--mode"))
            rollbackAfterApply = true;
        else if (preview?.phase === "confirming")
            decide(false);
        else if (startedToken)
            run(["--restore", "--transaction", startedToken]);
        else
            controller.close();
    }

    Connections {
        target: root.controller
        function onAdvance() {
            root.advance(1);
        }
        function onRequestedChanged() {
            if (root.controller.requested) {
                unload.stop();
                contents.forceActiveFocus();
            } else {
                unload.restart();
            }
        }
    }

    Timer {
        id: unload
        interval: root.controller.duration + 20
        onTriggered: {
            if (!root.controller.requested)
                root.controller.loaded = false;
        }
    }

    Timer {
        interval: 125
        running: root.controller.requested && root.confirmable
        repeat: true
        onTriggered: root.seconds = Math.max(0, Math.ceil((root.previewUntil - Date.now()) / 1000))
    }

    Process {
        id: watchProcess
        command: [root.controller.executable, "--watch"]
        onStarted: root.controller.mark("qml.watch.started")
        stderr: SplitParser {
            onRead: line => {
                if (root.controller.profiling)
                    console.info(line);
            }
        }
        running: root.controller.loaded
        stdout: SplitParser {
            onRead: line => {
                try {
                    root.receive(JSON.parse(line));
                } catch (error) {
                    console.warn("Redshift Display:", error);
                }
            }
        }
        onExited: {
            root.leaseGranted = false;
            if (root.controller.requested)
                root.controller.close();
        }
    }

    Process {
        id: actionProcess
        stdout: SplitParser {
            onRead: line => {
                try {
                    const reply = JSON.parse(line);
                    if (reply.ok && /^[0-9a-f]{32}$/.test(reply.token) && root.preview?.token !== reply.token)
                        root.startedToken = reply.token;
                } catch (error) {
                    console.warn("Redshift Display:", error);
                }
            }
        }
        onExited: (code, status) => {
            if (command.includes("--mode") && root.rollbackAfterApply) {
                root.rollbackAfterApply = false;
                const token = root.startedToken || root.preview?.token;
                if (code === 0 && status === 0 && token) {
                    Qt.callLater(() => root.run(["--restore", "--transaction", token]));
                    return;
                }
            }
            if (status === 0 && command.includes("--restore") && (code === 0 || code === 4)) {
                root.controller.close();
            } else if (code !== 0 || status !== 0) {
                root.errorText = root.tr(qsTr("Could not apply this projection."));
            } else if (command.includes("--confirm")) {
                root.controller.close();
            }
        }
    }

    component Symbol: Loader {
        id: glyph
        required property string name
        required property color tint
        property int size: 24
        Layout.preferredWidth: size
        Layout.preferredHeight: size
        sourceComponent: root.controller.iconComponent

        Binding {
            target: glyph.item
            property: "text"
            value: glyph.name
            when: glyph.item !== null
        }
        Binding {
            target: glyph.item
            property: "color"
            value: glyph.tint
            when: glyph.item !== null
        }
    }

    component Label: Text {
        color: root.palette.m3onSurface
        font: root.controller.bodyFont
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
    }

    component Choice: AbstractButton {
        id: choice
        required property string label
        property string symbolName: ""
        property bool highlighted: false
        property bool current: false

        focusPolicy: Qt.NoFocus
        Accessible.name: label + (current ? ", " + root.tr(qsTr("Active")) : "")
        Accessible.description: enabled ? "" : root.tr(qsTr("Unavailable"))
        implicitHeight: Math.max(54, row.implicitHeight + root.controller.spacing * 2)
        background: Rectangle {
            radius: root.controller.rowRadius
            color: choice.current ? root.palette.m3secondaryContainer :
                    choice.hovered && choice.enabled ? root.palette.m3surfaceContainerHighest :
                    root.palette.m3surfaceContainerHigh
            border.width: choice.highlighted && choice.enabled ? 2 : 0
            border.color: root.palette.m3primary
        }
        contentItem: RowLayout {
            id: row
            spacing: root.controller.spacing
            opacity: choice.enabled ? 1 : 0.57

            Symbol {
                visible: choice.symbolName !== ""
                name: choice.symbolName
                tint: choice.current ? root.palette.m3onSecondaryContainer : root.palette.m3primary
            }
            Label {
                Layout.fillWidth: true
                text: choice.label
                color: choice.current ? root.palette.m3onSecondaryContainer : root.palette.m3onSurface
            }
            Symbol {
                visible: choice.current || !choice.enabled
                name: choice.current ? "check_circle" : "block"
                size: 21
                tint: choice.current ? root.palette.m3onSecondaryContainer : root.palette.m3onSurfaceVariant
            }
        }
        leftPadding: root.controller.spacing * 2
        rightPadding: leftPadding
    }

    PanelWindow {
        id: window
        screen: root.screenTarget
        visible: root.leaseGranted && root.screenTarget !== null
        anchors.right: true
        margins.right: root.controller.spacing * 2
        implicitWidth: Math.max(64, Math.min(386, (root.screenTarget?.width ?? 400) - root.controller.spacing * 4))
        implicitHeight: Math.max(64, Math.min(body.implicitHeight + root.controller.spacing * 4,
                                              (root.screenTarget?.height ?? 720) - root.controller.spacing * 4))
        exclusiveZone: 0
        color: "transparent"
        WlrLayershell.namespace: "redshift:display"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: root.controller.requested ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

        onVisibleChanged: {
            if (visible) {
                root.controller.mark("qml.visible");
                root.profiledFrame = false;
                contents.forceActiveFocus();
            }
        }
        onScreenChanged: {
            if (visible && root.controller.requested)
                contents.forceActiveFocus();
        }

        Connections {
            target: root.controller.profiling ? contents.Window.window : null
            function onFrameSwapped() {
                if (window.visible && contents.opacity > 0 && !root.profiledFrame) {
                    root.profiledFrame = true;
                    root.controller.mark("qml.frame");
                }
            }
        }

        FocusScope {
            id: contents
            anchors.fill: parent
            focus: true
            opacity: 0
            transform: Translate {
                id: slide
                x: root.controller.spacing
            }
            states: State {
                name: "open"
                when: window.visible && root.controller.requested
                PropertyChanges { contents.opacity: 1 }
                PropertyChanges { slide.x: 0 }
            }
            transitions: [
                Transition {
                    to: "open"
                    NumberAnimation { target: slide; property: "x"; duration: root.controller.duration; easing.type: Easing.OutCubic }
                },
                Transition {
                    from: "open"
                    NumberAnimation { property: "opacity"; duration: root.controller.duration; easing.type: Easing.OutCubic }
                }
            ]

            Keys.onPressed: event => {
                switch (event.key) {
                case Qt.Key_Up:
                case Qt.Key_Left:
                case Qt.Key_Backtab:
                    root.advance(-1);
                    break;
                case Qt.Key_P:
                    // A layer with exclusive keyboard focus can receive the
                    // chord directly instead of through the compositor bind.
                    if (event.modifiers !== Qt.MetaModifier)
                        return;
                    root.advance(1);
                    break;
                case Qt.Key_Down:
                case Qt.Key_Right:
                case Qt.Key_Tab:
                    root.advance(1);
                    break;
                case Qt.Key_Return:
                case Qt.Key_Enter:
                case Qt.Key_Space:
                    if (root.confirmable)
                        root.decide(root.selection === 1);
                    else
                        root.apply(root.selection);
                    break;
                case Qt.Key_Escape:
                    root.dismissPanel();
                    break;
                default:
                    return;
                }
                event.accepted = true;
            }

            Rectangle {
                anchors.fill: parent
                color: root.palette.m3surfaceContainer
                border.color: root.palette.m3outlineVariant
                border.width: 1
                radius: root.controller.radius
            }

            Flickable {
                id: scroll
                anchors.fill: parent
                anchors.margins: root.controller.spacing * 2
                contentWidth: width
                contentHeight: body.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                clip: true
                ScrollBar.vertical: ScrollBar { visible: scroll.contentHeight > scroll.height }

                ColumnLayout {
                    id: body
                    width: scroll.width
                    spacing: root.controller.spacing

                    RowLayout {
                        Layout.fillWidth: true
                        Label {
                            Layout.fillWidth: true
                            text: "Redshift Display"
                            font: root.controller.titleFont
                            Accessible.role: Accessible.Heading
                        }
                        ToolButton {
                            id: dismiss
                            Layout.preferredWidth: 38
                            Layout.preferredHeight: 34
                            focusPolicy: Qt.NoFocus
                            Accessible.name: root.tr(qsTr("Close"))
                            contentItem: Symbol {
                                name: "close"
                                tint: root.palette.m3onSurfaceVariant
                            }
                            background: Rectangle {
                                color: dismiss.hovered ? root.palette.m3surfaceContainerHighest : "transparent"
                                radius: root.controller.rowRadius
                            }
                            onClicked: root.dismissPanel()
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: root.preview !== null
                        text: root.preview?.phase === "confirming" ?
                              root.tr(qsTr("Keep these display settings?")) : root.tr(qsTr("Adjusting displays…"))
                        font: root.controller.titleFont
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: root.preview?.phase === "confirming"
                        text: root.tr(qsTr("Reverting in %1 s")).arg(root.seconds)
                        color: root.palette.m3onSurfaceVariant
                    }

                    Repeater {
                        model: root.preview ? [] : root.modes
                        delegate: Choice {
                            required property int index
                            required property var modelData
                            Layout.fillWidth: true
                            label: root.tr(modelData.label)
                            symbolName: modelData.icon
                            current: root.state?.mode === modelData.id
                            highlighted: root.selection === index
                            enabled: root.available(index) && !root.adjusting
                            onClicked: root.apply(index)
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        visible: root.preview?.phase === "confirming"
                        Choice {
                            Layout.fillWidth: true
                            label: root.tr(qsTr("Revert"))
                            highlighted: root.selection === 0
                            enabled: !root.adjusting
                            onClicked: root.decide(false)
                        }
                        Choice {
                            Layout.fillWidth: true
                            label: root.tr(qsTr("Keep changes"))
                            highlighted: root.selection === 1
                            enabled: root.confirmable && !root.adjusting
                            onClicked: root.decide(true)
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: !root.preview && !!root.state?.available
                                 && (root.state.mirrorAspectWarning || !root.state.available.extend)
                        color: root.palette.m3onSurfaceVariant
                        text: root.state?.mirrorAspectWarning ?
                              root.tr(qsTr("Different aspect ratios can cause bars or stretching.")) :
                              root.tr(qsTr("No external displays available."))
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: !root.state && root.errorText === ""
                        text: root.tr(qsTr("Reading display settings…"))
                        color: root.palette.m3onSurfaceVariant
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: root.errorText !== ""
                        text: root.errorText
                        color: root.palette.m3error
                    }
                }
            }
        }
    }
}
