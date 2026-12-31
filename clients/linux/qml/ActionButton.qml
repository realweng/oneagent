import QtQuick
import QtQuick.Controls

Button {
    id: root
    property string variant: "secondary"
    property bool compact: false

    readonly property var t: theme.tokens

    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    implicitHeight: compact ? 28 : 34
    implicitWidth: Math.max(compact ? 48 : 72, label.implicitWidth + (compact ? 20 : 28))
    leftPadding: compact ? 10 : 14
    rightPadding: compact ? 10 : 14
    topPadding: 0
    bottomPadding: 0

    background: Rectangle {
        radius: t.radiusControl
        color: {
            var hov = root.hovered && root.enabled && !root.down
            if (root.variant === "primary") {
                return root.down ? Qt.darker(t.accentHover, 1.08) : (hov ? t.accentHover : t.accent)
            }
            if (root.variant === "danger") {
                return hov || root.down ? t.dangerSoft : "transparent"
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
            anchors.margins: -1
            radius: parent.radius + 1
            color: "transparent"
            border.width: root.activeFocus ? 2 : 0
            border.color: t.focusGlow
            visible: root.activeFocus
        }
    }

    contentItem: Text {
        id: label
        text: root.text
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
        font.pixelSize: t.fontSizeBody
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
