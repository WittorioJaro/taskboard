import CoreGraphics
import Foundation

struct BoardTabReorderLayout: Equatable, Sendable {
    static let tabSpacing: CGFloat = 6
    static let holdDuration: Duration = .milliseconds(320)
    static let horizontalActivationDistance: CGFloat = 22
    static let horizontalDominanceRatio: CGFloat = 1.35
    static let holdCancelDrift: CGFloat = 14
    static let clickHitSlop: CGFloat = 10
    static let untouchedHoldClickSlop: CGFloat = 8
    static let boundaryHysteresis: CGFloat = 4
    static let edgeElasticMargin: CGFloat = 8

    let frames: [CGRect]
    let draggedIndex: Int
    let spacing: CGFloat

    init?(frames: [CGRect], draggedIndex: Int, spacing: CGFloat = Self.tabSpacing) {
        guard frames.count > 1, frames.indices.contains(draggedIndex) else {
            return nil
        }
        self.frames = frames
        self.draggedIndex = draggedIndex
        self.spacing = spacing
    }

    static func shouldActivateByDrag(translation: CGSize) -> Bool {
        let horizontal = abs(translation.width)
        let vertical = abs(translation.height)
        return horizontal >= horizontalActivationDistance
            && horizontal > vertical * horizontalDominanceRatio
    }

    static func shouldActivateByHold(translation: CGSize) -> Bool {
        hypot(translation.width, translation.height) <= holdCancelDrift
    }

    static func shouldSelectOnRelease(
        endLocation: CGPoint,
        tabFrame: CGRect?,
        didReorder: Bool,
        didMoveSlot: Bool,
        totalTranslation: CGSize
    ) -> Bool {
        if didMoveSlot {
            return false
        }
        if didReorder {
            return hypot(totalTranslation.width, totalTranslation.height) < untouchedHoldClickSlop
        }
        if let tabFrame {
            return tabFrame.insetBy(dx: -clickHitSlop, dy: -clickHitSlop).contains(endLocation)
        }
        return hypot(totalTranslation.width, totalTranslation.height) <= clickHitSlop
    }

    private var stripOriginX: CGFloat {
        frames[0].minX
    }

    private var draggedFrame: CGRect {
        frames[draggedIndex]
    }

    private var remainingWidths: [CGFloat] {
        frames.enumerated().compactMap { index, frame in
            index == draggedIndex ? nil : frame.width
        }
    }

    func slotMinX(for slot: Int) -> CGFloat {
        let clampedSlot = min(max(slot, 0), frames.count - 1)
        let leadingWidth = remainingWidths.prefix(clampedSlot).reduce(0, +)
        return stripOriginX + leadingWidth + CGFloat(clampedSlot) * spacing
    }

    func slotMidX(for slot: Int) -> CGFloat {
        slotMinX(for: slot) + draggedFrame.width / 2
    }

    func clampedTranslation(for rawTranslationX: CGFloat) -> CGFloat {
        let minAllowedLeft = slotMinX(for: 0) - Self.edgeElasticMargin
        let maxAllowedLeft = slotMinX(for: frames.count - 1) + Self.edgeElasticMargin
        let minTranslation = minAllowedLeft - draggedFrame.minX
        let maxTranslation = maxAllowedLeft - draggedFrame.minX
        return min(max(rawTranslationX, minTranslation), maxTranslation)
    }

    func targetIndex(
        forTranslationX translationX: CGFloat,
        currentTargetIndex: Int,
        hysteresis: CGFloat = Self.boundaryHysteresis
    ) -> Int {
        let clamped = clampedTranslation(for: translationX)
        let visualMidX = draggedFrame.midX + clamped
        var candidate = min(max(currentTargetIndex, 0), frames.count - 1)

        while candidate < frames.count - 1 {
            let boundary = (slotMidX(for: candidate) + slotMidX(for: candidate + 1)) / 2
            if visualMidX > boundary + hysteresis {
                candidate += 1
            } else {
                break
            }
        }

        while candidate > 0 {
            let boundary = (slotMidX(for: candidate - 1) + slotMidX(for: candidate)) / 2
            if visualMidX < boundary - hysteresis {
                candidate -= 1
            } else {
                break
            }
        }

        return candidate
    }

    func offsetX(for index: Int, targetIndex: Int, translationX: CGFloat) -> CGFloat {
        if index == draggedIndex {
            return clampedTranslation(for: translationX)
        }
        let shift = draggedFrame.width + spacing
        if targetIndex > draggedIndex, index > draggedIndex, index <= targetIndex {
            return -shift
        }
        if targetIndex < draggedIndex, index >= targetIndex, index < draggedIndex {
            return shift
        }
        return 0
    }

    func settlingResidualX(forTranslationX translationX: CGFloat, targetIndex: Int) -> CGFloat {
        let clamped = clampedTranslation(for: translationX)
        let visualMinX = draggedFrame.minX + clamped
        return visualMinX - slotMinX(for: targetIndex)
    }
}
