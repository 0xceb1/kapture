import CoreGraphics
import Foundation

/// Stitches successive frames of a vertically scrolling region into one tall image.
///
/// Each frame is reduced to per-row hashes. Rows that stay identical at the top/bottom between frames
/// (sticky headers / footers) are detected once and kept out of matching, so they appear only once.
/// For each new frame we search for the vertical shift `dy` that best aligns it with the previous
/// accepted frame and append the `dy` newly revealed rows.
final class Stitcher: @unchecked Sendable {
    enum AddResult: Equatable {
        case first
        case appended(Int)
        case noMovement
        case noMatch
        case limitReached
    }

    struct Frame {
        let image: CGImage
        let rows: [UInt64]
        let blank: [Bool]
    }

    let maxHeight: Int
    /// Columns at the right edge ignored while hashing (overlay scrollbars appear there).
    private let ignoreRight: Int
    private var first: Frame?
    private var reference: Frame?
    private var last: Frame?
    private var slices: [CGImage] = []
    private var topStatic: Int?
    private var bottomStatic = 0
    private(set) var totalHeight = 0
    private(set) var stallCount = 0
    private(set) var frameWidth = 0
    private(set) var frameHeight = 0

    init(pixelsPerPoint: CGFloat, maxHeight: Int = 40_000) {
        self.maxHeight = maxHeight
        ignoreRight = Int(18 * pixelsPerPoint)
    }

    private let lock = NSLock()

    var hasContent: Bool { lock.withLock { first != nil } }

    func add(_ image: CGImage) -> AddResult {
        lock.withLock { addLocked(image) }
    }

    func compose() -> CGImage? {
        lock.withLock { composeLocked() }
    }

    private func addLocked(_ image: CGImage) -> AddResult {
        guard let frame = makeFrame(image) else { return .noMatch }
        guard let ref = reference else {
            first = frame
            reference = frame
            last = frame
            frameWidth = image.width
            frameHeight = image.height
            totalHeight = image.height
            return .first
        }
        guard image.width == frameWidth, image.height == frameHeight else { return .noMatch }
        if frame.rows == ref.rows {
            stallCount += 1
            return .noMovement
        }
        let h = frameHeight
        let (top, bottom): (Int, Int)
        if let t = topStatic {
            (top, bottom) = (t, bottomStatic)
        } else {
            (top, bottom) = detectStatic(ref, frame)
        }
        let start = top, end = h - bottom
        guard end - start > 40 else { return .noMatch }
        guard let dy = findOffset(ref, frame, start: start, end: end) else {
            stallCount += 1
            return .noMatch
        }
        if dy == 0 {
            stallCount += 1
            return .noMovement
        }
        if totalHeight + dy > maxHeight { return .limitReached }
        if topStatic == nil {
            topStatic = top
            bottomStatic = bottom
        }
        guard let slice = image.cropping(to: CGRect(x: 0, y: end - dy, width: frameWidth, height: dy)) else { return .noMatch }
        slices.append(slice)
        reference = frame
        last = frame
        stallCount = 0
        totalHeight += dy
        return .appended(dy)
    }

    private func composeLocked() -> CGImage? {
        guard let first, let last else { return nil }
        guard topStatic != nil, !slices.isEmpty else { return first.image }
        let w = frameWidth, h = frameHeight
        let bottom = bottomStatic
        let total = (h - bottom) + slices.reduce(0) { $0 + $1.height } + bottom
        let space = first.image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: total, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var y = 0  // from the top
        func put(_ img: CGImage) {
            ctx.draw(img, in: CGRect(x: 0, y: total - y - img.height, width: img.width, height: img.height))
            y += img.height
        }
        if let head = first.image.cropping(to: CGRect(x: 0, y: 0, width: w, height: h - bottom)) { put(head) }
        for s in slices { put(s) }
        if bottom > 0, let tail = last.image.cropping(to: CGRect(x: 0, y: h - bottom, width: w, height: bottom)) { put(tail) }
        return ctx.makeImage()
    }

    // MARK: Internals

    private func makeFrame(_ image: CGImage) -> Frame? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let bytesPerRow = w * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * h)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let usable = max(1, w - min(ignoreRight, w / 4))
        var rows = [UInt64](repeating: 0, count: h)
        var blank = [Bool](repeating: true, count: h)
        data.withUnsafeBytes { raw in
            let px = raw.bindMemory(to: UInt32.self)
            for y in 0..<h {
                // CGContext rows are stored top-first in memory for this bitmap.
                let base = y * w
                var hash: UInt64 = 0xcbf2_9ce4_8422_2325
                let firstPx = px[base]
                var isBlank = true
                var x = 0
                while x < usable {
                    let v = px[base + x]
                    if v != firstPx { isBlank = false }
                    hash = (hash ^ UInt64(v)) &* 0x0000_0100_0000_01B3
                    x += 2
                }
                rows[y] = hash
                blank[y] = isBlank
            }
        }
        return Frame(image: image, rows: rows, blank: blank)
    }

    private func detectStatic(_ a: Frame, _ b: Frame) -> (Int, Int) {
        let h = a.rows.count
        let cap = Int(Double(h) * 0.3)
        var top = 0
        while top < cap && a.rows[top] == b.rows[top] { top += 1 }
        var bottom = 0
        while bottom < cap && a.rows[h - 1 - bottom] == b.rows[h - 1 - bottom] { bottom += 1 }
        return (top, bottom)
    }

    /// Finds dy ≥ 0 such that ref rows [start+dy, end) == cur rows [start, end-dy).
    private func findOffset(_ ref: Frame, _ cur: Frame, start: Int, end: Int) -> Int? {
        let moving = end - start
        let minOverlap = max(24, moving / 10)
        guard moving > minOverlap else { return nil }
        var bestDy = -1
        var bestScore = 0.0
        ref.rows.withUnsafeBufferPointer { rr in
            cur.rows.withUnsafeBufferPointer { cr in
                ref.blank.withUnsafeBufferPointer { rb in
                    for dy in 0...(moving - minOverlap) {
                        let n = moving - dy
                        let allowedMiss = max(1, n / 20)
                        var miss = 0, considered = 0, matched = 0
                        var i = 0
                        while i < n {
                            let ri = start + dy + i, ci = start + i
                            if !rb[ri] {
                                considered += 1
                                if rr[ri] == cr[ci] { matched += 1 } else {
                                    miss += 1
                                    if miss > allowedMiss { break }
                                }
                            } else if rr[ri] != cr[ci] {
                                miss += 1
                                if miss > allowedMiss { break }
                            }
                            i += 1
                        }
                        if miss > allowedMiss || considered < 8 { continue }
                        let score = Double(matched) / Double(considered)
                        if score > bestScore + 1e-9 {
                            bestScore = score
                            bestDy = dy
                            if score >= 0.999 && dy > 0 { return }
                        }
                    }
                }
            }
        }
        return bestDy >= 0 && bestScore >= 0.9 ? bestDy : nil
    }
}
