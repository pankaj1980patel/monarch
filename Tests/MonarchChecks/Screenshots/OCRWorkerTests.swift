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
}

// Every test must be listed here — a method missing from this list never runs.
extension OCRWorkerTests: Suite {
    static var tests: [Test<OCRWorkerTests>] { [
        ("testEveryModelSurvivesTheHeader", OCRWorkerTests.testEveryModelSurvivesTheHeader),
        ("testAnotherVersionOrMagicIsRefused", OCRWorkerTests.testAnotherVersionOrMagicIsRefused),
        ("testReplyIsLengthPrefixedJSON", OCRWorkerTests.testReplyIsLengthPrefixedJSON),
    ] }
}
