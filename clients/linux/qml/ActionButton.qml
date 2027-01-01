import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Button {
    id: root
    readonly property var t: theme.tokens
    property string variant: "secondary"
    property bool compact: false
    property string iconName: ""

    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    implicitHeight: compact ? 28 : 32
    implicitWidth: Math.max(compact ? 48 : 72,
                            buttonContent.implicitWidth + (compact ? 20 : 28))
    leftPadding: compact ? 10 : 14
    rightPadding: compact ? 10 : 14
    topPadding: 0
    bottomPadding: 0
    scale: down ? 0.98 : 1.0
    Behavior on scale {
        NumberAnimation { duration: 110; easing.type: Easing.OutQuart }
    }
    Accessible.role: Accessible.Button
    Accessible.name: root.text

    background: Rectangle {
        radius: t.radiusControl
        color: {
            if (!root.enabled) {
                return root.variant === "primary" ? t.accent : (root.variant === "ghost" ? "transparent" : t.cardBg)
            }
            var hov = root.hovered && !root.down
            if (root.variant === "primary") {
                return root.down ? Qt.darker(t.accentHover, 1.08) : (hov ? t.accentHover : t.accent)
            }
            if (root.variant === "danger") {
                return hov || root.down ? t.dangerSoft : t.cardBg
            }
            if (root.variant === "ghost") {
                return hov || root.down ? t.elevatedHoverBg : "transparent"
            }
            return hov || root.down ? t.elevatedHoverBg : t.cardBg
        }
        border.width: root.variant === "primary" || root.variant === "ghost" ? 0 : 1
        border.color: root.variant === "danger" ? t.danger : t.hairlineStrong
        opacity: root.enabled ? 1 : 0.45

        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: "transparent"
            border.width: root.activeFocus ? 2 : 0
            border.color: root.variant === "primary" ? t.cardBg : t.accent
            visible: root.activeFocus
        }
    }

    contentItem: RowLayout {
        id: buttonContent
        spacing: 6
        Icon {
            visible: root.iconName.length > 0
            name: root.iconName
            iconSize: root.compact ? 13 : 15
            Layout.preferredWidth: visible ? iconSize : 0
            Layout.preferredHeight: iconSize
            color: {
                if (root.variant === "primary") {
                    return t.onAccent
                }
                if (root.variant === "danger") {
                    return t.danger
                }
                if (root.variant === "ghost") {
                    return root.hovered ? t.textPrimary : t.textSecondary
                }
                return t.textPrimary
            }
        }
        Text {
            id: label
            Layout.fillWidth: true
            text: root.text
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            font.pixelSize: root.compact ? t.fontSizeSmall : t.fontSizeBody
            font.weight: root.variant === "primary" ? Font.Medium : Font.Normal
            color: {
                if (root.variant === "primary") {
                    return t.onAccent
                }
                if (root.variant === "danger") {
                    return t.danger
                }
                if (root.variant === "ghost") {
                    return root.hovered ? t.textPrimary : t.textSecondary
                }
                return t.textPrimary
            }
        }
    }
}
