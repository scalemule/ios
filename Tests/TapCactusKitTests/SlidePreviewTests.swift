import XCTest
@testable import TapCactusKit

final class SlidePreviewTests: XCTestCase {
    func testMovesStayOnBoardAndOnlyPlayToCompletion() {
        var board = SlideBoard()
        for index in [-1, 0, 2, 4, 8, 9] { board.slide(index) }
        XCTAssertEqual(board.moves, 0)
        XCTAssertEqual((0...8).filter(board.movable), [1,3,5,7])
        board.slide(5)
        XCTAssertFalse(board.movable(6))
        board.slide(8)
        XCTAssertTrue(board.solved)
        board.slide(7)
        XCTAssertEqual(board.moves, 2)
        XCTAssertTrue(board.solved)
    }
}
