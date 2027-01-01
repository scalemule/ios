/// A native two-move picture puzzle. Only the artwork comes from the network.
/// Tile taps never open a store or report a click.
struct SlideBoard {
    private(set) var tiles = [0, 1, 2, 3, 8, 4, 6, 7, 5]
    private(set) var moves = 0
    var solved: Bool { tiles == Array(0...8) }
    func movable(_ i: Int) -> Bool {
        guard !solved, tiles.indices.contains(i), let hole = tiles.firstIndex(of: 8) else { return false }
        return abs(i / 3 - hole / 3) + abs(i % 3 - hole % 3) == 1
    }
    mutating func slide(_ i: Int) {
        guard movable(i), let hole = tiles.firstIndex(of: 8) else { return }
        tiles.swapAt(i, hole)
        moves += 1
    }
}

#if os(iOS)
import SwiftUI

struct SlidePreview: View {
    let image: UIImage
    let milestone: (TapCactus.Event) -> Void
    @State private var board = SlideBoard()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geometry in
                let side = geometry.size.width
                let cell = side / 3
                ZStack(alignment: .topLeading) {
                    Color.secondary.opacity(0.14)
                    ForEach(0..<9, id: \.self) { tile in
                        if let index = board.tiles.firstIndex(of: tile), tile != 8 || board.solved {
                            Button {
                                guard board.movable(index) else { return }
                                withAnimation(reduced ? nil : .easeInOut(duration: 0.18)) { board.slide(index) }
                                if board.moves == 1 { milestone(.playableStart) }
                                if board.solved { milestone(.playableComplete) }
                            } label: {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: side, height: side).clipped()
                                    .offset(x: -CGFloat(tile % 3) * cell, y: -CGFloat(tile / 3) * cell)
                                    .frame(width: cell, height: cell, alignment: .topLeading)
                                    .clipped().contentShape(Rectangle())
                                    .overlay(Rectangle().strokeBorder(.white.opacity(board.solved ? 0 : 0.8), lineWidth: 1))
                            }
                            .buttonStyle(.plain).disabled(!board.movable(index))
                            .accessibilityLabel("Tile \(tile + 1), row \(index / 3 + 1), column \(index % 3 + 1)")
                            .offset(x: CGFloat(index % 3) * cell, y: CGFloat(index / 3) * cell)
                        }
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            if board.solved {
                Button("Solved in \(board.moves) moves · Play again") { board = SlideBoard() }
                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            } else {
                Text("Tap a tile next to the gap to finish the picture.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
#endif
