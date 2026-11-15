//
//  LivingPosterTiltController.swift
//  Rippple
//
//  Created by Kevin Cador on 06/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import UIKit

/// Turns a finger drag or a hovering pointer into a tilt from -1 to 1 per axis, eased every frame. A drag that starts
/// in the poster's bottom left corner tilts the poster and nothing else, and a touch anywhere else is left to taps,
/// long presses and scrolling.
final class LivingPosterTiltController: NSObject {
    private enum Constant {
        /// Share of the remaining distance covered per 60 Hz frame.
        static let easing: CGFloat = 0.15
        static let longPressDuration: TimeInterval = 0.3
        /// Share of the poster's width and of its height that the area a drag has to start in covers, from the bottom
        /// left corner: a quarter of the poster.
        static let grabShare: CGFloat = 0.5
    }

    /// The eased tilt, and how far the poster is lifted while touched, from 0 to 1.
    var onUpdate: ((CGPoint, CGFloat) -> Void)?

    private weak var view: UIView?
    private lazy var panRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    private lazy var hoverRecognizer = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
    private lazy var longPressRecognizer = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    private lazy var recognizers = [panRecognizer, hoverRecognizer, longPressRecognizer]

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var touchTilt: CGPoint?
    private var hoverTilt: CGPoint?
    private var tilt = CGPoint.zero
    private var lift: CGFloat = 0

    init(view: UIView) {
        self.view = view
        super.init()

        panRecognizer.delegate = self
        panRecognizer.cancelsTouchesInView = false
        panRecognizer.maximumNumberOfTouches = 1

        longPressRecognizer.delegate = self
        longPressRecognizer.cancelsTouchesInView = false
        longPressRecognizer.delaysTouchesEnded = false
        longPressRecognizer.minimumPressDuration = Constant.longPressDuration

        recognizers.forEach { view.addGestureRecognizer($0) }
    }

    func invalidate() {
        displayLink?.invalidate()
        displayLink = nil
        recognizers.forEach { view?.removeGestureRecognizer($0) }
        onUpdate = nil
    }

    // MARK: - Gestures

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            touchTilt = tilt(at: recognizer.location(in: view))
        default:
            touchTilt = nil
        }
        startEasing()
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            hoverTilt = tilt(at: recognizer.location(in: view))
        default:
            hoverTilt = nil
        }
        startEasing()
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        // Back to rest at once.
        touchTilt = nil
        hoverTilt = nil
        tilt = .zero
        lift = 0
        onUpdate?(tilt, lift)
    }

    private func tilt(at location: CGPoint) -> CGPoint {
        guard let bounds = view?.bounds, bounds.width > 0, bounds.height > 0 else { return .zero }
        let x = (location.x - bounds.minX) / bounds.width * 2 - 1
        let y = (location.y - bounds.minY) / bounds.height * 2 - 1
        return CGPoint(x: max(-1, min(1, x)), y: max(-1, min(1, y)))
    }

    private func isInGrabArea(_ location: CGPoint) -> Bool {
        guard let bounds = view?.bounds, bounds.contains(location) else { return false }
        return location.x <= bounds.minX + bounds.width * Constant.grabShare
            && location.y >= bounds.maxY - bounds.height * Constant.grabShare
    }

    // MARK: - Easing

    private var target: (tilt: CGPoint, lift: CGFloat) {
        if let touchTilt = touchTilt {
            return (touchTilt, 1)
        }
        return (hoverTilt ?? .zero, 0)
    }

    private func startEasing() {
        guard displayLink == nil else { return }
        // The link retains the controller until it settles or `invalidate()` runs.
        let displayLink = CADisplayLink(target: self, selector: #selector(step(_:)))
        displayLink.add(to: .main, forMode: .common)
        self.displayLink = displayLink
        lastTimestamp = nil
    }

    @objc private func step(_ displayLink: CADisplayLink) {
        let elapsed = lastTimestamp.map { displayLink.timestamp - $0 } ?? (1.0 / 60.0)
        lastTimestamp = displayLink.timestamp
        let factor = 1 - pow(1 - Constant.easing, CGFloat(elapsed * 60))

        let goal = target
        tilt.x += (goal.tilt.x - tilt.x) * factor
        tilt.y += (goal.tilt.y - tilt.y) * factor
        lift += (goal.lift - lift) * factor

        let isSettled = abs(goal.tilt.x - tilt.x) < 0.001 && abs(goal.tilt.y - tilt.y) < 0.001 && abs(goal.lift - lift) < 0.001
        if isSettled {
            tilt = goal.tilt
            lift = goal.lift
            displayLink.invalidate()
            self.displayLink = nil
        }
        onUpdate?(tilt, lift)
    }
}

// MARK: - UIGestureRecognizerDelegate

extension LivingPosterTiltController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A pointer already tilts by hovering, so its drags keep their usual meaning.
        let isTiltTouch = touch.type != .indirectPointer && isInGrabArea(touch.location(in: view))
        if gestureRecognizer === panRecognizer {
            return isTiltTouch
        }
        if gestureRecognizer === longPressRecognizer {
            return isTiltTouch == false
        }
        return true
    }

    /// A touch in the grab area is there to tilt: the menu, the drag and the scroll wait for the tilt drag to fail, which
    /// only a touch lifted without moving does, so a tap still goes through.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return gestureRecognizer === panRecognizer && recognizers.contains(otherGestureRecognizer) == false
    }

    /// The tilt drag runs alone. The reset runs alongside everything so it never delays them.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return gestureRecognizer !== panRecognizer
    }
}
