import CoreGraphics
import Foundation
import Vision

enum OCR {
    struct Result: Sendable {
        var text: String
        var codes: [String]
        var isEmpty: Bool { text.isEmpty && codes.isEmpty }

        var combined: String {
            var parts: [String] = []
            if !text.isEmpty { parts.append(text) }
            for c in codes where !text.contains(c) { parts.append(c) }
            return parts.joined(separator: "\n\n")
        }
    }

    static func recognize(_ image: CGImage) async -> Result {
        await Task.detached(priority: .userInitiated) { () -> Result in
            let textReq = VNRecognizeTextRequest()
            textReq.recognitionLevel = .accurate
            textReq.usesLanguageCorrection = true
            textReq.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            let codeReq = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([textReq, codeReq])
            } catch {
                // Retry with English only in case the language combo is unsupported.
                textReq.recognitionLanguages = ["en-US"]
                try? VNImageRequestHandler(cgImage: image, options: [:]).perform([textReq])
            }
            let text = layout(textReq.results ?? [])
            let codes = (codeReq.results ?? []).compactMap { $0.payloadStringValue }
            return Result(text: text, codes: Array(NSOrderedSet(array: codes)) as? [String] ?? codes)
        }.value
    }

    /// Groups observations into visual lines (top→bottom, left→right).
    static func layout(_ observations: [VNRecognizedTextObservation]) -> String {
        struct Item { let s: String; let box: CGRect }
        let items = observations.compactMap { o -> Item? in
            guard let c = o.topCandidates(1).first else { return nil }
            return Item(s: c.string, box: o.boundingBox)
        }.sorted { $0.box.midY > $1.box.midY }

        var lines: [[Item]] = []
        for it in items {
            if let ref = lines.last?.first,
               abs(ref.box.midY - it.box.midY) < min(ref.box.height, it.box.height) * 0.5 {
                lines[lines.count - 1].append(it)
            } else {
                lines.append([it])
            }
        }
        return lines.map { line in
            let parts = line.sorted { $0.box.minX < $1.box.minX }.map(\.s)
            var out = ""
            for p in parts {
                if let last = out.last, let first = p.first, !(isCJK(last) && isCJK(first)) {
                    out += " "
                }
                out += p
            }
            return out
        }.joined(separator: "\n")
    }

    private static func isCJK(_ c: Character) -> Bool {
        guard let s = c.unicodeScalars.first else { return false }
        switch s.value {
        case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }
}
