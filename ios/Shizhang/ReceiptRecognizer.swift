import Foundation
import Vision
import ImageIO
import CryptoKit

enum ReceiptRecognizer {
    /// Apple's bundled Vision OCR model; no remote model, upload or downloaded weights.
    static func recognize(_ data: Data, today: String) async throws -> ReceiptDraft {
        guard !data.isEmpty, data.count <= 20 * 1024 * 1024 else { throw BookError("Please choose a screenshot of 20 MiB or less.") }
        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 2600
                  ] as CFDictionary) else { throw BookError("Cannot read this image; please choose a PNG, JPEG, or HEIC screenshot.") }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: image).perform([request])
            try Task.checkCancellation()
            let observations = (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            var rows: [[VNRecognizedTextObservation]] = []
            for item in observations {
                if let index = rows.indices.last, let anchor = rows[index].first,
                   abs(anchor.boundingBox.midY - item.boundingBox.midY) < min(anchor.boundingBox.height, item.boundingBox.height) * 0.45 {
                    rows[index].append(item)
                } else { rows.append([item]) }
            }
            let lines = rows.compactMap { row -> ReceiptLine? in
                let words = row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }.compactMap { $0.topCandidates(1).first }
                guard !words.isEmpty else { return nil }
                return ReceiptLine(text: words.map(\.string).joined(separator: " "), confidence: words.map(\.confidence).min() ?? 0)
            }
            guard !lines.isEmpty else { throw BookError("No text was recognized; please use a clearer payment details screenshot.") }
            let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            var draft = ReceiptParser.parse(lines, fingerprint: fingerprint, today: today)
            draft.original = data
            return draft
        }.value
    }
}
