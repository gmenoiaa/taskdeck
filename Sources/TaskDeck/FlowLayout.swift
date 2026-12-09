import SwiftUI

/// Lays its views out left to right and starts a new line when the next one does not fit, like
/// words in a paragraph. A view wider than the whole line gets the line's width and may cut its
/// text short.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    /// The last view is not part of the flow: it sits at the bottom trailing corner, and only the
    /// last line is cut short to leave it room. A card's timer is placed so, where a column of its
    /// own beside the pills kept every line as narrow as the last.
    var pinsLast = false

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func flow(_ indices: some Sequence<Int>, width limit: CGFloat, subviews: Subviews) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in indices {
            let view = subviews[index]
            var size = view.sizeThatFits(.unspecified)
            if size.width > limit { size = view.sizeThatFits(ProposedViewSize(width: max(limit, 0), height: nil)) }
            let needed = line.items.isEmpty ? size.width : line.width + spacing + size.width
            if !line.items.isEmpty, needed > limit {
                lines.append(line)
                line = Line()
            }
            line.width = line.items.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.items.append((index, size))
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }

    /// The lines of the flow and, with `pinsLast`, the size of the view in the corner.
    private func lines(width limit: CGFloat, subviews: Subviews) -> (lines: [Line], pinned: CGSize?) {
        guard pinsLast, let last = subviews.last else {
            return (flow(subviews.indices, width: limit, subviews: subviews), nil)
        }
        let pinned = last.sizeThatFits(.unspecified)
        var lines = flow(subviews.indices.dropLast(), width: limit, subviews: subviews)
        // Only the last line shares its height with the corner. When it does not fit beside it,
        // its pills are laid out again in the width that is left.
        let room = limit - pinned.width - spacing
        if let end = lines.last, end.width > room {
            lines.removeLast()
            lines += flow(end.items.map(\.index), width: room, subviews: subviews)
        }
        if lines.isEmpty { lines = [Line()] }
        lines[lines.count - 1].height = max(lines[lines.count - 1].height, pinned.height)
        return (lines, pinned)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (lines, pinned) = lines(width: proposal.width ?? .infinity, subviews: subviews)
        guard !lines.isEmpty else { return .zero }
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(lines.count - 1)
        var width = lines.map(\.width).max() ?? 0
        if let pinned {
            // The corner is the trailing edge of what is offered, so all of it is taken.
            let needed = max(width, (lines.last?.width ?? 0) + (lines.last?.items.isEmpty == false ? spacing : 0) + pinned.width)
            width = proposal.width.map { $0.isFinite ? max($0, 0) : needed } ?? needed
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        let (lines, pinned) = lines(width: bounds.width, subviews: subviews)
        for line in lines {
            var x = bounds.minX
            for item in line.items {
                // Centred in the line, so a shorter pill sits level with a taller one beside it.
                subviews[item.index].place(at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
        if let pinned, let last = subviews.last {
            last.place(at: CGPoint(x: bounds.maxX - pinned.width, y: bounds.maxY - pinned.height),
                       proposal: ProposedViewSize(pinned))
        }
    }
}
