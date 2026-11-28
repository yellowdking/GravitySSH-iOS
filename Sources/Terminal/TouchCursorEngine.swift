import CoreGraphics
import Foundation

struct TouchCursorStep: Equatable, Sendable {
    let dir: CursorDir
    let count: Int
    var direction: CursorDir { dir }
}

struct VelocitySample: Equatable, Sendable {
    let gain: CGFloat
    let speedPtPerSec: CGFloat
    let zoneLabel: String
}

struct DragResult: Equatable, Sendable {
    let steps: [TouchCursorStep]
    let velocity: VelocitySample
}

struct FlingPulse: Equatable, Sendable {
    let delayMs: Int64
    let step: TouchCursorStep
}

final class TouchCursorEngine: @unchecked Sendable {
    var sensitivity: TouchSensitivity

    private var accumX: CGFloat = 0
    private var accumY: CGFloat = 0
    private var smoothedSpeed: CGFloat = 0
    private var hasSpeed: Bool = false

    init(sensitivity: TouchSensitivity = .standard) {
        self.sensitivity = sensitivity
    }

    func computeGain(_ speedPtPerSec: CGFloat) -> VelocitySample {
        computeGain(speedPtPerSec: speedPtPerSec)
    }

    func computeGain(speedPtPerSec: CGFloat) -> VelocitySample {
        let s = (speedPtPerSec.isFinite && speedPtPerSec > 0) ? speedPtPerSec : 0
        if s < 110 {
            let t = max(0, min(1, s / 110))
            let gain = 0.55 + 0.30 * t * t * (3 - 2 * t)
            return VelocitySample(gain: gain, speedPtPerSec: s, zoneLabel: "精准")
        }
        if s <= 360 {
            let t = max(0, min(1, (s - 110) / 250))
            let gain = 0.85 + 1.15 * CGFloat(pow(Double(t), 1.1))
            return VelocitySample(gain: gain, speedPtPerSec: s, zoneLabel: "标准")
        }
        let maxG = max(2.0, sensitivity.maxGain)
        let t = max(0, min(1, (s - 360) / 1040))
        let gain = 2.0 + (maxG - 2.0) * CGFloat(pow(Double(t), 0.82))
        return VelocitySample(gain: gain, speedPtPerSec: s, zoneLabel: "加速")
    }

    func onDragDelta(
        dxPt: CGFloat,
        dyPt: CGFloat,
        dtSec: CGFloat,
        cellWidthPt: CGFloat,
        cellHeightPt: CGFloat,
        axisLock: Bool = true
    ) -> DragResult {
        let dx = finite(dxPt)
        let dy = finite(dyPt)
        let dt = max(0.004, min(0.15, finite(dtSec, fallback: 0.016)))
        let cellW = max(4, finite(cellWidthPt, fallback: 8))
        let cellH = max(4, finite(cellHeightPt, fallback: 16))

        let instant = hypot(dx, dy) / dt
        if !hasSpeed {
            hasSpeed = true
            smoothedSpeed = instant
        } else {
            smoothedSpeed = 0.42 * instant + 0.58 * smoothedSpeed
        }
        let sample = computeGain(speedPtPerSec: smoothedSpeed)

        var effDx = dx
        var effDy = dy
        if axisLock {
            if abs(dx) > 2.2 * abs(dy) {
                effDy = dy * 0.15
                accumY *= 0.60
            } else if abs(dy) > 2.2 * abs(dx) {
                effDx = dx * 0.15
                accumX *= 0.60
            }
        }

        let scale = sample.gain * sensitivity.baseScale
        accumX += (effDx / cellW) * scale
        accumY += (effDy / cellH) * scale

        let rawX = Int(accumX)
        let rawY = Int(accumY)
        let total = abs(rawX) + abs(rawY)
        let emitX: Int
        let emitY: Int
        if total <= 12 {
            emitX = rawX
            emitY = rawY
            accumX -= CGFloat(emitX)
            accumY -= CGFloat(emitY)
        } else {
            let ratio = 12.0 / CGFloat(total)
            var sx = Int(CGFloat(rawX) * ratio)
            var sy = Int(CGFloat(rawY) * ratio)
            if sx == 0 && sy == 0 {
                if abs(rawX) >= abs(rawY) {
                    sx = rawX > 0 ? 1 : -1
                } else {
                    sy = rawY > 0 ? 1 : -1
                }
            }
            emitX = sx
            emitY = sy
            accumX = max(-0.99, min(0.99, accumX - CGFloat(emitX)))
            accumY = max(-0.99, min(0.99, accumY - CGFloat(emitY)))
        }
        return DragResult(steps: stepsFor(dRow: emitY, dCol: emitX), velocity: sample)
    }

