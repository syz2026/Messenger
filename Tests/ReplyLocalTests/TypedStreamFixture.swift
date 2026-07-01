import Foundation

/// Synthesizes `attributedBody`-shaped typedstream blobs for tests, matching the
/// real layout closely enough to exercise `AttributedBodyDecoder`:
///   <header> [0x01,0x2b] <length> <utf8 text> [0x86,0x84] <trailer>
///
/// Short strings (< 128 bytes) use a single length byte (clean-UTF-8 path);
/// longer strings use the `0x81 <u16le>` marker (lossy path), exactly the two
/// cases the decoder distinguishes.
enum TypedStreamFixture {
    static func makeAttributedBody(_ text: String) -> Data {
        var blob: [UInt8] = header
        blob += [0x01, 0x2b] // start marker (SOH, '+')

        let textBytes = Array(text.utf8)
        if textBytes.count < 0x80 {
            blob.append(UInt8(textBytes.count))
        } else {
            let n = textBytes.count
            blob += [0x81, UInt8(n & 0xff), UInt8((n >> 8) & 0xff)]
        }
        blob += textBytes
        blob += [0x86, 0x84] // end marker
        blob += Array("iI\u{01}\u{06}".utf8) // arbitrary trailer (attribute runs in real data)
        return Data(blob)
    }

    /// A plausible streamtyped header. Its exact bytes don't matter (the decoder
    /// scans for the start marker), but it must not contain the start/end markers.
    private static let header: [UInt8] = {
        var h: [UInt8] = [0x04, 0x0b]
        h += Array("streamtyped".utf8)
        h += [0x81, 0xe8, 0x03, 0x84, 0x12]
        h += Array("NSAttributedString".utf8)
        h += [0x00, 0x84, 0x08]
        h += Array("NSObject".utf8)
        h += [0x00, 0x85, 0x84, 0x08]
        h += Array("NSString".utf8)
        h += [0x00, 0x94, 0x84]
        return h
    }()
}
