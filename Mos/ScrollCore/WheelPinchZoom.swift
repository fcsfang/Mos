// Quartz gesture encoding adapted from LinearMouse's GestureKit.
// https://github.com/linearmouse/linearmouse/tree/v0.13.0/Modules/GestureKit
// Copyright (c) 2021-2026 LinearMouse
// SPDX-License-Identifier: MIT
// The MIT license for this portion is in LinearMouse-LICENSE.txt.

import Cocoa

/// Converts Command + vertical mouse wheel input to an AppKit magnification gesture.
final class WheelPinchZoom {
    static let preferenceKey = "commandWheelPinchZoom"
    private static let speedKey = "commandWheelPinchZoomSpeed"
    static let speedRange = 0.5...2.0

    static var savedSpeed: Double {
        get {
            let speed = UserDefaults.standard.object(forKey: speedKey) as? Double ?? 1
            return normalizedSpeed(speed)
        }
        set {
            UserDefaults.standard.set(normalizedSpeed(newValue), forKey: speedKey)
        }
    }

    private static func normalizedSpeed(_ speed: Double) -> Double {
        guard speed.isFinite else { return 1 }
        return min(speedRange.upperBound, max(speedRange.lowerBound, speed))
    }

    private enum Phase: Int64 {
        case began = 1, changed = 2, ended = 4
    }

    private static let magnificationField = CGEventField(rawValue: 113)!
    private static let frameInterval = 1.0 / 60.0
    private static let inputGain = 0.002
    private static let maxInput = 0.05
    private static let maxPending = 0.16
    private static let maxFrameStep = 0.014
    private static let tailThreshold = 0.00015
    private static let shortcutModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    var speed = 1.0
    private let post: (CGEvent) -> Void
    private var lastLocation: CGPoint?
    private var frameTimer: Timer?
    private var pendingLogScale = 0.0
    private var gestureTarget: Int64?

    init(post: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        self.post = post
    }

    static func isShortcut(_ flags: CGEventFlags) -> Bool {
        flags.intersection(shortcutModifiers) == .maskCommand
    }

    /// The caller supplies a real mouse-wheel delta and decides which axes to consume.
    func consume(_ scroll: CGEvent, verticalDelta: Double) -> Bool {
        guard Self.isShortcut(scroll.flags), verticalDelta.isFinite, verticalDelta != 0 else { return false }
        let target = scroll.getIntegerValueField(.eventTargetUnixProcessID)
        if gestureTarget != target {
            end()
        }
        if lastLocation == nil {
            guard let begin = makeEvent(.began, location: scroll.location) else { return false }
            post(begin)
            gestureTarget = target
        }
        lastLocation = scroll.location
        // Accumulate log scale so splitting a tick across frames preserves its total scale.
        let input = max(-Self.maxInput, min(Self.maxInput, -verticalDelta * Self.inputGain))
        pendingLogScale = max(-Self.maxPending, min(Self.maxPending, pendingLogScale + input))
        if frameTimer == nil {
            let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
                self?.advanceFrame()
            }
            frameTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        return true
    }

    func advanceFrame() {
        guard let location = lastLocation else { return }
        let isFinalFrame = abs(pendingLogScale) <= Self.tailThreshold
        let interpolated = Interpolator.lerp(src: 0, dest: pendingLogScale, trans: 0.28)
        let step = isFinalFrame ? pendingLogScale : max(-Self.maxFrameStep, min(Self.maxFrameStep, interpolated))
        // Apply the speed after smoothing so a full buffer still responds to the slider.
        if step != 0, let event = makeEvent(.changed, location: location, magnification: expm1(step * speed)) {
            pendingLogScale -= step
            post(event)
        }
        if isFinalFrame { end() }
    }

    func end() {
        frameTimer?.invalidate()
        frameTimer = nil
        pendingLogScale = 0
        gestureTarget = nil
        guard let location = lastLocation else { return }
        lastLocation = nil
        if let event = makeEvent(.ended, location: location) {
            post(event)
        }
    }

    private func makeEvent(_ phase: Phase, location: CGPoint, magnification: Double = 0) -> CGEvent? {
        guard let event = CGEvent(source: nil), let type = CGEventType.appKitGesture else { return nil }
        event.type = type
        event.flags = []
        event.location = location
        event.setIntegerValueField(TrackpadEventField.gestureSubtype, value: 8)
        event.setIntegerValueField(TrackpadEventField.gesturePhase, value: phase.rawValue)
        event.setDoubleValueField(Self.magnificationField, value: magnification)
        return event
    }
}
