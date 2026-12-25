import CoreGraphics
import Foundation
import XCTest
@testable import taskboard

@MainActor
final class BoardReorderTests: XCTestCase {
    func testDragActivationRequiresDeliberateHorizontalMovement() {
        // Small click jitter must never activate reordering.
        XCTAssertFalse(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: 0, height: 0)))
        XCTAssertFalse(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: 10, height: 2)))
        XCTAssertFalse(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: 21, height: 0)))

        // Vertical or diagonal movement must not accidentally activate reordering.
        XCTAssertFalse(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: 24, height: 20)))
        XCTAssertFalse(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: 0, height: 40)))

        // Deliberate horizontal drag activates reordering in either direction.
        XCTAssertTrue(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: 22, height: 0)))
        XCTAssertTrue(BoardTabReorderLayout.shouldActivateByDrag(translation: CGSize(width: -26, height: 8)))
    }

    func testHoldActivationAllowsSmallDriftAndCancelsOnLargeMove() {
        XCTAssertTrue(BoardTabReorderLayout.shouldActivateByHold(translation: CGSize(width: 0, height: 0)))
        XCTAssertTrue(BoardTabReorderLayout.shouldActivateByHold(translation: CGSize(width: 6, height: 6)))
        XCTAssertFalse(BoardTabReorderLayout.shouldActivateByHold(translation: CGSize(width: 0, height: 20)))
    }

    func testReleaseSelectsOnNormalClickAndForgivesSloppyClick() {
        let frame = CGRect(x: 16, y: 9, width: 80, height: 28)

        // Clean click inside tab selects.
        XCTAssertTrue(BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: CGPoint(x: 50, y: 22),
            tabFrame: frame,
            didReorder: false,
            didMoveSlot: false,
            totalTranslation: CGSize(width: 5, height: 2)
        ))

        // Slightly drifting past the edge within hit slop still selects.
        XCTAssertTrue(BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: CGPoint(x: 102, y: 22),
            tabFrame: frame,
            didReorder: false,
            didMoveSlot: false,
            totalTranslation: CGSize(width: 12, height: 0)
        ))

        // Dragging far away from the tab cancels the click.
        XCTAssertFalse(BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: CGPoint(x: 50, y: 80),
            tabFrame: frame,
            didReorder: false,
            didMoveSlot: false,
            totalTranslation: CGSize(width: 0, height: 58)
        ))

        // Moving a board to a new slot must not trigger board selection.
        XCTAssertFalse(BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: CGPoint(x: 160, y: 22),
            tabFrame: frame,
            didReorder: true,
            didMoveSlot: true,
            totalTranslation: CGSize(width: 110, height: 0)
        ))

        // Lingering long enough to lift without moving still switches boards.
        XCTAssertTrue(BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: CGPoint(x: 52, y: 22),
            tabFrame: frame,
            didReorder: true,
            didMoveSlot: false,
            totalTranslation: CGSize(width: 2, height: 1)
        ))

        // Lifting and dragging away then back without changing slots does not switch.
        XCTAssertFalse(BoardTabReorderLayout.shouldSelectOnRelease(
            endLocation: CGPoint(x: 65, y: 22),
            tabFrame: frame,
            didReorder: true,
            didMoveSlot: false,
            totalTranslation: CGSize(width: 15, height: 0)
        ))
    }

    func testVariableWidthSlotMathOffsetsAndSettlingContinuity() throws {
        // Variable widths: A = 60 (16..76), B = 120 (82..202), C = 80 (208..288)
        let frames = [
            CGRect(x: 16, y: 9, width: 60, height: 28),
            CGRect(x: 82, y: 9, width: 120, height: 28),
            CGRect(x: 208, y: 9, width: 80, height: 28),
        ]
        let layout = try XCTUnwrap(BoardTabReorderLayout(frames: frames, draggedIndex: 0, spacing: 6))

        // Resting minX of A in each slot:
        // Slot 0: [A, B, C] -> A at 16
        // Slot 1: [B, A, C] -> A at 16 + 120 + 6 = 142
        // Slot 2: [B, C, A] -> A at 16 + 120 + 6 + 80 + 6 = 228
        XCTAssertEqual(layout.slotMinX(for: 0), 16, accuracy: 0.001)
        XCTAssertEqual(layout.slotMinX(for: 1), 142, accuracy: 0.001)
        XCTAssertEqual(layout.slotMinX(for: 2), 228, accuracy: 0.001)

        // Boundary between slot 0 (mid=46) and slot 1 (mid=172) is 109 (translation = 63).
        // Hysteresis keeps target at 0 until visualMidX > 113 (translation > 67).
        XCTAssertEqual(layout.targetIndex(forTranslationX: 65, currentTargetIndex: 0), 0)
        XCTAssertEqual(layout.targetIndex(forTranslationX: 70, currentTargetIndex: 0), 1)
        // Once in slot 1, staying near boundary (translation 61 -> mid 107) does not bounce back to 0.
        XCTAssertEqual(layout.targetIndex(forTranslationX: 61, currentTargetIndex: 1), 1)
        XCTAssertEqual(layout.targetIndex(forTranslationX: 55, currentTargetIndex: 1), 0)

        // Dragging A all the way past C (targetIndex = 2, translation = 216):
        // B and C shift left by -(60 + 6) = -66, landing at exact final positions 16 and 142.
        XCTAssertEqual(layout.targetIndex(forTranslationX: 216, currentTargetIndex: 0), 2)
        XCTAssertEqual(layout.offsetX(for: 1, targetIndex: 2, translationX: 216), -66, accuracy: 0.001)
        XCTAssertEqual(layout.offsetX(for: 2, targetIndex: 2, translationX: 216), -66, accuracy: 0.001)
        XCTAssertEqual(frames[1].minX + layout.offsetX(for: 1, targetIndex: 2, translationX: 216), 16, accuracy: 0.001)
        XCTAssertEqual(frames[2].minX + layout.offsetX(for: 2, targetIndex: 2, translationX: 216), 142, accuracy: 0.001)

        // Residual on drop ensures pixel-exact continuity: visualMinX = 16 + 216 = 232, slot2 = 228 -> residual = +4.
        XCTAssertEqual(layout.settlingResidualX(forTranslationX: 216, targetIndex: 2), 4, accuracy: 0.001)
    }

    func testMoveBoardToIndexPersistsAndSupportsSingleStepUndo() throws {
        let a = TaskBoard(title: "Alpha")
        let b = TaskBoard(title: "Beta")
        let c = TaskBoard(title: "Gamma")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("boards.json")
        try JSONEncoder().encode(TaskBoardSnapshot(boards: [a, b, c], selectedBoardID: a.id))
            .write(to: url, options: .atomic)

        let store = TaskBoardStore(enablesCloudSync: false, storageURL: url, watchesExternalEdits: false)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManagerProvider = { undo }

        undo.beginUndoGrouping()
        store.moveBoard(id: a.id, toIndex: 2, animated: false)
        undo.endUndoGrouping()

        XCTAssertEqual(store.boards.map(\.id), [b.id, c.id, a.id])
        XCTAssertEqual(store.selectedBoardID, a.id)
        XCTAssertEqual(undo.undoActionName, "Move Board")

        // Verify persisted on disk in the new order.
        let persisted = try JSONDecoder().decode(TaskBoardSnapshot.self, from: Data(contentsOf: url))
        XCTAssertEqual(persisted.boards.map(\.id), [b.id, c.id, a.id])

        // Undo restores the original order in one step.
        undo.undo()
        XCTAssertEqual(store.boards.map(\.id), [a.id, b.id, c.id])

        // Redo reapplies the move.
        undo.redo()
        XCTAssertEqual(store.boards.map(\.id), [b.id, c.id, a.id])

        // Moving left works too. AppKit groups each event; this manager needs it done by hand.
        undo.beginUndoGrouping()
        store.moveBoard(id: a.id, toIndex: 0, animated: false)
        undo.endUndoGrouping()
        XCTAssertEqual(store.boards.map(\.id), [a.id, b.id, c.id])
    }
}
