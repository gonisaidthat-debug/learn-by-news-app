import SwiftUI

/// 첨삭 설명(`issue.why`) 속 따옴표 친 영어 표현·패턴 (goni 2026-12-10 "첨삭에서 나온 not about A as much as B 라는걸 표현장에 넣으려면").
/// 웹 `web/src/whyPatterns.ts`의 `whyParts(why)`와 같은 규칙으로 조각을 낸다. 누르면 표현장에 붙는 조각이 된다
enum WhyPart: Equatable {
    case text(String)
    /// quoted = 따옴표까지 포함한 글자, text = 안의 글자(앞뒤 공백 제거), meaning = 바로 뒤에 `'Y'라는 뜻`으로 붙어 있을 때의 Y(없으면 nil → 서버가 Claude에게 받는다)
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
    private static let meaningAfter = try! NSRegularExpression(pattern: #"^(?:이란|란|은|는|이|가)?\s*(?:'([^'\n]{1,60})'|"([^"\n]{1,60})"|‘([^’\n]{1,60})’|“([^”\n]{1,60})”)\s*(?:이라는|라는|는|의|을|를)\s*뜻"#)

    static func parts(_ why: String) -> [WhyPart] {
        let c = Array(why)
        var out: [WhyPart] = []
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
            let rest = String(c[(end + 1)...])
            var meaning: String? = nil
            if let m = meaningAfter.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                for g in 1...4 where m.range(at: g).location != NSNotFound {
                    if let r = Range(m.range(at: g), in: rest) { let y = rest[r].trimmingCharacters(in: .whitespaces); if !y.isEmpty, !twoLetters(y) { meaning = y } }
                    break
                }
            }
            if i > from { out.append(.text(String(c[from..<i]))) }
            out.append(.quoted(quoted: String(c[i...end]), text: text, meaning: meaning))
            from = end + 1
            i = end
        }
        if from < c.count { out.append(.text(String(c[from...]))) }
        return out
    }

    /// 링크 URL: lbn://pat/<조각 번호>
    static func url(_ k: Int) -> URL? { URL(string: "lbn://pat/\(k)") }
    static func index(_ u: URL) -> Int? { u.scheme == "lbn" && u.host == "pat" ? Int(u.path.dropFirst()) : nil }
}
