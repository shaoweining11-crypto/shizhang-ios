import Foundation
import AppKit

@main struct OCRTests {
    static func main() async throws {
        let image = NSImage(size: NSSize(width: 1000, height: 1100))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1000, height: 1100).fill()
        let texts = ["Payment Successful", "Merchant: Pine Cafe", "Total ¥28.50", "Transaction Time 2026-12-16 13:30", "Order No. 202612160001"]
        for (index, text) in texts.enumerated() {
            (text as NSString).draw(at: NSPoint(x: 80, y: 950 - index * 145), withAttributes: [
                .font: NSFont.systemFont(ofSize: 46), .foregroundColor: NSColor.black
            ])
        }
        image.unlockFocus()
        let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
        let data = bitmap.representation(using: .png, properties: [:])!
        let receipt = try await ReceiptRecognizer.recognize(data, today: "2026-12-17")
        guard receipt.amount == "28.5", receipt.currency == "CNY", receipt.date == "2026-12-16",
              !receipt.fingerprint.isEmpty, (!receipt.merchant.isEmpty || !receipt.canAutoSave) else {
            throw BookError("OCR fixture mismatch: \(receipt)")
        }
        print("PASS actual Vision OCR → exact amount/date/currency and safe review for uncertain text")
    }
}
