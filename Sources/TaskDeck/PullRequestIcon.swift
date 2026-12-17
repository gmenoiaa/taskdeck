import SwiftUI

/// The icon of a pull request, wherever one is shown: two branches, one pointing at the other, as
/// GitHub draws it. SF Symbols has no such symbol, and its "arrow.triangle.pull" reads as a road sign.
enum PullRequestIcon {
    /// Stands for this icon where a symbol's name is asked for. Only `RowIcon` knows it.
    static let name = "taskdeck.pull-request"

    // A picture does not follow the font as a symbol does, so each place has its own, at the height
    // and weight of the symbols beside it.
    static let toolbar = image(side: 17, line: 1.4)
    static let row = image(side: 14, line: 1.4)
    /// Beside small bold text: a badge on a card, a line of the production list.
    static let badge = image(side: 11, line: 1.7)
    /// Over the words of an empty list.
    static let large = image(side: 44, line: 1.2)

    /// Drawn on a 16 point grid from the top left; `line` is in that grid too.
    private static func image(side: CGFloat, line: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            let scale = NSAffineTransform()
            scale.scale(by: side / 16)
            scale.concat()

            let path = NSBezierPath()
            path.lineWidth = line
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            for center in [NSPoint(x: 3.5, y: 3), NSPoint(x: 3.5, y: 13), NSPoint(x: 12.5, y: 13)] {
                path.appendOval(in: NSRect(x: center.x - 1.9, y: center.y - 1.9, width: 3.8, height: 3.8))
            }
            path.move(to: NSPoint(x: 3.5, y: 4.9))
            path.line(to: NSPoint(x: 3.5, y: 11.1))
            path.move(to: NSPoint(x: 12.5, y: 11.1))
            path.line(to: NSPoint(x: 12.5, y: 5.5))
            path.curve(to: NSPoint(x: 10, y: 3), controlPoint1: NSPoint(x: 12.5, y: 4.1), controlPoint2: NSPoint(x: 11.4, y: 3))
            path.line(to: NSPoint(x: 7.6, y: 3))
            path.move(to: NSPoint(x: 9.8, y: 0.8))
            path.line(to: NSPoint(x: 7.6, y: 3))
            path.line(to: NSPoint(x: 9.8, y: 5.2))
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// An icon given by name: a symbol's, or `PullRequestIcon.name`, drawn with the picture given.
struct RowIcon: View {
    let name: String
    var pullRequest = PullRequestIcon.row

    var body: some View {
        if name == PullRequestIcon.name {
            Image(nsImage: pullRequest)
        } else {
            Image(systemName: name)
        }
    }
}
