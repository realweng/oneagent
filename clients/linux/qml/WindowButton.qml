import QtQuick
import QtQuick.Controls

/// Full-height 44px caption button for the frameless 44px top bar.
/// Mirrors the Windows client: neutral hover/pressed tokens, red close hover with white glyph,
/// tooltip and accessible name come from the caller-provided text.
Button {
    id: root
    readonly property var t: theme.tokens
    property string iconName: "minimize"
    property bool closeStyle: false

    implicitWidth: 44
    implicitHeight: 44
    leftPadding: 0
    rightPadding: 0
    topPadding: 0
    bottomPadding: 0
    hoverEnabled: true
    focusPolicy: Qt.NoFocus

    background: Rectangle {
        radius: 0
        color: {
            if (!root.enabled) {
                return "transparent"
            }
            if (root.closeStyle) {
                if (root.down) {
                    return t.captionClosePressed
                }
                if (root.hovered) {
                    return t.captionCloseHover
                }
                return "transparent"
            }
            if (root.down) {
                return t.captionButtonPressed
            }
            if (root.hovered) {
                return t.elevatedHoverBg
            }
            return "transparent"
        }
    }

    contentItem: Item {
        Icon {
            anchors.centerIn: parent
            name: root.iconName
            iconSize: 16
            color: {
                if (root.closeStyle && (root.hovered || root.down)) {
                    return t.onAccent
                }
                if (root.hovered || root.down) {
                    return t.textPrimary
                }
                return t.textSecondary
            }
        }
    }

    ToolTip.visible: root.hovered && root.text.length > 0
    ToolTip.delay: 450
    ToolTip.text: root.text
}
