import Foundation

extension EditorBuffer {
    // vim --clean の nrformats=bin,hex。先頭が 0 の十進数は桁数を保つ。
    // 1920x1089 の x 以降からは、直前の十進数の末尾の 0 も接頭辞に使う。
    private static let number = try! NSRegularExpression(
        pattern: #"((?:0|(?<=0))(?:[xX][0-9a-fA-F]+|[bB][01]+)|[0-9]+)[0-9]*"#)

    func adjustedNumber(at cursor: Int, by delta: Int) -> (range: Range<Int>, text: String)? {
        let row = line(cursor)
        let text = string as String
        var target: NSRange?
        // カーソルが桁の途中や 0x の x にあるときも、数値全体を拾う。
        Self.number.enumerateMatches(in: text, range: NSRange(starts[row]..<lineEnd(row))) { match, _, stop in
            guard let match, NSMaxRange(match.range) > cursor else { return }
            // 0b102 の末尾の 2 にいても Vim は 0b10 だけを変更する。
            var range = match.range(at: 1)
            if "xXbB".utf16.contains(string.character(at: range.location)) {
                range.location -= 1
                range.length += 1
            }
            guard Range(range, in: text) != nil else { return }
            target = range
            stop.pointee = true
        }
        guard let target else { return nil }
        return adjustedNumber(target, lowerBound: starts[row], by: Int128(delta))
    }

    // 選択の外の 0 や - は使わない。各行の最初の数値を拾い、残りは次の行まで読み飛ばす。
    private static let selectedNumber = try! NSRegularExpression(
        pattern: #"(0[xX][0-9a-fA-F]+|0[bB][01]+|[0-9]+)[^\n]*"#)

    func adjustedNumbers(in selection: Range<Int>, by delta: Int, progressive: Bool)
        -> (range: Range<Int>, text: String)? {
        var first: Int?
        var end = selection.lowerBound
        var replacement = ""
        var amount = delta.magnitude
        Self.selectedNumber.enumerateMatches(in: string as String, range: NSRange(selection)) { match, _, _ in
            guard let target = match?.range(at: 1) else { return }
            let last = NSMaxRange(target) - 1
            guard string.rangeOfComposedCharacterSequence(at: target.location).location == target.location,
                  NSMaxRange(string.rangeOfComposedCharacterSequence(at: last)) == last + 1 else { return }
            let edit = adjustedNumber(target, lowerBound: selection.lowerBound,
                                      by: delta < 0 ? -Int128(amount) : Int128(amount))
            if first == nil { first = edit.range.lowerBound }
            else { replacement += slice(end..<edit.range.lowerBound) }
            replacement += edit.text
            end = edit.range.upperBound
            if progressive { amount &+= delta.magnitude }
        }
        // まとめて置換し、行ごとに本文全体をコピーしない。
        guard let first else { return nil }
        return (first..<end, replacement)
    }

    private func adjustedNumber(_ target: NSRange, lowerBound: Int, by delta: Int128)
        -> (range: Range<Int>, text: String) {
        let token = string.substring(with: target)
        let radix: Int
        switch token.prefix(2) {
        case "0x", "0X": radix = 16
        case "0b", "0B": radix = 2
        default: radix = 10
        }
        let digits = token.dropFirst(radix == 10 ? 0 : 2)
        let negative = radix == 10 && target.location > lowerBound && string.character(at: target.location - 1) == 45
        let range = (target.location - (negative ? 1 : 0))..<NSMaxRange(target)
        let magnitude = UInt64(digits, radix: radix)
        // Vim は符号と64ビットの絶対値を別に持つ。読み取り時に桁があふれたら上限で止める。
        let limit = Int128(UInt64.max)
        var value = Int128(magnitude ?? .max)
        if negative { value = -value }
        if magnitude != nil { value += delta }

        let prefix: String
        let result: String
        if radix == 10 {
            if value > limit { value -= 2 * limit + 1 }
            if value < -limit { value += 2 * limit + 1 }
            prefix = value < 0 ? "-" : ""
            result = String(value.magnitude)
        } else {
            prefix = String(token.prefix(2))
            let uppercase = token.last(where: { $0.isLetter })?.isUppercase == true
            result = String(UInt64(truncatingIfNeeded: value), radix: radix, uppercase: uppercase)
        }
        let width = token.first == "0" ? digits.utf8.count : 0
        let zeros = String(repeating: "0", count: max(0, width - result.utf8.count))
        return (range, prefix + zeros + result)
    }
}
