import QtQuick
import QtQuick.Controls

Button {
    id: root
    readonly property var t: theme.tokens
    property string iconName: "settings"
    property bool active: false
    property bool danger: false
    property int buttonSize: 28

    implicitWidth: buttonSize
    implicitHeight: buttonSize
    leftPadding: 0
    rightPadding: 0
    topPadding: 0
    bottomPadding: 0
    hoverEnabled: true
    focusPolicy: Qt.TabFocus

    background: Rectangle {
        radius: t.radiusChip
        color: {
            if (!root.enabled) {
                return "transparent"
            }
            if (root.active) {
                return t.accentSoft
            }
            if (root.hovered || root.down) {
                return root.danger ? t.dangerSoft : t.elevatedHoverBg
            }
            return "transparent"
        }
        border.width: root.activeFocus ? 2 : 0
        border.color: t.focusGlow
        opacity: root.enabled ? 1 : 0.42
    }

    contentItem: Item {
        Icon {
            anchors.centerIn: parent
            name: root.iconName
            iconSize: 16
            color: {
                if (root.danger) {
                    return t.danger
                }
                if (root.active) {
                    return t.accent
                }
                return root.hovered ? t.textPrimary : t.textSecondary
            }
        }
    }

    ToolTip.visible: root.hovered && root.text.length > 0
    ToolTip.delay: 450
    ToolTip.text: root.text
}