    func computeFlingSchedule(
        vxPtPerSec: CGFloat,
        vyPtPerSec: CGFloat,
        cellWidthPt: CGFloat,
        cellHeightPt: CGFloat
    ) -> [FlingPulse] {
        let vx = finite(vxPtPerSec)
        let vy = finite(vyPtPerSec)
        guard hypot(vx, vy) > 420 else { return [] }

        let effVx: CGFloat = abs(vy) > 2.2 * abs(vx) ? 0 : vx
        let effVy: CGFloat = abs(vx) > 2.2 * abs(vy) ? 0 : vy
        let cpsX = abs(effVx) / max(4, finite(cellWidthPt, fallback: 8))
        let cpsY = abs(effVy) / max(4, finite(cellHeightPt, fallback: 16))
        let totalSteps = max(2, min(20, Int((hypot(cpsX, cpsY) * 0.10 * sensitivity.baseScale).rounded())))
        let n = max(2, min(8, totalSteps))
        let endDelay = max(36.0, min(70.0, 36.0 + Double(n - 2) * 5.67))
        let dirX: CursorDir = effVx >= 0 ? .right : .left
        let dirY: CursorDir = effVy >= 0 ? .down : .up
        let weightX = cpsX / max(0.0001, cpsX + cpsY)

        var errX: CGFloat = 0
        var rem = totalSteps
        var totalMs: Int64 = 0
        var prevMs: Int64 = 0
        var out: [FlingPulse] = []
        out.reserveCapacity(n)

        for i in 0..<n {
            let remP = n - i
            let frac = Double(i) / Double(max(1, n - 1))
            var ms = Int64((18.0 * pow(endDelay / 18.0, frac)).rounded())
            if ms <= prevMs { ms = prevMs + 1 }
            if totalMs + ms > 340 { break }
            let extra = max(0, rem - remP)
            let rawCnt = extra > 0 ? (1 + min(2, (extra + remP - 1) / remP)) : 1
            let cnt = min(rem, rawCnt)
            let dir: CursorDir
            if cpsY == 0 {
                dir = dirX
            } else if cpsX == 0 {
                dir = dirY
            } else {
                errX += weightX
                if errX >= 0.5 {
                    errX -= 1.0
                    dir = dirX
                } else {
                    dir = dirY
                }
            }
            out.append(FlingPulse(delayMs: ms, step: TouchCursorStep(dir: dir, count: cnt)))
            totalMs += ms
            prevMs = ms
            rem -= cnt
            if rem <= 0 { break }
        }
        return out
    }

    func computeTapToCursorSteps(
        cursorRow: Int,
        cursorCol: Int,
        targetRow: Int,
        targetCol: Int,
        screenRows: Int,
        screenCols: Int
    ) -> [TouchCursorStep] {
        guard screenRows > 0, screenCols > 0 else { return [] }
        let dRow = max(0, min(screenRows - 1, targetRow)) - max(0, min(screenRows - 1, cursorRow))
        let dCol = max(0, min(screenCols - 1, targetCol)) - max(0, min(screenCols - 1, cursorCol))
        return stepsFor(dRow: dRow, dCol: dCol)
    }

    func reset() {
        accumX = 0
        accumY = 0
        smoothedSpeed = 0
        hasSpeed = false
    }

    private func stepsFor(dRow: Int, dCol: Int) -> [TouchCursorStep] {
        var steps: [TouchCursorStep] = []
        if dRow > 0 {
            steps.append(TouchCursorStep(dir: .down, count: dRow))
        } else if dRow < 0 {
            steps.append(TouchCursorStep(dir: .up, count: -dRow))
        }
        if dCol > 0 {
            steps.append(TouchCursorStep(dir: .right, count: dCol))
        } else if dCol < 0 {
            steps.append(TouchCursorStep(dir: .left, count: -dCol))
        }
        return steps
    }

    private func finite(_ v: CGFloat, fallback: CGFloat = 0) -> CGFloat {
        v.isFinite ? v : fallback
    }
}
