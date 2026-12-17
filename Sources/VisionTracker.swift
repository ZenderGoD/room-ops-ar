import Foundation
import Vision
import CoreVideo
import CoreGraphics

/// On-device Apple Vision real-time person & headshot detector for Live Tag / 1v1 Duel.
final class VisionTracker {
    private let queue = DispatchQueue(label: "com.zendergod.arfps.vision", qos: .userInteractive)
    private var isBusy = false
    private var lastRun: CFTimeInterval = 0
    private let minInterval: CFTimeInterval = 0.08 // ~12.5 Hz (keeps ARKit 60fps silky)

    func process(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, onResult: @escaping ([DetectedPerson]) -> Void) {
        let now = CFAbsoluteTimeGetCurrent()
        guard !isBusy, now - lastRun >= minInterval else { return }
        isBusy = true
        lastRun = now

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
                    // Convert Vision bottom-left coords to top-left screen coords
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
                    onResult(people)
                }
            } catch {
                // Non-fatal frame skip
            }
        }
    }
}
