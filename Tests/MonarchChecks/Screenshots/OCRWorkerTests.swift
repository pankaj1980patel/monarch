import Foundation
import OCRKit

/// The shared text reader's request header and reply framing.
struct OCRWorkerTests {
    private func parsed(_ data: Data) -> OCRWorker.Header? {
        guard let h = OCRWorker.parseHeader(data.prefix(12)) else { return nil }
        let name = data.dropFirst(12)
        guard name.count == h.nameLength else { return nil }
        return OCRWorker.header(magic: h.magic, version: h.version, name: Data(name))
    }

    func testEveryModelSurvivesTheHeader() {
        for m in TextRecognitionChild.Model.allCases {
            expect(parsed(OCRWorker.requestHeader(m)) == .model(m))
        }
    }

    func testAnotherVersionOrMagicIsRefused() {
        var other = OCRWorker.requestHeader(.older)
        other.replaceSubrange(4..<8, with: withUnsafeBytes(of: OCRWorker.protocolVersion + 1) { Data($0) })
        expect(parsed(other) == .otherVersion(OCRWorker.protocolVersion + 1))
        var junk = OCRWorker.requestHeader(.older)
        junk[0] ^= 0xFF
        expect(parsed(junk) == .invalid)
        expect(OCRWorker.header(magic: OCRWorker.requestMagic, version: OCRWorker.protocolVersion, name: Data("best".utf8)) == .invalid)
        expect(OCRWorker.parseHeader(Data(count: 11)) == nil)
    }

    func testReplyIsLengthPrefixedJSON() throws {
        var reply = TextRecognitionChild.Reply()
        reply.model = "fast"
        reply.items = [RecognizedItem(text: "Hi", x: 0, y: 0, width: 1, height: 1)]
        let framed = OCRWorker.frame(reply)
        let length = Int(framed.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        expect(length == framed.count - 4)
        let back = try JSONDecoder().decode(TextRecognitionChild.Reply.self, from: framed.dropFirst(4))
        expect(back.model == "fast" && back.items.first?.text == "Hi")
    }

    /// The worker stays for Monarch and Monarch Shot wherever they're installed, not for its own
    /// helper (whose executable is MonarchOCR) or apps that merely start with the name.
    func testWorkerStaysOnlyForMonarchAndMonarchShot() {
        expect(OCRWorker.isClient(path: "/Applications/Monarch.app/Contents/MacOS/Monarch"))
        expect(OCRWorker.isClient(path: "/Users/me/Applications/Monarch Shot.app/Contents/MacOS/MonarchShot"))
        expect(!OCRWorker.isClient(path: "/Applications/Monarch.app/Contents/Helpers/Monarch OCR.app/Contents/MacOS/MonarchOCR"))
        expect(!OCRWorker.isClient(path: "/Applications/Monarch Displays.app/Contents/MacOS/MonarchDisplays"))
        expect(!OCRWorker.isClient(path: "/Applications/Monarchy.app/Contents/MacOS/Monarchy"))
        expect(!OCRWorker.isClient(path: "/usr/local/bin/Monarch"))
    }
}

// Every test must be listed here — a method missing from this list never runs.
extension OCRWorkerTests: Suite {
    static var tests: [Test<OCRWorkerTests>] { [
        ("testEveryModelSurvivesTheHeader", OCRWorkerTests.testEveryModelSurvivesTheHeader),
        ("testAnotherVersionOrMagicIsRefused", OCRWorkerTests.testAnotherVersionOrMagicIsRefused),
        ("testReplyIsLengthPrefixedJSON", OCRWorkerTests.testReplyIsLengthPrefixedJSON),
        ("testWorkerStaysOnlyForMonarchAndMonarchShot", OCRWorkerTests.testWorkerStaysOnlyForMonarchAndMonarchShot),
    ] }
}
