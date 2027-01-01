import QtQuick

/// Minimal 24x24 vector icon set drawn with Canvas so every glyph follows the active
/// Light/Dark token colour without shipping a separate icon theme dependency.
Canvas {
    id: root
    property string name: "search"
    property color color: theme.tokens.textSecondary
    property real iconSize: 16

    width: iconSize
    height: iconSize
    antialiasing: true
    renderTarget: Canvas.FramebufferObject
    onColorChanged: requestPaint()
    onNameChanged: requestPaint()
    onIconSizeChanged: requestPaint()
    Component.onCompleted: requestPaint()

    onPaint: {
        var ctx = getContext("2d")
        ctx.clearRect(0, 0, width, height)
        if (width <= 0 || height <= 0) {
            return
        }
        var k = Math.min(width, height) / 24.0
        ctx.save()
        ctx.scale(k, k)
        ctx.strokeStyle = color
        ctx.fillStyle = color
        ctx.lineWidth = 1.7
        ctx.lineCap = "round"
        ctx.lineJoin = "round"

        function rr(x, y, w, h, r) {
            ctx.beginPath()
            ctx.moveTo(x + r, y)
            ctx.lineTo(x + w - r, y)
            ctx.quadraticCurveTo(x + w, y, x + w, y + r)
            ctx.lineTo(x + w, y + h - r)
            ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h)
            ctx.lineTo(x + r, y + h)
            ctx.quadraticCurveTo(x, y + h, x, y + h - r)
            ctx.lineTo(x, y + r)
            ctx.quadraticCurveTo(x, y, x + r, y)
            ctx.closePath()
        }
        function line(x1, y1, x2, y2) {
            ctx.beginPath()
            ctx.moveTo(x1, y1)
            ctx.lineTo(x2, y2)
            ctx.stroke()
        }
        function circle(cx, cy, r) {
            ctx.beginPath()
            ctx.arc(cx, cy, r, 0, Math.PI * 2, false)
        }
        function poly(points) {
            ctx.beginPath()
            for (var i = 0; i < points.length; i += 2) {
                if (i === 0) {
                    ctx.moveTo(points[i], points[i + 1])
                } else {
                    ctx.lineTo(points[i], points[i + 1])
                }
            }
            ctx.stroke()
        }

        switch (name) {
        case "search":
            circle(10.5, 10.5, 6.3)
            ctx.stroke()
            line(15.4, 15.4, 20.5, 20.5)
            break
        case "settings":
            circle(12, 12, 3.1)
            ctx.stroke()
            circle(12, 12, 7.0)
            ctx.stroke()
            for (var s = 0; s < 8; s++) {
                var a = s * Math.PI / 4
                line(12 + Math.cos(a) * 7.0, 12 + Math.sin(a) * 7.0,
                     12 + Math.cos(a) * 9.8, 12 + Math.sin(a) * 9.8)
            }
            break
        case "terminal":
            rr(3.5, 4.5, 17, 15, 2.5)
            ctx.stroke()
            poly([7.5, 9.5, 10.5, 12.5, 7.5, 15.5])
            line(12.5, 15.5, 16.5, 15.5)
            break
        case "refresh":
            ctx.beginPath()
            ctx.arc(12, 12, 7, -Math.PI * 0.78, Math.PI * 0.68, false)
            ctx.stroke()
            poly([13.2, 4.6, 17.4, 6.4, 15.0, 10.2])
            break
        case "inspector":
        case "sidebar":
            rr(3.5, 4.5, 17, 15, 2.5)
            ctx.stroke()
            line(14.5, 4.5, 14.5, 19.5)
            break
        case "shield":
            ctx.beginPath()
            ctx.moveTo(12, 3.2)
            ctx.lineTo(19.5, 6.2)
            ctx.lineTo(19.5, 11.8)
            ctx.quadraticCurveTo(19.5, 17.4, 12, 20.8)
            ctx.quadraticCurveTo(4.5, 17.4, 4.5, 11.8)
            ctx.lineTo(4.5, 6.2)
            ctx.closePath()
            ctx.stroke()
            poly([8.3, 12.0, 10.9, 14.6, 15.8, 9.4])
            break
        case "branch":
            circle(6.5, 5.5, 2.1)
            ctx.stroke()
            circle(6.5, 18.5, 2.1)
            ctx.stroke()
            circle(17.5, 8, 2.1)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(6.5, 7.6)
            ctx.lineTo(6.5, 16.4)
            ctx.moveTo(6.5, 12.2)
            ctx.bezierCurveTo(11.5, 12.2, 17.5, 12.6, 17.5, 10.1)
            ctx.stroke()
            break
        case "folder":
            ctx.beginPath()
            ctx.moveTo(3.5, 7)
            ctx.lineTo(9, 7)
            ctx.lineTo(11.2, 9.4)
            ctx.lineTo(20.5, 9.4)
            ctx.lineTo(20.5, 18.5)
            ctx.lineTo(3.5, 18.5)
            ctx.closePath()
            ctx.stroke()
            break
        case "thread":
            rr(3.8, 5, 16.4, 12.2, 3)
            ctx.stroke()
            poly([8, 17.2, 7.2, 20.4, 11.4, 17.2])
            break
        case "plus":
            line(12, 5.5, 12, 18.5)
            line(5.5, 12, 18.5, 12)
            break
        case "close":
            line(6.2, 6.2, 17.8, 17.8)
            line(17.8, 6.2, 6.2, 17.8)
            break
        case "minimize":
            line(4.5, 12, 19.5, 12)
            break
        case "maximize":
            rr(4.5, 4.5, 15, 15, 1.4)
            ctx.stroke()
            break
        case "restore":
            rr(4.5, 8.5, 11, 11, 1.3)
            ctx.stroke()
            poly([8.5, 8.5, 8.5, 4.5, 19.5, 4.5, 19.5, 15.5, 15.5, 15.5])
            break
        case "windowClose":
            line(5.2, 5.2, 18.8, 18.8)
            line(18.8, 5.2, 5.2, 18.8)
            break
        case "check":
            poly([5, 12.5, 10, 17.4, 19, 7.2])
            break
        case "chevronRight":
            poly([9, 6, 15, 12, 9, 18])
            break
        case "chevronDown":
            poly([6, 9.5, 12, 15.5, 18, 9.5])
            break
        case "arrowRight":
            line(4.5, 12, 19, 12)
            poly([14.2, 7.2, 19.2, 12, 14.2, 16.8])
            break
        case "sun":
            circle(12, 12, 4)
            ctx.stroke()
            for (var r = 0; r < 8; r++) {
                var sa = r * Math.PI / 4
                line(12 + Math.cos(sa) * 7.0, 12 + Math.sin(sa) * 7.0,
                     12 + Math.cos(sa) * 9.4, 12 + Math.sin(sa) * 9.4)
            }
            break
        case "moon":
            ctx.beginPath()
            ctx.arc(12, 12, 7.3, Math.PI * 0.35, Math.PI * 1.65, false)
            ctx.arc(15.6, 9.2, 6.2, Math.PI * 1.25, Math.PI * 0.75, true)
            ctx.closePath()
            ctx.stroke()
            break
        case "globe":
            circle(12, 12, 8.2)
            ctx.stroke()
            line(3.8, 12, 20.2, 12)
            ctx.beginPath()
            ctx.ellipse(12, 12, 3.6, 8.2, 0, 0, Math.PI * 2)
            ctx.stroke()
            break
        case "pulse":
            poly([3, 12.5, 7.6, 12.5, 9.8, 6.2, 13.6, 18, 15.8, 12.5, 21, 12.5])
            break
        case "layers":
            poly([12, 4, 20, 8.2, 12, 12.4, 4, 8.2, 12, 4])
            poly([4.5, 12.4, 12, 16.3, 19.5, 12.4])
            poly([4.5, 16.2, 12, 20.1, 19.5, 16.2])
            break
        case "trash":
            line(4.5, 7, 19.5, 7)
            poly([9, 7, 9.4, 4.6, 14.6, 4.6, 15, 7])
            rr(6.5, 7, 11, 12.6, 1.8)
            ctx.stroke()
            line(10, 10.4, 10, 16.2)
            line(14, 10.4, 14, 16.2)
            break
        case "merge":
            circle(6.5, 5.5, 2)
            ctx.stroke()
            circle(6.5, 18.5, 2)
            ctx.stroke()
            line(6.5, 7.5, 6.5, 16.5)
            ctx.beginPath()
            ctx.moveTo(6.5, 11.5)
            ctx.quadraticCurveTo(14.5, 11.5, 16.8, 7.5)
            ctx.stroke()
            poly([13.4, 7.6, 17.2, 6.2, 18.2, 10.2])
            break
        case "lock":
            rr(5.5, 10.5, 13, 9.5, 2.2)
            ctx.stroke()
            ctx.beginPath()
            ctx.arc(12, 10.2, 3.6, Math.PI, Math.PI * 2, false)
            ctx.stroke()
            break
        case "play":
            poly([8, 5.5, 18.5, 12, 8, 18.5])
            break
        case "stop":
            rr(6.5, 6.5, 11, 11, 2)
            ctx.fill()
            break
        case "alert":
            poly([12, 4.2, 21, 19.2, 3, 19.2, 12, 4.2])
            line(12, 9.5, 12, 13.8)
            circle(12, 16.6, 0.9)
            ctx.fill()
            break
        case "info":
            circle(12, 12, 8.2)
            ctx.stroke()
            line(12, 11, 12, 16.2)
            circle(12, 7.8, 0.95)
            ctx.fill()
            break
        case "link":
            ctx.beginPath()
            ctx.arc(8.5, 15.5, 3.6, -Math.PI * 0.25, Math.PI * 0.75, false)
            ctx.stroke()
            ctx.beginPath()
            ctx.arc(15.5, 8.5, 3.6, Math.PI * 0.75, Math.PI * 1.75, false)
            ctx.stroke()
            line(9.4, 14.6, 14.6, 9.4)
            break
        case "server":
            rr(4, 4.5, 16, 6.3, 1.8)
            ctx.stroke()
            rr(4, 13.2, 16, 6.3, 1.8)
            ctx.stroke()
            circle(7.2, 7.6, 0.8)
            ctx.fill()
            circle(7.2, 16.3, 0.8)
            ctx.fill()
            break
        case "file":
            ctx.beginPath()
            ctx.moveTo(6, 3.8)
            ctx.lineTo(14, 3.8)
            ctx.lineTo(18.5, 8.3)
            ctx.lineTo(18.5, 20.2)
            ctx.lineTo(6, 20.2)
            ctx.closePath()
            ctx.stroke()
            poly([14, 3.8, 14, 8.5, 18.5, 8.5])
            break
        case "dot":
            circle(12, 12, 3.2)
            ctx.fill()
            break
        case "spark":
            poly([12, 3.5, 14.1, 9.9, 20.5, 12, 14.1, 14.1, 12, 20.5, 9.9, 14.1, 3.5, 12, 9.9, 9.9, 12, 3.5])
            break
        default:
            circle(12, 12, 7)
            ctx.stroke()
            break
        }
        ctx.restore()
    }
}
