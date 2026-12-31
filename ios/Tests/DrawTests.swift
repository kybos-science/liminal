import Foundation

@main enum DrawTests {
    @MainActor static func main() {
        let board = Board()
        var completed = 0
        var cancelled = 0
        board.start(.replay) { field in
            precondition(field != nil && !board.busy)
            completed += 1
        }
        board.clear()
        precondition(completed == 1 && board.field == nil)
        // Cancel synchronously, before the main-actor task can read a credential.
        board.start(.shared) { field in
            precondition(field == nil && !board.busy)
            cancelled += 1
        }
        board.start(.replay) { _ in fatalError("Second draw started while busy") }
        precondition(board.busy && board.field == nil)
        board.stop()
        board.clear()
        precondition(completed == 1 && cancelled == 1)
        print("One completion per draw, no stale field on cancellation or reset.")
    }
}
