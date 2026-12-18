import Foundation
import Vision
import CoreVideo
import CoreGraphics
import UIKit

/// On-device Apple Vision real-time person & headshot detector + pixel-accurate person matte cover check.
final class VisionTracker {
    private let queue = DispatchQueue(label: "com.zendergod.arfps.vision", qos: .userInteractive)
    private var isBusy = false
    private var lastRun: CFTimeInterval = 0
    private let minInterval: CFTimeInterval = 0.08 // ~12.5 Hz (keeps ARKit 60fps silky)

    /// Maps current UI/device orientation to the proper EXIF orientation for rear ARKit camera frames.
    @MainActor
    static func currentCameraOrientation() -> CGImagePropertyOrientation {
        switch UIDevice.current.orientation {
        case .portrait: return .right
        case .portraitUpsideDown: return .left
        case .landscapeLeft: return .up
        case .landscapeRight: return .down
        default:
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                switch scene.interfaceOrientation {
                case .portrait: return .right
                case .portraitUpsideDown: return .left
                case .landscapeRight: return .up
                case .landscapeLeft: return .down
                default: return .up
                }
            }
            return .up
        }
    }

    /// Samples ARKit's person-segmentation matte right at screen center (0.5, 0.5).
    /// Returns `true` if an exposed person pixel is under the crosshair, `false` if blocked by a chair/wall,
    /// or `nil` if segmentation isn't available on this frame.
    static func isCenterPixelPerson(segmentationBuffer: CVPixelBuffer?) -> Bool? {
        guard let buf = segmentationBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buf, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buf, .readOnly) }

        let width = CVPixelBufferGetWidth(buf)
        let height = CVPixelBufferGetHeight(buf)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buf)
        guard width >= 10, height >= 10, let base = CVPixelBufferGetBaseAddress(buf) else { return nil }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let cx = width / 2
        let cy = height / 2
        var hits = 0
        var total = 0
        for dy in -2...2 {
            let row = (cy + dy) * bytesPerRow
            for dx in -2...2 {
                let val = ptr[row + cx + dx]
                if val >= 128 { hits += 1 }
                total += 1
            }
        }
        return total > 0 ? (hits * 3 >= total) : nil
    }

    func process(
        pixelBuffer: CVPixelBuffer,
        segmentationBuffer: CVPixelBuffer?,
        orientation: CGImagePropertyOrientation,
        onResult: @escaping ([DetectedPerson], Bool?) -> Void
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        guard !isBusy, now - lastRun >= minInterval else { return }
        isBusy = true
        lastRun = now

        let centerIsPerson = Self.isCenterPixelPerson(segmentationBuffer: segmentationBuffer)

        queue.async { [weak self] in
            defer { self?.isBusy = false }
            let request = VNDetectHumanRectanglesRequest()
            request.upperBodyOnly = false
            let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
            do {
                try handler.perform([request])
                let obs = request.results ?? []
                let people: [DetectedPerson] = obs.compactMap { r in
                    guard r.confidence >= 0.45 else { return nil }
                    let vb = r.boundingBox
                    let box = CGRect(
                        x: vb.minX,
                        y: 1.0 - vb.maxY,
                        width: vb.width,
                        height: vb.height
                    )
                    let head = CGPoint(x: box.midX, y: box.minY + box.height * 0.14)
                    return DetectedPerson(boundingBox: box, headPoint: head, confidence: r.confidence)
                }
                DispatchQueue.main.async {
                    onResult(people, centerIsPerson)
                }
            } catch {
                // Non-fatal frame skip
            }
        }
    }
}
