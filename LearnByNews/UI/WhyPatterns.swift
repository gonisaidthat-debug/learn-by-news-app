import SwiftUI

/// 첨삭 설명(`issue.why`) 속 영어 표현·패턴 (goni 2026-12-10 "첨삭에서 나온 not about A as much as B 라는걸 표현장에 넣으려면").
/// 웹 `web/src/whyPatterns.ts`의 `whyParts(why)`와 같은 규칙으로 조각을 낸다. 누르면 표현장에 붙는 조각이 된다.
/// 따옴표 친 영어는 한 단어도 잡고, 따옴표 없이 쓴 영어는 두 단어 이상 이어질 때만 잡는다 (goni 2026-12-10 "combine A with B는 왜 안잡힌거야?")
enum WhyPart: Equatable {
    case text(String)
    /// quoted = 화면에 보이는 글자(따옴표 친 것은 따옴표 포함, 따옴표 없는 것은 text와 같음), text = 표현 글자, meaning = 바로 뒤에 `'Y'라는 뜻`으로 붙어 있을 때의 Y(없으면 nil → 서버가 Claude에게 받는다)
    case quoted(quoted: String, text: String, meaning: String?)
}

enum WhyPatterns {
    private static let close: [Character: Character] = ["'": "'", "\"": "\"", "‘": "’", "“": "”"]
    private static func letter(_ c: Character?) -> Bool { guard let c, c.isASCII else { return false }; return c.isLetter }
    private static func alnum(_ c: Character?) -> Bool { guard let c, c.isASCII else { return false }; return c.isLetter || c.isNumber }
    /// 영어 글자가 둘 이상 이어지는가 ('A', '4 of 21', '적어도(at least)'는 아님)
    static func twoLetters(_ s: String) -> Bool {
        var prev = false
        for c in s { let l = letter(c); if l && prev { return true }; prev = l }
        return false
    }
    /// 바로 뒤에 따옴표로 뜻이 붙어 있을 때만 그 뜻을 쓴다: 'X'는 'Y'라는 뜻 …
    private static let meaningAfterRe = try! NSRegularExpression(pattern: #"^(?:이란|란|은|는|이|가)?\s*(?:'([^'\n]{1,60})'|"([^"\n]{1,60})"|‘([^’\n]{1,60})’|“([^”\n]{1,60})”)\s*(?:이라는|라는|는|의|을|를)\s*뜻"#)
    /// 따옴표 없이 쓴 영어: 낱말이 빈칸 하나로 둘 이상 이어진 것 (combine A with B, as ~ goes). 자리 표시 글자 뒤의 쉼표는 이어 붙인다 (whether A, through B)
    private static let bareRe = try! NSRegularExpression(pattern: #"(?:[A-Z],(?= [A-Za-z])|[A-Za-z][A-Za-z'’-]*)(?: (?:[A-Z],(?= [A-Za-z])|[A-Za-z][A-Za-z'’-]*|~|…))+"#)

    private static func meaningAfter(_ rest: String) -> String? {
        guard let m = meaningAfterRe.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) else { return nil }
        for g in 1...4 where m.range(at: g).location != NSNotFound {
            guard let r = Range(m.range(at: g), in: rest) else { return nil }
            let y = rest[r].trimmingCharacters(in: .whitespaces)
            return !y.isEmpty && !twoLetters(y) ? y : nil
        }
        return nil
    }

    /// 따옴표 밖 글에서 따옴표 없는 영어 구절을 마저 찾는다. 사람·팀 이름처럼 대문자 낱말뿐인 것은 뺀다
    private static func bareParts(_ seg: String, prev: Character?) -> [WhyPart] {
        var out: [WhyPart] = []
        var from = seg.startIndex
        for m in bareRe.matches(in: seg, range: NSRange(seg.startIndex..., in: seg)) {
            guard let r = Range(m.range, in: seg) else { continue }
            let before: Character? = r.lowerBound > seg.startIndex ? seg[seg.index(before: r.lowerBound)] : prev
            if let b = before, alnum(b) || "'’-".contains(b) { continue }
            var text = String(seg[r])
            while let l = text.last, "'’-".contains(l) { text.removeLast() }
            guard text.split(separator: " ").contains(where: { w in w.count > 1 && w.first.map { $0.isASCII && $0.isLowercase } == true }) else { continue }
            if r.lowerBound > from { out.append(.text(String(seg[from..<r.lowerBound]))) }
            let end = seg.index(r.lowerBound, offsetBy: text.count)
            out.append(.quoted(quoted: text, text: text, meaning: meaningAfter(String(seg[end...]))))
            from = end
        }
        if from < seg.endIndex { out.append(.text(String(seg[from...]))) }
        return out
    }

    static func parts(_ why: String) -> [WhyPart] {
        let c = Array(why)
        var out: [WhyPart] = []
        func plain(_ a: Int, _ b: Int) { if b > a { out += bareParts(String(c[a..<b]), prev: a > 0 ? c[a - 1] : nil) } }
        var from = 0, i = 0
        while i < c.count {
            defer { i += 1 }
            guard let cl = close[c[i]] else { continue }
            // 여는 따옴표: 앞이 글자·숫자면 isn't 같은 아포스트로피다. 영어로 시작하는 것만 본다
            if i > 0, alnum(c[i - 1]) { continue }
            guard letter(i + 1 < c.count ? c[i + 1] : nil) else { continue }
            // 닫는 따옴표: 뒤에 영어 글자가 이어지면(isn't) 아직 안 끝난 것. 80자 안에서만
            var end = -1
            var j = i + 2
            while j < c.count, j <= i + 81 {
                if c[j] == "\n" { break }
                if c[j] == cl, !letter(j + 1 < c.count ? c[j + 1] : nil) { end = j; break }
                j += 1
            }
            if end < 0 { continue }
            let text = String(c[(i + 1)..<end]).trimmingCharacters(in: .whitespaces)
            if !twoLetters(text) { i = end; continue }
            plain(from, i)
            out.append(.quoted(quoted: String(c[i...end]), text: text, meaning: meaningAfter(String(c[(end + 1)...]))))
            from = end + 1
            i = end
        }
        plain(from, c.count)
        return out
    }

    /// 링크 URL: lbn://pat/<조각 번호>
    static func url(_ k: Int) -> URL? { URL(string: "lbn://pat/\(k)") }
    static func index(_ u: URL) -> Int? { u.scheme == "lbn" && u.host == "pat" ? Int(u.path.dropFirst()) : nil }
}
