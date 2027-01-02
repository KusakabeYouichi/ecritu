import Foundation

// 決まった文字列との比較を、UTF-8 のバイトの比較で行なう(4274)。標準の == / hasPrefix / hasSuffix は、かな・漢字では
// 正規化と字の切れ目の処理を通るので遅く、語の組ごとに何百回も呼ぶ連文節の規則では、合わせて時間の 4 割を占めていた。
// 変換で扱う読み・表記は合成済みの形(NFC)なので、結果は標準の比較と同じになる。結合文字を含む文字列には使わない
extension StringProtocol {
    @inline(__always)
    private func withUTF8Bytes(_ body: (UnsafeBufferPointer<UInt8>) -> Bool) -> Bool {
        if let result = utf8.withContiguousStorageIfAvailable(body) { return result }
        var copy = String(self)
        return copy.withUTF8(body)
    }

    @inline(__always)
    func isLiteral(_ literal: StaticString) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard utf8.count == count else { return false }
        return withUTF8Bytes { count == 0 || memcmp($0.baseAddress!, literal.utf8Start, count) == 0 }
    }

    @inline(__always)
    func startsWithLiteral(_ literal: StaticString) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard utf8.count >= count else { return false }
        return withUTF8Bytes { count == 0 || memcmp($0.baseAddress!, literal.utf8Start, count) == 0 }
    }

    @inline(__always)
    func endsWithLiteral(_ literal: StaticString) -> Bool {
        let count = literal.utf8CodeUnitCount
        guard utf8.count >= count else { return false }
        return withUTF8Bytes { count == 0 || memcmp($0.baseAddress! + ($0.count - count), literal.utf8Start, count) == 0 }
    }
}

extension Optional where Wrapped == String {
    @inline(__always)
    func isLiteral(_ literal: StaticString) -> Bool {
        self?.isLiteral(literal) ?? false
    }
}
