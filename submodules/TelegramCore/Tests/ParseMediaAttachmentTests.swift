import XCTest
import Postbox
import MtProtoKit
import TelegramApi
@testable import TelegramCore

/// A push's `attachb64` media: the server wraps a large Photo or Document in `gzip_packed` (0x3072cfa1), which the NSE's
/// parse used to fail on with 'Type constructor 3072cfa1 not found' (BCD-2).
final class ParseMediaAttachmentTests: XCTestCase {
    private func documentBytes() -> Data {
        let document = Api.Document.document(Api.Document.Cons_document(flags: 0, id: 77, accessHash: 1, fileReference: Buffer(data: Data([1, 2])), date: 0, mimeType: "application/pdf", size: 100, thumbs: nil, videoThumbs: nil, dcId: 2, attributes: []))
        let buffer = Buffer()
        document.serialize(buffer, true)
        return buffer.makeData()
    }
    
    /// The TL `bytes` encoding: a length prefix, the data, zero padding to four bytes.
    private func tlBytes(_ data: Data) -> Data {
        var result = Data()
        if data.count < 254 {
            result.append(UInt8(data.count))
        } else {
            result.append(254)
            result.append(UInt8(data.count & 0xff))
            result.append(UInt8((data.count >> 8) & 0xff))
            result.append(UInt8((data.count >> 16) & 0xff))
        }
        result.append(data)
        while result.count % 4 != 0 {
            result.append(0)
        }
        return result
    }
    
    func testPlainDocumentParses() {
        let media = _internal_parseMediaAttachment(data: self.documentBytes())
        XCTAssertEqual((media as? TelegramMediaFile)?.fileId.id, 77)
    }
    
    func testGzipPackedDocumentParses() {
        guard let compressed = MTGzip.compress(self.documentBytes()) else {
            return XCTFail("compress")
        }
        var packed = Data([0xa1, 0xcf, 0x72, 0x30])
        packed.append(self.tlBytes(compressed))
        let media = _internal_parseMediaAttachment(data: packed)
        XCTAssertEqual((media as? TelegramMediaFile)?.fileId.id, 77)
    }
    
    func testGarbageIsNil() {
        XCTAssertNil(_internal_parseMediaAttachment(data: Data([1, 2, 3])))
    }
}
