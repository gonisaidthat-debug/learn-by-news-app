#if DEBUG
import Foundation

/// 시뮬레이터 화면 확인용 모의 서버. 환경변수 LBN_MOCK=1 일 때만 켜진다 (simctl: SIMCTL_CHILD_LBN_MOCK=1).
/// 실제 서버 계약과 같은 모양의 JSON을 메모리에서 돌려준다. 릴리스 빌드에는 들어가지 않는다.
final class MockServer: URLProtocol {
    static var enabled: Bool { ProcessInfo.processInfo.environment["LBN_MOCK"] == "1" }

    private static var state = MockState()
    private static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool {
        enabled && request.url?.host == API.base.host
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = request
        // LBN_OFFLINE=1: 모든 요청이 네트워크 오류로 끝난다 (오프라인 캐시 확인용)
        if ProcessInfo.processInfo.environment["LBN_OFFLINE"] == "1" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        let path = req.url?.path ?? ""
        let query = req.url?.query ?? ""
        let method = req.httpMethod ?? "GET"
        var body: [String: Any] = [:]
        if let d = req.httpBody ?? req.httpBodyStream.map({ s -> Data in
            s.open(); var out = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n > 0 { out.append(buf, count: n) } else { break } }
            s.close(); return out
        }), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { body = j }
        let env = ProcessInfo.processInfo.environment
        let slow = env["LBN_AUTOSUBMIT"] != nil ? 8.0 : 1.5
        let slowDrill = (env["LBN_AUTOANSWER"] != nil || env["LBN_AUTOTRY"] != nil) ? 8.0 : 1.5   // 응용 채점(멈추기 확인용)
        let delay: Double = (path.hasSuffix("/attempts") && body["skip"] == nil) ? slow : (path.hasSuffix("/answer") || path.hasSuffix("/drills/free")) ? slowDrill : path.hasSuffix("/review") ? 2 : path.hasSuffix("/structure") ? 2.5 : path.hasSuffix("/structure/sub") ? 2 : path.hasSuffix("/qa") ? 2 : path.hasSuffix("/pattern") ? 2 : path.hasSuffix("/rewrites") ? 2 : path.hasSuffix("/rewrites/fresh") ? 2 : (path.hasSuffix("/marks") && env["LBN_AUTOMARK"] == "2") ? 8 : 0.15
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            Self.lock.lock()
            let (code, json) = Self.state.handle(method: method, path: path, query: query, body: body)
            Self.lock.unlock()
            let data = try! JSONSerialization.data(withJSONObject: json, options: [.fragmentsAllowed])
            let res = HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: res, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}

private let now = Date().ms
private func fb(_ grade: String, issues: [[String: String]] = [], ref: String, expr: [[String: String]] = []) -> [String: Any] {
    ["grade": grade, "issues": issues, "reference": ref, "expressions": expr]
}
private func attempt(_ tr: String, _ f: [String: Any], at: Int64) -> [String: Any] {
    ["id": "at-\(at)", "translation": tr, "grade": f["grade"]!, "feedback": f, "created_at": at, "void": false]
}

struct MockState {
    var articles: [[String: Any]] = []
    var sentences: [[String: Any]] = []
    var phrases: [[String: Any]] = []
    var reviews: [[String: Any]] = []
    var sessions: [[String: Any]] = []
    var quizResults: [[String: Any]] = []
    var logs: [[String: Any]] = []
    var bookmark: [String: Any]? = nil
    var drills: [[String: Any]] = []
    var passes: [String: [String]] = [:]
    var trash: [String: [String: Any]] = [:]
    var links: [[String: Any]] = []   // {id, from_highlight, to_kind, to_id, created_at}
    var memo: [String: Any]?                       // 열린 암기장 (items 포함)
    var memoPassed: [String: Int] = [:]
    var madeExplains: [String: [String: Any]] = [:]
    var cancelledDrills: Set<String> = []   // 응용 채점 멈추기 묘비 (서버 cancelled_attempts)
    var structures: [String: [String: Any]] = [:]
    var drillStructures: [String: [String: Any]] = [:]   // 응용 참고 문장 분석 (2026-12-09)
    var sentenceQA: [[String: Any]] = []   // sentence_qa {id, sentence_id, question, answer, created_at}   // sentence_structures: sentence_id → analysis(+created_at)
    var masteryLog: [[String: Any]] = []   // phrase_mastery_log {id, phrase_id, action, note, attempt_id, sentence_id, created_at}
    // LBN_SESSION=1: 서버에도 시작점이 있는 상태(앱은 서버가 null이면 기기 캐시를 지우므로 둘이 맞아야 세션이 보인다)
    var sessionStart: Int64? = ProcessInfo.processInfo.environment["LBN_SESSION"] == "1" ? Date().ms - 600_000 : nil
    var gapMin = 30   // 쉬는 시간 설정(분). LBN_RESTED=1: 시작 60분 전, 마지막 채점 40분 전으로 보고(쉰 시간 넘김 확인용)
    var gapDays = 3   // 다시 쓰기 간격(일, 설계 16장)
    var rewrites: [[String: Any]] = []   // 다시 쓰기 행(웹 rewrites 표). LBN_WEAKSTAGE=1|2: s3·관용구 문장을 그 단계까지 잡아 둔 채로 시작
    var restedLastAt: Int64? = ProcessInfo.processInfo.environment["LBN_RESTED"] == "1" ? Date().ms - 2_400_000 : nil
    var highlights: [[String: Any]] = []
    var seq = 100

    init() {
        let h = now - 3_600_000
        articles = [
            ["id": "a1", "title": "Fed holds rates steady as inflation cools", "source": "https://example.com/fed", "created_at": now - 86_400_000],
            ["id": "a2", "title": "Seoul to expand bike lanes along Han River", "source": "", "created_at": now - 3 * 86_400_000],
        ]
        let f1 = fb("B", issues: [["source": "held rates steady", "mine": "금리를 유지했다", "meaning": "금리를 동결했다", "kind": "idiom", "why": "경제 기사에서는 '동결'이 관용 표현. 'hold steady'는 '변동 없이 유지하다'라는 뜻이고, 'keep rates on hold'도 같은 말이다. 'held rates steady'는 과거형. keep A steady는 '~을 그대로 유지하다'라는 뜻"]],
                    ref: "연준은 수요일 기준금리를 동결하며 물가 상승세가 계속 둔화하고 있다고 밝혔다.",
                    expr: [["phrase": "hold rates steady", "meaning": "금리를 동결하다"], ["phrase": "cool", "meaning": "(물가 등이) 둔화하다"]])
        let f2 = fb("A", ref: "파월 의장은 위원회가 서두르지 않는다고 말했다.", expr: [["phrase": "in no hurry", "meaning": "서두르지 않는"]])
        let f3 = fb("D", issues: [["source": "weighed on", "mine": "무게를 실었다", "meaning": "부담을 주었다", "kind": "idiom", "why": "weigh on은 압박·부담의 뜻"]],
                    ref: "높은 차입 비용은 주택 시장에 부담을 주었다.", expr: [["phrase": "weigh on", "meaning": "~에 부담을 주다"]])
        sentences = [
            ["id": "s1", "article_id": "a1", "idx": 0, "paragraph": 0, "text": "The Federal Reserve held rates steady on Wednesday, saying inflation continued to cool.",
             "attempt": attempt("연준은 수요일 금리를 유지했다, 물가가 계속 식고 있다고 말하면서.", f1, at: h), "history": []],
            ["id": "s2", "article_id": "a1", "idx": 1, "paragraph": 0, "text": "Chair Powell said the committee was in no hurry.",
             "attempt": attempt("파월 의장은 위원회가 서두르지 않는다고 말했다.", f2, at: h + 60_000),
             "history": [attempt("파월은 위원회가 급하지 않다고 했다.", fb("C", ref: "파월 의장은 위원회가 서두르지 않는다고 말했다."), at: h - 86_400_000)]],
            ["id": "s3", "article_id": "a1", "idx": 2, "paragraph": 1, "text": "Higher borrowing costs have weighed on the housing market.",
             "attempt": attempt("높은 차입 비용이 주택 시장에 무게를 실었다.", f3, at: h + 120_000), "history": []],
            ["id": "s4", "article_id": "a1", "idx": 3, "paragraph": 1, "text": "Mortgage applications fell for a third straight week, according to the Mortgage Bankers Association.",
             "attempt": attempt("", fb("skip", ref: ""), at: h + 130_000), "history": []],
            ["id": "s5", "article_id": "a1", "idx": 4, "paragraph": 1, "text": "Analysts expect a cut by Dec. 15 if the labor market softens further.", "attempt": NSNull(), "history": []],
            ["id": "s6", "article_id": "a1", "idx": 5, "paragraph": 2, "text": "Markets rose modestly after the announcement.", "attempt": NSNull(), "history": []],
            ["id": "s7", "article_id": "a2", "idx": 0, "paragraph": 0, "text": "Seoul will add 40 km of bike lanes along the Han River by 2027.",
             "attempt": attempt("서울시는 2027년까지 한강을 따라 자전거 도로 40km를 추가한다.", fb("A", ref: "서울시는 2027년까지 한강변 자전거도로 40km를 늘린다.", expr: [["phrase": "add ~ km of", "meaning": "~km를 늘리다"]]), at: now - 600_000),
             "history": [attempt("서울은 2027년까지 한강 자전거길 40km를 더한다.", fb("B", ref: "서울시는 2027년까지 한강변 자전거도로 40km를 늘린다."), at: now - 2 * 86_400_000)]],
            ["id": "s8", "article_id": "a2", "idx": 1, "paragraph": 0, "text": "The city said the plan would ease congestion on weekends.",
             "attempt": attempt("시는 이 계획이 주말 혼잡을 완화할 것이라고 말했다.", fb("B", issues: [["source": "ease congestion", "mine": "혼잡을 완화할", "meaning": "혼잡을 덜어 줄", "kind": "small", "why": "자연스러운 어감"]], ref: "시는 이 계획이 주말 혼잡을 덜어 줄 것이라고 밝혔다."), at: now - 2 * 86_400_000 + 90_000), "history": []],
        ]
        phrases = [
            ["id": "p1", "phrase": "hold rates steady", "meaning": "금리를 동결하다", "seq": 1, "weight": 2, "note": "동결이라고 해석됨", "sentence_id": "s1", "article_id": "a1", "created_at": h, "sentence_text": sentences[0]["text"]!, "article_title": articles[0]["title"]!,
             "mastered_at": ProcessInfo.processInfo.environment["LBN_MASTERED"] == "1" ? now - 3_600_000 : NSNull()],   // LBN_MASTERED=1: p1에 습득 완료 도장
            ["id": "p2", "phrase": "add ~ km of", "meaning": "~km를 늘리다", "seq": 2, "sentence_id": "s7", "article_id": "a2", "created_at": now - 2 * 86_400_000, "sentence_text": sentences[6]["text"]!, "article_title": articles[1]["title"]!, "mastered_at": NSNull()],
            ["id": "p3", "phrase": "fully guaranteed (contract) with Box Plus/Minus (BPM) upside", "meaning": "(선수 계약이) 전액 보장되는, 방출되더라도 잔여 연봉을 모두 받는 — 박스스코어 기록으로 기여도를 추정하는", "seq": 3, "sentence_id": "s7", "article_id": "a2", "created_at": now - 86_400_000, "sentence_text": sentences[6]["text"]!, "article_title": articles[1]["title"]!, "mastered_at": NSNull()],   // 긴 표현·뜻 (줄바꿈 확인용)
        ]
        reviews = [["id": "r1", "article_id": "a2", "score": 90, "created_at": now - 2 * 86_400_000 + 200_000,
                    "summary": "짧은 기사였지만 두 문장 모두 뜻을 정확히 옮겼다. 2번은 어순만 손보면 된다.",
                    // 이어지는 총평 (설계 16장): 어감은 처음 보인 것(before 빈 문자열), 관용구는 지난 공책에도 나온 것
                    "patterns": [["title": "어감", "detail": "'완화하다'보다 '덜어 주다'처럼 우리말다운 표현을 고르면 좋다 (1, 2). 3번째 줄은 그대로.", "kind": "small", "before": ""],
                                 ["title": "관용구를 낱말대로", "detail": "ease congestion을 '혼잡을 완화할'로 낱말대로 옮겼다 (2). 굳은 표현은 묶어서 뜻을 찾는다.", "kind": "idiom",
                                  "before": "12월 20일 Fed holds rates steady — weighed on을 '무게를 실었다'로, 맞는 뜻은 '부담을 주었다'"]],
                    "praise": "1번에서 숫자와 단위를 빠뜨리지 않은 점이 좋다.",
                    "refs": ["s7", "s8"],   // "N번" → 문장 id (2026-12-09)
                    "carried": ["line": "굳은 표현은 낱말대로 옮기기 전에 한 덩어리로 뜻을 찾는다", "kind": "idiom", "from_title": "Fed holds rates steady as inflation cools", "from_at": now - 3 * 86_400_000,
                                "result": "partly", "note": "1번 add ~ km of는 잡았지만 2번 ease congestion은 또 낱말대로 옮겼다."],
                    "carry": ["line": "동사구가 보이면 낱말 뜻을 더하지 말고 묶어서 사전을 본다", "kind": "idiom", "pinned": true]]]
        // LBN_MEMOSTAGE=open: p1·p2를 본 암기장이 열려 있다. sentence: p1은 표현 쓰기를 맞혀 내 문장만 남음. done: p1 통과, p2 떨어짐
        if let st = ProcessInfo.processInfo.environment["LBN_MEMOSTAGE"] {
            func item(_ id: String, _ recall: Any, _ adv: Any, _ passed: Bool) -> [String: Any] { ["phrase_id": id, "seen_at": now - 60_000, "recall": recall, "advanced": adv, "passed": passed, "drill_id": NSNull(), "tested_at": NSNull()] }
            let n = NSNull()
            let items = st == "done" ? [item("p1", true, true, true), item("p2", false, n, false)] : st == "sentence" ? [item("p1", true, n, false), item("p2", false, n, false)] : [item("p1", n, n, false), item("p2", n, n, false)]
            memo = ["id": "mm1", "started_at": now - 120_000, "ended_at": n, "items": items]
        }
        // LBN_WEAKSTAGE=1: s3·관용구를 어제 한 번 잡음(간격 전). =2: 닷새 전·어제 두 번 잡아 새 문장 차례
        if let st = ProcessInfo.processInfo.environment["LBN_WEAKSTAGE"].flatMap(Int.init) {
            let note = "'weighed on'을 '부담을 주었다'로 잡았다. 이 갈래만 봤다."
            if st >= 2 { rewrites.append(["id": "rw1", "sentence_id": "s3", "article_id": "a1", "kind": "idiom", "attempt_id": "", "fresh": NSNull(), "translation": "높은 차입 비용이 주택 시장에 부담을 줬다.", "caught": true, "note": note, "created_at": now - 5 * 86_400_000, "answered_at": now - 5 * 86_400_000]) }
            if st >= 1 { rewrites.append(["id": "rw2", "sentence_id": "s3", "article_id": "a1", "kind": "idiom", "attempt_id": "", "fresh": NSNull(), "translation": "높은 차입 비용이 주택 시장에 부담을 주었다.", "caught": true, "note": note, "created_at": now - 86_400_000, "answered_at": now - 86_400_000]) }
        }
        // LBN_COMPARE=1: r1에 "지난 회차와 견주어"가 있는 것처럼 (기록 탭·마지막 장 확인용)
        if ProcessInfo.processInfo.environment["LBN_COMPARE"] == "1" {
            reviews[0]["compare"] = ["better": ["관용구를 직역하던 버릇이 줄었다 — weigh on을 '부담을 주다'로 옮겼다.", "분사구문을 앞 절에 자연스럽게 붙였다."],
                                     "worse": ["숫자 단위(km)를 한 번 빠뜨렸다."],
                                     "changed": "문장이 전반적으로 짧아졌다. 뜻은 같지만 기사체보다 구어체에 가깝다."]
        }
        sessions = [["id": "ss1", "started_at": now - 2 * 86_400_000 - 300_000, "ended_at": now - 2 * 86_400_000 + 90_000, "attempts": 47, "score": 90, "drills": 10, "articles": ["Seoul to expand bike lanes along Han River"], "created_at": now - 2 * 86_400_000 + 100_000,
                     "review": ["summary": "짧은 세션이었지만 두 문장 다 뜻을 정확히 잡았다.", "keep": "단위와 숫자를 빠뜨리지 않은 것", "next": "'완화하다'보다 '덜어 주다'처럼 우리말다운 표현 고르기",
                                "by_article": [["title": "Seoul to expand bike lanes along Han River", "summary": "자전거 기사는 숫자와 지명이 정확했다. 미래 표현은 '~할 것이다'로 굳어 있다.", "next": "will을 문맥에 맞게 '~한다'로도"],
                                               ["title": "Fed holds rates steady as inflation cools", "summary": "연준 기사는 관용구를 직역했다. 문장 뒤 분사구문은 잘 끊었다.", "next": "held steady 같은 관용구는 우리말 관용 표현부터"]]]]]
        bookmark = ["article_id": "a1", "sentence_id": "s3", "round": NSNull(), "created_at": now - 1000]
        // 서버에 저장된 다시 쓰기 진행(2회차 1/2). LBN_STALEPASS=1: 모든 문장을 덮는 찌꺼기(s7·s8) — 마지막 장이 지우고 평소대로 가는지 확인용
        passes = ["a2": ProcessInfo.processInfo.environment["LBN_STALEPASS"] == "1" ? ["s7", "s8"] : ["s7"]]
        drills = [["id": "d1", "phrase_id": "p1", "phrase": "hold rates steady", "meaning": "금리를 동결하다", "korean": "", "kind": "free", "sentence_id": "s1", "created_at": now - 7_200_000,
                   "answer": "The Fed decided to hold rates steady this month.", "grade": "A", "answered_at": now - 7_200_000,
                   "feedback": ["grade": "A", "used_expression": true, "issues": [], "reference": "The Fed held rates steady this month.", "reference_ko": "연준은 이번 달 금리를 동결했다.", "note": "자연스럽다."] as [String: Any],
                   "reference": "The Fed held rates steady this month."]]
        // LBN_LONGCHAIN=1: 같은 표현을 20번 더 응용한 기록 (기록 탭 도장 사슬 8개 상한 확인용)
        if ProcessInfo.processInfo.environment["LBN_LONGCHAIN"] == "1" {
            let gs = ["A", "B", "C", "A", "B"]
            for i in 1...20 {
                let g = gs[i % gs.count], at = now - 7_200_000 + Int64(i) * 120_000
                drills.append(["id": "dl\(i)", "phrase_id": "p1", "phrase": "hold rates steady", "meaning": "금리를 동결하다", "korean": "", "kind": "free", "sentence_id": "s1", "created_at": at,
                               "answer": "They decided to hold rates steady again (\(i)).", "grade": g, "answered_at": at,
                               "feedback": ["grade": g, "used_expression": true, "issues": [], "reference": "They held rates steady again.", "reference_ko": "그들은 다시 금리를 동결했다.", "note": "(모의)"] as [String: Any],
                               "reference": "They held rates steady again."])
            }
        }
        links = [["id": "l1", "from_kind": "highlight", "from_highlight": "h2", "to_kind": "highlight", "to_id": "h1", "created_at": now - 500_000],
                 ["id": "l2", "from_kind": "phrase", "from_highlight": "p1", "to_kind": "phrase", "to_id": "p2", "created_at": now - 400_000]]   // 표현 p1에서 표현 p2로 엮음 (2026-11-18)
        highlights = [["id": "h2", "sentence_id": "s7", "article_id": "a2", "start_word": 1, "end_word": 1, "span": "will", "answer": ["meaning": "", "why": "", "similar": ""], "note": "조동사 — hold와 비교", "created_at": now - 600_000],
                      ["id": "h1", "sentence_id": "s1", "article_id": "a1", "start_word": 3, "end_word": 5, "span": "held rates steady",
                       "answer": ["meaning": "금리를 동결했다", "why": "hold steady = 변동 없이 유지", "similar": "kept rates unchanged"], "note": "뉴스에서 자주 봄", "created_at": h]]
        quizResults = [["id": "q1", "key": "s8|ease congestion", "source": "ease congestion", "correct": false, "created_at": now - 86_400_000, "kind": "issue"]]
        // LBN_AUTOMARK: s1 구조 상자에 문답 하나를 미리 (밑줄 즉시 그리기 확인용)
        if ProcessInfo.processInfo.environment["LBN_AUTOMARK"] != nil { sentenceQA = [["id": "q0", "sentence_id": "s1", "question": "왜 on인가?", "answer": "(모의) 요일 앞에는 **on**을 쓴다. 날짜도 on, 달과 해는 in.", "created_at": now - 60_000, "marks": ["요일 앞에는"]]] }
        if ProcessInfo.processInfo.environment["LBN_MASTERED"] == "1" { masteryLog = [["id": "ml0", "phrase_id": "p1", "action": "mastered", "note": NSNull(), "attempt_id": NSNull(), "sentence_id": NSNull(), "created_at": now - 3_600_000]] }
    }

    private mutating func nextId(_ p: String) -> String { seq += 1; return "\(p)\(seq)" }
    /// 링크에 대상의 text·문장·기사 붙이기
    private func decorateLink(_ l: [String: Any]) -> [String: Any] {
        var o = l
        if l["to_kind"] as? String == "highlight", let h = highlights.first(where: { $0["id"] as? String == l["to_id"] as? String }) {
            o["text"] = h["span"]; o["sentence_id"] = h["sentence_id"]; o["article_id"] = h["article_id"]
            o["title"] = articles.first { $0["id"] as? String == h["article_id"] as? String }?["title"] ?? ""
        } else if let p = phrases.first(where: { $0["id"] as? String == l["to_id"] as? String }) {
            o["text"] = p["phrase"]; o["sentence_id"] = p["sentence_id"]; o["article_id"] = p["article_id"]; o["title"] = p["article_title"] ?? ""
        }
        return o
    }
    /// 거꾸로 링크: 출발 형광펜의 text·note·문장·기사
    private func fromKind(_ l: [String: Any]) -> String { l["from_kind"] as? String ?? "highlight" }
    private func decorateBacklink(_ l: [String: Any]) -> [String: Any] {
        var o: [String: Any] = ["id": l["id"]!, "from_kind": fromKind(l), "to_kind": l["to_kind"]!, "to_id": l["to_id"]!, "created_at": l["created_at"]!, "from_id": l["from_highlight"]!]
        if fromKind(l) == "phrase", let p = phrases.first(where: { $0["id"] as? String == l["from_highlight"] as? String }) {
            o["text"] = p["phrase"]; o["note"] = p["meaning"]; o["sentence_id"] = p["sentence_id"]; o["article_id"] = p["article_id"]; o["title"] = p["article_title"] ?? ""
        } else if let h = highlights.first(where: { $0["id"] as? String == l["from_highlight"] as? String }) {
            o["text"] = h["span"]; o["note"] = h["note"] ?? NSNull(); o["sentence_id"] = h["sentence_id"]; o["article_id"] = h["article_id"]
            o["title"] = articles.first { $0["id"] as? String == h["article_id"] as? String }?["title"] ?? ""
        }
        return o
    }
    /// 표현 설명 시드 (goni 2026-12-24 표현장 카드): p1은 느낌 + 용법 셋(단계 0이면 대표 하나만 보인다), p2는 용법 하나
    static let explains: [String: [String: Any]] = [
        "p1": ["nuance": "'유지하다(keep)'보다 흔들릴 수 있는 걸 붙들고 버틴다는 그림. 금리·가격처럼 움직이려는 수치를 바꾸지 않고 두는 데 쓰고, 중앙은행 기사에서 거의 굳은 말이다.",
               "usages": [["pattern": "hold rates steady", "note": "대표", "example": "The central bank held rates steady for a third month.", "example_ko": "중앙은행은 석 달째 금리를 그대로 뒀다."],
                          ["pattern": "hold (something) steady", "note": "손·시선", "example": "She held the camera steady and waited.", "example_ko": "그녀는 카메라를 흔들리지 않게 잡고 기다렸다."],
                          ["pattern": "hold steady (at)", "note": "자동사", "example": "Unemployment held steady at 4 percent.", "example_ko": "실업률은 4퍼센트에서 그대로였다."]],
               "created_at": 1_766_000_000_000],
        "p2": ["nuance": "'늘리다(increase)'가 아니라 있는 것에 덧붙여 길이를 더한다는 느낌. 뒤에 거리·수량이 바로 온다.",
               "usages": [["pattern": "add N km of X", "note": "대표", "example": "The city will add 40 km of bike lanes by 2027.", "example_ko": "시는 2027년까지 자전거 도로 40km를 더 놓는다."]],
               "created_at": 1_766_000_000_000],
    ]
    /// 표현에 links(그 표현에서 나간 것)·backlinks 붙이기 (2026-11-18) + explain·memo_level·memo_at (2026-12-24)
    private func decoratePhrase(_ p: [String: Any]) -> [String: Any] {
        var o = p
        if let id = p["id"] as? String {
            o["explain"] = Self.explains[id] ?? madeExplains[id] ?? NSNull()
let base = id == "p1" ? (Int(ProcessInfo.processInfo.environment["LBN_MEMOLEVEL"] ?? "") ?? 0) : 0   // LBN_MEMOLEVEL=1: p1을 한 번 통과한 것으로(용법 셋 다 열림)
            o["memo_level"] = base + (memoPassed[id] ?? 0)
            o["memo_at"] = NSNull()
        }
        o["links"] = links.filter { fromKind($0) == "phrase" && $0["from_highlight"] as? String == p["id"] as? String }.map(decorateLink)
        o["backlinks"] = links.filter { $0["to_kind"] as? String == "phrase" && $0["to_id"] as? String == p["id"] as? String }.map(decorateBacklink)
        o["mastery_log"] = masteryLog.filter { $0["phrase_id"] as? String == p["id"] as? String }.sorted { ($0["created_at"] as! Int64) > ($1["created_at"] as! Int64) }
        return o
    }
    private func sents(of aid: String) -> [[String: Any]] { sentences.filter { $0["article_id"] as? String == aid }.sorted { ($0["idx"] as! Int) < ($1["idx"] as! Int) } }

    // MARK: 약점 (설계 16장, 웹 worker/weak.ts)
    static let kindLabels: [String: String] = ["skeleton": "문장 뼈대", "modifier": "수식 범위", "logic": "연결·논리", "idiom": "관용구·구동사", "term": "전문 용어", "lookalike": "닮은 단어·다의어", "small": "작은 말", "other": "기타"]
    static let kindOrder = ["skeleton", "modifier", "logic", "idiom", "term", "lookalike", "small"]
    /// 한국 날짜로 며칠째인지
    static func kday(_ ms: Int64) -> Int64 { (ms + 9 * 3_600_000) / 86_400_000 }
    /// 지금 들고 있는 한 줄: 다른 공책의 가장 최근 총평이 남긴 것(붙여 두기를 껐으면 없다)
    private func currentCarry(except aid: String) -> [String: Any]? {
        for r in reviews.filter({ $0["article_id"] as? String != aid }).sorted(by: { ($0["created_at"] as! Int64) > ($1["created_at"] as! Int64) }) {
            guard let c = r["carry"] as? [String: Any], let line = c["line"] as? String, !line.isEmpty else { continue }
            if (c["pinned"] as? Bool) == false { return nil }
            let title = articles.first { $0["id"] as? String == r["article_id"] as? String }?["title"] as? String ?? ""
            return ["line": line, "kind": c["kind"] ?? "other", "from_title": title, "from_at": r["created_at"]!]
        }
        return nil
    }
    /// 다시 쓰기 문장 전부: 갈래가 붙은 지적이 있는 B/C/D 시도마다 (문장, 갈래) 하나. "그때" = 그 갈래로 걸린 가장 최근 번역. 단계는 rewrites 행 + 공책의 A로 센다
    private func rewriteItems() -> [[String: Any]] {
        var items: [String: [String: Any]] = [:]
        var order: [String] = []
        let allAttempts: (_ s: [String: Any]) -> [[String: Any]] = { s in (((s["history"] as? [[String: Any]]) ?? []) + [s["attempt"] as? [String: Any]].compactMap { $0 }).sorted { ($0["created_at"] as! Int64) < ($1["created_at"] as! Int64) } }
        for s in sentences {
            let title = articles.first { $0["id"] as? String == s["article_id"] as? String }?["title"] as? String ?? ""
            for a in allAttempts(s) {
                guard (a["void"] as? Bool) != true, let g = a["grade"] as? String, ["B", "C", "D"].contains(g), let f = a["feedback"] as? [String: Any] else { continue }
                var by: [String: [[String: Any]]] = [:]
                for i in (f["issues"] as? [[String: Any]]) ?? [] { if let k = i["kind"] as? String, k != "other" { by[k, default: []].append(i) } }
                for (k, iss) in by {
                    let key = "\(s["id"]!)|\(k)"
                    if items[key] == nil { order.append(key) }
                    items[key] = ["sentence_id": s["id"]!, "article_id": s["article_id"]!, "article_title": title, "kind": k, "text": s["text"]!, "missed_at": a["created_at"]!,
                                  "then": ["attempt_id": a["id"] ?? "", "translation": a["translation"]!, "reference": f["reference"] ?? "", "issues": iss],
                                  "stage": 0, "due_at": a["created_at"]!, "tries": [[String: Any]](), "fresh": NSNull()]
                }
            }
        }
        for r in rewrites.sorted(by: { ($0["created_at"] as! Int64) < ($1["created_at"] as! Int64) }) {
            let key = "\(r["sentence_id"]!)|\(r["kind"]!)"
            guard var it = items[key] else { continue }
            let fresh = r["fresh"] as? [String: Any]
            if r["answered_at"] == nil || r["answered_at"] is NSNull { if let fresh { it["fresh"] = ["id": r["id"]!, "text": fresh["text"]!] }; items[key] = it; continue }
            var t: [String: Any] = ["id": r["id"]!, "translation": r["translation"] ?? "", "caught": (r["caught"] as? Bool) ?? false, "counted": false, "note": r["note"] ?? "", "answered_at": r["answered_at"]!]
            if let fresh { t["fresh_text"] = fresh["text"]; t["fresh_reference"] = fresh["reference"] }
            var tries = it["tries"] as! [[String: Any]]; tries.append(t); it["tries"] = tries
            items[key] = it
        }
        for key in order {
            var it = items[key]!
            let sid = it["sentence_id"] as! String, missed = it["missed_at"] as! Int64
            let s = sentences.first { $0["id"] as? String == sid }!
            // 걸린 뒤 공책에서 다시 써서 A를 받았으면 그 첫 A를 "한 번 잡음"으로 친다
            let again = allAttempts(s).filter { ($0["grade"] as? String) == "A" && ($0["void"] as? Bool) != true }.compactMap { $0["created_at"] as? Int64 }.filter { $0 > missed }.min()
            if let again { it["caught_at"] = again }
            var stage = 0; var last: Int64 = 0; var noted = again == nil
            var tries = it["tries"] as! [[String: Any]]
            for i in tries.indices {
                let at = tries[i]["answered_at"] as! Int64
                if !noted, let again, at >= again { noted = true; if stage == 0 { stage = 1; last = again } }
                if stage == 3 { continue }
                let caught = tries[i]["caught"] as! Bool
                if tries[i]["fresh_text"] != nil { if stage == 2, caught { stage = 3; tries[i]["counted"] = true }; continue }   // 새 문장에서 걸리면 그 단계에 머문다
                if !caught { stage = 0; tries[i]["counted"] = true; continue }   // 내 문장에서 또 걸리면 처음으로
                if stage == 0 { stage = 1; last = at; tries[i]["counted"] = true }
                else if stage == 1, Self.kday(at) - Self.kday(last) >= Int64(gapDays) { stage = 2; tries[i]["counted"] = true }   // 간격 전에 잡은 것은 연습으로만
            }
            if !noted, let again { noted = true; if stage == 0 { stage = 1; last = again } }
            it["tries"] = tries; it["stage"] = stage
            it["due_at"] = stage == 3 ? NSNull() : stage == 1 ? (Self.kday(last) + Int64(gapDays)) * 86_400_000 - 9 * 3_600_000 : stage == 2 ? Int64(0) : missed
            items[key] = it
        }
        return order.map { items[$0]! }
    }

    mutating func handle(method: String, path: String, query: String, body: [String: Any]) -> (Int, Any) {
        let known: Set<String> = ["api", "auth", "articles", "sentences", "phrases", "quiz", "results", "sessions", "log", "logs", "review", "attempts", "merge", "split", "export", "bookmark", "ask", "highlights", "drills", "next", "answer", "pass", "session-start", "settings", "batch", "trash", "restore", "memo", "free", "related", "links", "void", "grading", "mastered", "test", "weight", "note", "structure", "qa", "structures", "marks", "explain", "pattern", "sub", "reviews", "carry", "rewrites", "fresh", "start", "seen", "result", "finish"]
        let parts = path.split(separator: "/").map(String.init)   // ["api", ...]
        let id = parts.first { !known.contains($0) } ?? ""
        let route = method + " /" + parts.map { known.contains($0) ? $0 : ":id" }.joined(separator: "/")
        // 화면 확인용: LBN_MOCKTOOLONG=1 이면 채점(건너뛰기 제외)·구조 분석이 422 too_long (2026-12-10 "문장을 나누라고 권한다")
        if ProcessInfo.processInfo.environment["LBN_MOCKTOOLONG"] != nil, method == "POST", (route == "POST /api/sentences/:id/attempts" && body["skip"] == nil) || route.hasSuffix("/structure") {
            return (422, ["error": "문장이 길어서 답이 중간에 끊겼습니다", "code": "too_long"])
        }
        switch route {
        case "GET /api/auth": return (200, ["ok": true])
        case "GET /api/articles":
            return (200, articles.sorted { ($0["created_at"] as! Int64) > ($1["created_at"] as! Int64) }.map { a -> [String: Any] in
                let ss = sents(of: a["id"] as! String)
                var g: [String: Int] = [:]
                for s in ss { if let at = s["attempt"] as? [String: Any], let gr = at["grade"] as? String { g[gr, default: 0] += 1 } }
                var o = a; o["sentence_count"] = ss.count; o["done_count"] = g.values.reduce(0, +); o["grades"] = g
                o["review_count"] = reviews.filter { $0["article_id"] as? String == a["id"] as? String }.count
                o["pass_done"] = passes[a["id"] as! String] ?? NSNull()
                return o
            })
        case "POST /api/articles":
            let id = nextId("a")
            articles.append(["id": id, "title": body["title"] ?? "", "source": body["source"] ?? "", "created_at": Date().ms])
            for (i, s) in ((body["sentences"] as? [[String: Any]]) ?? []).enumerated() {
                sentences.append(["id": nextId("s"), "article_id": id, "idx": i, "paragraph": s["paragraph"] ?? 0, "text": s["text"] ?? "", "attempt": NSNull(), "history": []])
            }
            return (200, ["id": id])
        case "GET /api/articles/:id":
            guard var a = articles.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 공책"]) }
            a["sentences"] = sents(of: id)
            a["phrases"] = phrases.filter { $0["article_id"] as? String == id }
            a["reviews"] = reviews.filter { $0["article_id"] as? String == id }.sorted { ($0["created_at"] as! Int64) > ($1["created_at"] as! Int64) }
            a["highlights"] = highlights.filter { $0["article_id"] as? String == id }.map { h -> [String: Any] in
                var o = h
                o["links"] = links.filter { fromKind($0) == "highlight" && $0["from_highlight"] as? String == h["id"] as? String }.map(decorateLink)
                o["backlinks"] = links.filter { $0["to_kind"] as? String == "highlight" && $0["to_id"] as? String == h["id"] as? String }.map(decorateBacklink)
                return o
            }
            a["phrases"] = (a["phrases"] as! [[String: Any]]).map(decoratePhrase)
            var counts: [String: Int] = [:]
            let keys = Set((a["phrases"] as! [[String: Any]]).map { $0["phrase"] as! String } + (a["highlights"] as! [[String: Any]]).map { $0["span"] as! String })
            for d in drills where !(d["feedback"] is NSNull) { let ph = d["phrase"] as! String; if keys.contains(ph) { counts[ph, default: 0] += 1 } }
            a["drill_counts"] = counts
            a["carried"] = currentCarry(except: id) ?? NSNull()   // 지금 들고 있는 한 줄 (설계 16장)
            return (200, a)
        case "PATCH /api/articles/:id":
            if let i = articles.firstIndex(where: { $0["id"] as? String == id }) { for (k, v) in body { articles[i][k] = v } }
            return (200, ["ok": true])
        case "DELETE /api/articles/:id":
            articles.removeAll { $0["id"] as? String == id }; sentences.removeAll { $0["article_id"] as? String == id }
            return (200, ["ok": true])
        case "POST /api/articles/:id/review":
            let r: [String: Any] = ["id": nextId("r"), "article_id": id, "score": body["score"] ?? NSNull(), "created_at": Date().ms,
                                    "summary": "전체적으로 뜻은 잘 잡았다. 관용 표현을 직역하는 버릇만 고치면 된다 — 1, 2번이 그렇다.",
                                    "refs": sentences.filter { $0["article_id"] as? String == id && $0["attempt"] is [String: Any] && ((($0["attempt"] as? [String: Any])?["feedback"] as? [String: Any])?["grade"] as? String) != "skip" }.sorted { ($0["idx"] as! Int) < ($1["idx"] as! Int) }.map { $0["id"]! },
                                    "patterns": [["title": "관용구 직역", "detail": "weigh on, hold steady 같은 구는 사전 뜻보다 기사에서 쓰는 우리말 표현을 찾자."], ["title": "분사구문", "detail": "saying ~ 은 '~라고 말하며'로 앞 절에 붙인다."]],
                                    "praise": "숫자·고유명사를 정확히 옮겼다.",
                                    "compare": ["better": ["관용구를 직역하던 버릇이 줄었다 — weigh on을 '부담을 주다'로 옮겼다.", "분사구문을 앞 절에 자연스럽게 붙였다."],
                                                "worse": ["숫자 단위(km)를 한 번 빠뜨렸다."],
                                                "changed": "문장이 전반적으로 짧아졌다. 뜻은 같지만 기사체보다 구어체에 가깝다."]]
            reviews.append(r); return (200, r)
        case "POST /api/sentences/:id/attempts":
            guard let i = sentences.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let at = Date().ms
            let tr = body["translation"] as? String ?? ""
            let f: [String: Any]
            if body["skip"] != nil { f = fb("skip", ref: "") }
            else if tr.count < 6 { f = fb("D", issues: [["source": sentences[i]["text"] as! String, "mine": tr, "meaning": "문장 전체", "why": "너무 짧다"]], ref: "(참고 번역)") }
            else { f = fb(["A", "B", "C"][seq % 3], issues: seq % 3 == 0 ? [] : [["source": "modestly", "mine": String(tr.prefix(4)), "meaning": "소폭", "why": "정도 부사"]], ref: "(참고 번역) " + tr, expr: [["phrase": "rise modestly", "meaning": "소폭 오르다"]]) }
            seq += 1
            var hist = sentences[i]["history"] as? [[String: Any]] ?? []
            if let prev = sentences[i]["attempt"] as? [String: Any] { hist.append(prev) }
            sentences[i]["history"] = hist
            sentences[i]["attempt"] = attempt(tr, f, at: at)
            // 첨삭 표현은 서버가 표현장에 저장하고 새로 저장된 것을 돌려준다 (같은 문장·같은 표현은 한 번만)
            var saved: [[String: Any]] = []
            let a = articles.first { $0["id"] as? String == sentences[i]["article_id"] as? String }
            for e in (f["expressions"] as? [[String: String]]) ?? [] {
                if phrases.contains(where: { $0["sentence_id"] as? String == id && $0["phrase"] as? String == e["phrase"] }) { continue }
                let seq = (phrases.compactMap { $0["seq"] as? Int }.max() ?? 0) + 1
                let p: [String: Any] = ["id": nextId("p"), "phrase": e["phrase"]!, "meaning": e["meaning"]!, "seq": seq, "sentence_id": id, "article_id": sentences[i]["article_id"]!, "created_at": at, "sentence_text": sentences[i]["text"]!, "article_title": a?["title"] ?? "", "mastered_at": NSNull()]
                phrases.append(p); saved.append(p)
            }
            // 지적과 겹치는 습득 완료 표현은 도장을 떼고 revoked로 기록 (서버 규칙: 정규화 후 한쪽이 다른 쪽에 포함, 3글자 이상).
            // 모의에서는 같은 공책의 습득 완료 표현을 지적에 하나 끼워 넣어 흐름을 보여 준다
            var issues = (f["issues"] as? [[String: String]]) ?? []
            if tr.count >= 6, let mp = phrases.first(where: { $0["article_id"] as? String == sentences[i]["article_id"] as? String && !($0["mastered_at"] is NSNull) }) {
                issues.append(["source": mp["phrase"] as! String, "mine": String(tr.prefix(5)), "meaning": mp["meaning"] as! String, "why": "(모의) 습득 완료 표현인데 틀렸다"])
            }
            var revoked: [[String: Any]] = []
            for iss in issues {
                let src = (iss["source"] ?? "").lowercased()
                guard src.count >= 3 else { continue }
                for j in phrases.indices where !(phrases[j]["mastered_at"] is NSNull) {
                    let ph = (phrases[j]["phrase"] as! String).lowercased()
                    guard ph.count >= 3, src.contains(ph) || ph.contains(src) else { continue }
                    phrases[j]["mastered_at"] = NSNull()
                    let note = "\(iss["source"] ?? "") → \(iss["meaning"] ?? "")"
                    masteryLog.append(["id": nextId("ml"), "phrase_id": phrases[j]["id"]!, "action": "revoked", "note": note, "attempt_id": "at-\(at)", "sentence_id": id, "created_at": at])
                    revoked.append(["id": phrases[j]["id"]!, "phrase": phrases[j]["phrase"]!, "note": note])
                }
            }
            var out = f; out["issues"] = issues; out["id"] = "at-\(at)"; out["translation"] = tr; out["created_at"] = at; out["phrases"] = saved; out["revoked"] = revoked
            if var atv = sentences[i]["attempt"] as? [String: Any], var fb2 = atv["feedback"] as? [String: Any] { fb2["issues"] = issues; atv["feedback"] = fb2; sentences[i]["attempt"] = atv }
            return (200, out)
        case "POST /api/sentences/:id/merge":
            guard let i = sentences.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let aid = sentences[i]["article_id"] as! String
            let ss = sents(of: aid); let pos = ss.firstIndex { $0["id"] as? String == id }!
            let dir = body["dir"] as? String ?? "prev"
            let otherPos = dir == "prev" ? pos - 1 : pos + 1
            guard ss.indices.contains(otherPos) else { return (400, ["error": "붙일 문장이 없습니다"]) }
            let keep = dir == "prev" ? ss[otherPos] : ss[pos]; let drop = dir == "prev" ? ss[pos] : ss[otherPos]
            let text = (keep["text"] as! String) + " " + (drop["text"] as! String)
            let ki = sentences.firstIndex { $0["id"] as? String == keep["id"] as? String }!
            sentences[ki]["text"] = text
            // 붙는 쪽의 채점은 kept의 이전 시도로 옮긴다 (서버와 같은 규칙: 기록은 남는다)
            var hist = (sentences[ki]["history"] as? [[String: Any]]) ?? []
            hist += (drop["history"] as? [[String: Any]]) ?? []
            if let da = drop["attempt"] as? [String: Any] { hist.append(da) }
            sentences[ki]["history"] = hist
            let keepWords = (keep["text"] as! String).split(separator: " ").count
            for i in highlights.indices where highlights[i]["sentence_id"] as? String == drop["id"] as? String {
                highlights[i]["sentence_id"] = keep["id"]!; highlights[i]["start_word"] = (highlights[i]["start_word"] as! Int) + keepWords; highlights[i]["end_word"] = (highlights[i]["end_word"] as! Int) + keepWords
            }
            for i in phrases.indices where phrases[i]["sentence_id"] as? String == drop["id"] as? String { phrases[i]["sentence_id"] = keep["id"]! }
            sentences.removeAll { $0["id"] as? String == drop["id"] as? String }
            for (n, s) in sents(of: aid).enumerated() { let j = sentences.firstIndex { $0["id"] as? String == s["id"] as? String }!; sentences[j]["idx"] = n }
            return (200, ["ok": true, "kept": keep["id"]!, "text": text])
        case "POST /api/sentences/:id/split":
            // 둘로 나누기(2026-11-30): 앞 문장은 id·채점 그대로 글만 앞부분, 뒤는 시도 없는 새 문장을 바로 다음에. 형광펜·포스트잇 소속 옮김
            guard let i = sentences.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let words = (sentences[i]["text"] as! String).trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let at = (body["at"] as? Int) ?? 0
            guard at >= 1, at < words.count else { return (400, ["error": "나눌 자리가 아닙니다"]) }
            let aid = sentences[i]["article_id"] as! String
            let front = words[..<at].joined(separator: " "), back = words[at...].joined(separator: " ")
            sentences[i]["text"] = front
            let newId = nextId("sx")
            let row: [String: Any] = ["id": newId, "article_id": aid, "idx": 0, "paragraph": sentences[i]["paragraph"] ?? 0, "text": back, "attempt": NSNull(), "history": []]
            var order = sents(of: aid); let pos = order.firstIndex { $0["id"] as? String == id }!
            order.insert(row, at: pos + 1); sentences.insert(row, at: i + 1)
            for (n, s) in order.enumerated() { let j = sentences.firstIndex { $0["id"] as? String == s["id"] as? String }!; sentences[j]["idx"] = n }
            for k in highlights.indices where highlights[k]["sentence_id"] as? String == id {
                let s0 = highlights[k]["start_word"] as! Int, e0 = highlights[k]["end_word"] as! Int
                if s0 >= at { highlights[k]["sentence_id"] = newId; highlights[k]["start_word"] = s0 - at; highlights[k]["end_word"] = e0 - at }
                else if e0 >= at { highlights[k]["end_word"] = at - 1; highlights[k]["span"] = words[s0..<at].joined(separator: " ") }
            }
            for k in phrases.indices where phrases[k]["sentence_id"] as? String == id {
                let ph = phrases[k]["phrase"] as! String
                if !front.contains(ph), back.contains(ph) { phrases[k]["sentence_id"] = newId }
            }
            return (200, ["ok": true, "kept": id, "added": newId, "text": front, "added_text": back])
        case "DELETE /api/attempts/:id":
            return (200, ["ok": true, "removed": true])
        case "PUT /api/attempts/:id/void":
            // 서버와 같은 계산: 그 문장의 시도 전체에서 표시를 바꾸고, 지금 번역 = 마지막 유효 시도, 나머지는 history
            let on = (body["void"] as? Bool) ?? true
            guard let si = sentences.firstIndex(where: { s in
                ((s["history"] as? [[String: Any]]) ?? []).contains { $0["id"] as? String == id } || (s["attempt"] as? [String: Any])?["id"] as? String == id
            }) else { return (404, ["error": "시도를 찾을 수 없습니다"]) }
            var list = ((sentences[si]["history"] as? [[String: Any]]) ?? []) + [sentences[si]["attempt"] as? [String: Any]].compactMap { $0 }
            list.sort { ($0["created_at"] as! Int64) < ($1["created_at"] as! Int64) }
            if on, list.last?["id"] as? String != id { return (400, ["error": "가장 최근 시도만 잘못 눌렀다고 표시할 수 있습니다"]) }
            for i in list.indices where list[i]["id"] as? String == id { list[i]["void"] = on }
            let cur = list.last { !(($0["void"] as? Bool) ?? false) }
            sentences[si]["attempt"] = cur ?? NSNull()
            sentences[si]["history"] = list.filter { $0["id"] as? String != cur?["id"] as? String }
            return (200, ["ok": true, "id": id, "void": on])
        case "DELETE /api/sentences/:id":
            guard let s = sentences.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let t = nextId("t"); trash[t] = s
            sentences.removeAll { $0["id"] as? String == id }
            return (200, ["ok": true, "trash_id": t])
        case "POST /api/trash/:id/restore":
            guard let s = trash[id] else { return (404, ["error": "휴지통에 없다"]) }
            sentences.append(s); trash[id] = nil
            return (200, ["ok": true, "sentence_id": s["id"]!])
        case "GET /api/structures":
            // 분석한 문장 전부, 최근 분석 순. LBN_STRUCTURES=1이면 s1·s3·s7을 미리 분석해 둔 것으로
            if ProcessInfo.processInfo.environment["LBN_STRUCTURES"] == "1", structures.isEmpty {
                for (i, sid) in ["s1", "s3", "s7"].enumerated() {
                    let t = sentences.first { $0["id"] as? String == sid }?["text"] as? String ?? ""
                    structures[sid] = ["skeleton": "주어(\(t.split(separator: " ").prefix(2).joined(separator: " "))) + 동사 + 목적어 — 뒤에 때를 나타내는 전치사구", "chunks": [], "reading": "주어와 동사를 먼저 잡는다.", "pitfalls": [], "mine": "", "created_at": Date().ms - Int64(i) * 86_400_000, "cached": true]
                }
                sentenceQA.append(["id": nextId("q"), "sentence_id": "s1", "question": "왜 on인가?", "answer": "(모의) 요일 앞에는 **on**을 쓴다.", "created_at": Date().ms, "marks": ["요일 앞에는"]])
            }
            let rows: [[String: Any]] = structures.compactMap { (sid, st) in
                guard let s = sentences.first(where: { $0["id"] as? String == sid }) else { return nil }
                let a = articles.first { $0["id"] as? String == s["article_id"] as? String }
                let grade: Any = (s["attempt"] as? [String: Any])?["grade"] ?? NSNull()
                return ["sentence_id": sid, "text": s["text"] ?? "", "idx": s["idx"] ?? 0, "article_id": s["article_id"] ?? "", "title": a?["title"] ?? "", "created_at": st["created_at"] ?? 0,
                        "qa_count": sentenceQA.filter { $0["sentence_id"] as? String == sid }.count, "grade": grade, "skeleton": st["skeleton"] ?? "",
                        "marks": sentenceQA.filter { $0["sentence_id"] as? String == sid }.flatMap { ($0["marks"] as? [String]) ?? [] }, "memo": st["memo"] ?? NSNull()]
            }.sorted { ($0["created_at"] as! Int64) > ($1["created_at"] as! Int64) }
            return (200, rows)
        case "GET /api/phrases/test":
            var last: [String: (Bool, Int64, Int, Int)] = [:]
            for r in quizResults { let k = r["key"] as! String; let p = last[k]; let c = r["correct"] as! Bool; last[k] = (c, r["created_at"] as! Int64, (p?.2 ?? 0) + 1, (p?.3 ?? 0) + (c ? 0 : 1)) }
            return (200, phrases.reversed().map { p -> [String: Any] in
                let key = "pr|\(p["id"]!)"; let l = last[key]
                let mk = "pm|\(p["id"]!)"; let ml = last[mk]
                let s = sentences.first { $0["id"] as? String == p["sentence_id"] as? String }
                return ["id": p["id"]!, "key": key, "phrase": p["phrase"]!, "meaning": p["meaning"]!, "seq": p["seq"] ?? NSNull(), "weight": p["weight"] ?? 0, "note": p["note"] ?? NSNull(), "mastered_at": p["mastered_at"] ?? NSNull(), "sentence_id": p["sentence_id"]!, "article_id": p["article_id"]!,
                        "sentence_text": s?["text"] ?? NSNull(), "sentence_idx": s?["idx"] ?? NSNull(), "article_title": p["article_title"] ?? NSNull(),
                        "last_correct": l.map { $0.0 } ?? NSNull(), "last_at": l.map { $0.1 } ?? NSNull(), "tries": l?.2 ?? 0, "wrong": l?.3 ?? 0,
                        "m_key": mk, "m_last_correct": ml.map { $0.0 } ?? NSNull(), "m_last_at": ml.map { $0.1 } ?? NSNull(), "m_tries": ml?.2 ?? 0, "m_wrong": ml?.3 ?? 0]
            } as [[String: Any]])
        case "POST /api/phrases/:id/explain":
            guard let p = phrases.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "표현을 찾을 수 없습니다"]) }
            if ProcessInfo.processInfo.environment["LBN_EXPLAINFAIL"] == "1" { return (429, ["error": "하루 Claude 호출 상한(300)에 닿았습니다"]) }   // 화면 확인용
            if let had = Self.explains[id] ?? madeExplains[id] { return (200, had) }
            let ph = p["phrase"] as! String
            madeExplains[id] = ["nuance": "(모의) '\(ph)'의 느낌 한 문단.", "usages": [["pattern": ph, "note": "대표", "example": "(mock) A simple example.", "example_ko": "(모의) 간단한 예문."]], "created_at": Date().ms]
            return (200, madeExplains[id]!)
        case "GET /api/phrases/memo": return (200, ["memo": memo ?? NSNull()] as [String: Any])
        case "POST /api/phrases/memo/start":
            let had = memo != nil
            if !had { memo = ["id": nextId("mm"), "started_at": Date().ms, "ended_at": NSNull(), "items": [[String: Any]]()] }
            var o = memo!; o["resumed"] = had; return (200, o)
        case "PUT /api/phrases/memo/:id/seen", "PUT /api/phrases/memo/:id/result":
            guard var m = memo, m["id"] as? String == id else { return (409, ["error": "이미 끝난 암기장입니다"]) }
            let pid = body["phrase_id"] as? String ?? ""
            var items = m["items"] as! [[String: Any]]
            guard let pi = phrases.firstIndex(where: { $0["id"] as? String == pid }) else { return (404, ["error": "표현을 찾을 수 없습니다"]) }
            let k = items.firstIndex { $0["phrase_id"] as? String == pid }
            if route.hasSuffix("/seen") {
                if k == nil { items.append(["phrase_id": pid, "seen_at": Date().ms, "recall": NSNull(), "advanced": NSNull(), "passed": false, "drill_id": NSNull(), "tested_at": NSNull()]) }
                m["items"] = items; memo = m
                return (200, ["ok": true, "phrase_id": pid, "seen_at": Date().ms])
            }
            guard let k else { return (400, ["error": "이 암기장에서 본 표현이 아닙니다"]) }
            let recall = body["recall"] as? Bool ?? false
            var adv: Bool?
            if recall, let did = body["drill_id"] as? String {
                guard let d = drills.first(where: { $0["id"] as? String == did && $0["phrase_id"] as? String == pid }), let f = d["feedback"] as? [String: Any] else { return (400, ["error": "이 암기장에서 받은 내 문장 채점이 아닙니다"]) }
                adv = f["used_expression"] as? Bool == true && ["A", "B"].contains(d["grade"] as? String ?? "")
            }
            let passed = recall && adv == true, failed = !recall || adv == false
            let had = !(phrases[pi]["mastered_at"] is NSNull) && phrases[pi]["mastered_at"] != nil
            if passed { memoPassed[pid, default: 0] += 1; if !had { phrases[pi]["mastered_at"] = Date().ms } }
            if failed, had { phrases[pi]["mastered_at"] = NSNull() }
            items[k]["recall"] = recall; items[k]["advanced"] = adv ?? NSNull(); items[k]["passed"] = passed; items[k]["drill_id"] = body["drill_id"] ?? NSNull(); items[k]["tested_at"] = Date().ms
            m["items"] = items; memo = m
            return (200, ["ok": true, "phrase_id": pid, "recall": recall, "advanced": adv ?? NSNull(), "passed": passed, "mastered_at": phrases[pi]["mastered_at"] ?? NSNull(), "revoked": failed && had, "memo_level": memoPassed[pid] ?? 0] as [String: Any])
        case "POST /api/phrases/memo/:id/finish":
            guard var m = memo else { return (404, ["error": "암기장을 찾을 수 없습니다"]) }
            m["ended_at"] = Date().ms; memo = nil; return (200, m)
        case "GET /api/phrases":
            let q = query.split(separator: "=").dropFirst().joined().removingPercentEncoding?.lowercased() ?? ""
            return (200, phrases.filter { q.isEmpty || ($0["phrase"] as! String).lowercased().contains(q) || ($0["meaning"] as! String).lowercased().contains(q) }.reversed().map(decoratePhrase) as [[String: Any]])
        case "POST /api/phrases":
            let sid = body["sentence_id"] as? String ?? ""
            let s = sentences.first { $0["id"] as? String == sid }
            let a = articles.first { $0["id"] as? String == body["article_id"] as? String }
            let seq = (phrases.compactMap { $0["seq"] as? Int }.max() ?? 0) + 1   // 붙인 순서 번호: MAX+1
            let p: [String: Any] = ["id": nextId("p"), "phrase": body["phrase"] ?? "", "meaning": body["meaning"] ?? "", "seq": seq, "sentence_id": sid, "article_id": body["article_id"] ?? "", "created_at": Date().ms, "sentence_text": s?["text"] ?? "", "article_title": a?["title"] ?? "", "mastered_at": NSNull()]
            phrases.append(p); return (200, p)
        case "POST /api/sentences/:id/pattern":
            // 첨삭 설명 속 패턴을 표현장에(2026-12-10): 없는 문장 404, 빈·120자 초과 400, 같은 문장·같은 표현이 있으면 그것(Claude 없이), 아니면 모의 한 줄 뜻으로 새 표현(2초 늦음)
            let phrase = (body["phrase"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let s = sentences.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "문장을 찾을 수 없습니다"]) }
            if phrase.isEmpty || phrase.count > 120 { return (400, ["error": "표현이 올바르지 않습니다"]) }
            if let dup = phrases.first(where: { $0["sentence_id"] as? String == id && $0["phrase"] as? String == phrase }) { return (200, dup) }
            let aid = s["article_id"] as? String ?? ""
            let a = articles.first { $0["id"] as? String == aid }
            let seq = (phrases.compactMap { $0["seq"] as? Int }.max() ?? 0) + 1
            let p: [String: Any] = ["id": nextId("p"), "phrase": phrase, "meaning": "(모의 뜻) \(phrase) — 첨삭 설명에서", "seq": seq, "sentence_id": id, "article_id": aid, "created_at": Date().ms, "sentence_text": s["text"] ?? "", "article_title": a?["title"] ?? "", "mastered_at": NSNull()]
            phrases.append(p); return (200, p)
        case "DELETE /api/phrases/:id":
            phrases.removeAll { $0["id"] as? String == id }
            let gone = links.filter { (fromKind($0) == "phrase" && $0["from_highlight"] as? String == id) || ($0["to_kind"] as? String == "phrase" && $0["to_id"] as? String == id) }.map { $0["id"] as! String }
            links.removeAll { gone.contains($0["id"] as! String) }   // 나간 링크·들어온 링크 cascade
            return (200, ["ok": true])
        case "POST /api/sentences/:id/structure":
            let qaOf: ([String: Any]) -> [String: Any] = { [sentenceQA] o in var o = o; o["qa"] = sentenceQA.filter { $0["sentence_id"] as? String == id }; return o }
            if let saved = structures[id], (body["force"] as? Bool) != true { var o = saved; o["cached"] = true; o["memo"] = saved["memo"] ?? NSNull(); return (200, qaOf(o)) }
            guard let s = sentences.first(where: { $0["id"] as? String == id }), let text = s["text"] as? String else { return (404, ["error": "문장을 찾을 수 없습니다"]) }
            var o = mockStructure(text, mine: s["attempt"] is [String: Any] ? "주어·동사는 바로 잡았지만 마지막 전치사구를 목적어에 걸어 읽었다. 첨삭의 지적도 그 자리다." : "", memo: structures[id]?["memo"])
            structures[id] = o
            return (200, qaOf(o))
        case "POST /api/sentences/:id/structure/sub", "POST /api/drills/:id/structure/sub":
            // 덩어리 한 번 더 분석(2026-12-10): 404 분석 없음, 400 번호 틀림·6단어 미만, 같은 글자가 있으면 그대로(cached), 아니면 모의 분석을 붙여 subs 전체(2초 늦음)
            let isDrill = route.hasPrefix("POST /api/drills")
            guard var st = isDrill ? drillStructures[id] : structures[id] else { return (404, ["error": "구조 분석을 먼저 받아야 합니다"]) }
            let chunks = st["chunks"] as? [[String: Any]] ?? []
            let text = ((body["chunk"] as? Int).flatMap { chunks.indices.contains($0) ? chunks[$0]["text"] as? String : nil } ?? "").trimmingCharacters(in: .whitespaces)
            if text.isEmpty { return (400, ["error": "덩어리를 찾을 수 없습니다"]) }
            if text.split(whereSeparator: { $0.isWhitespace }).count < 6 { return (400, ["error": "짧은 덩어리는 더 나눌 것이 없습니다"]) }
            var subs = st["subs"] as? [[String: Any]] ?? []
            if (body["force"] as? Bool) != true, subs.contains(where: { $0["text"] as? String == text }) { return (200, ["subs": subs, "cached": true]) }
            var a = mockStructure(text, mine: "", memo: nil)
            a["memo"] = nil; a["created_at"] = nil; a["cached"] = nil
            a["skeleton"] = "(덩어리 안) " + (a["skeleton"] as? String ?? "")
            a["reading"] = "이 덩어리는 앞의 동사에 걸린다. " + (a["reading"] as? String ?? "")
            subs.removeAll { $0["text"] as? String == text }
            subs.append(["text": text, "analysis": a, "created_at": Date().ms])
            st["subs"] = subs
            if isDrill { drillStructures[id] = st } else { structures[id] = st }
            return (200, ["subs": subs, "cached": false])
        case "PUT /api/sentences/:id/qa/:id/marks":
            let qid = parts.count > 4 ? parts[4] : ""
            guard let i = sentenceQA.firstIndex(where: { $0["id"] as? String == qid && $0["sentence_id"] as? String == id }) else { return (404, ["error": "없는 문답"]) }
            let ms = Array(((body["marks"] as? [String]) ?? []).prefix(50))
            sentenceQA[i]["marks"] = ms
            return (200, ["ok": true, "marks": ms])
        case "DELETE /api/sentences/:id/qa/:id":
            let qid = parts.last ?? ""
            sentenceQA.removeAll { $0["id"] as? String == qid && $0["sentence_id"] as? String == id }
            return (200, ["ok": true])
        case "PUT /api/phrases/:id/note":
            guard let i = phrases.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 표현"]) }
            let n = (body["note"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nv: Any = n.isEmpty ? NSNull() : n
            phrases[i]["note"] = nv
            return (200, ["ok": true, "id": id, "note": nv])
        case "PUT /api/phrases/:id/weight":
            guard let i = phrases.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 표현"]) }
            let w = max(0, min(3, (body["weight"] as? Int) ?? 0))
            phrases[i]["weight"] = w
            return (200, ["ok": true, "id": id, "weight": w])
        case "PUT /api/phrases/:id/mastered":
            guard let i = phrases.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 표현"]) }
            let on = (body["on"] as? Bool) ?? true
            let at: Any = on ? Date().ms : NSNull()
            phrases[i]["mastered_at"] = at
            masteryLog.append(["id": nextId("ml"), "phrase_id": id, "action": on ? "mastered" : "unmastered", "note": NSNull(), "attempt_id": NSNull(), "sentence_id": NSNull(), "created_at": Date().ms])
            return (200, ["ok": true, "id": id, "mastered_at": at])
        case "GET /api/quiz":
            var items: [[String: Any]] = []
            var last: [String: (Bool, Int64, Int, Int)] = [:]
            for r in quizResults { let k = r["key"] as! String; let p = last[k]; let c = r["correct"] as! Bool; last[k] = (c, r["created_at"] as! Int64, (p?.2 ?? 0) + 1, (p?.3 ?? 0) + (c ? 0 : 1)) }
            for s in sentences {
                guard let at = s["attempt"] as? [String: Any], let f = at["feedback"] as? [String: Any], at["grade"] as? String != "skip" else { continue }
                let a = articles.first { $0["id"] as? String == s["article_id"] as? String }
                for iss in (f["issues"] as? [[String: String]]) ?? [] {
                    let key = "\(s["id"]!)|\(iss["source"]!)"; let l = last[key]
                    items.append(["key": key, "kind": "issue", "sentence_id": s["id"]!, "article_id": s["article_id"]!, "article_title": a?["title"] ?? "", "sentence_idx": s["idx"]!, "sentence_text": s["text"]!,
                                  "source": iss["source"]!, "mine": iss["mine"]!, "meaning": iss["meaning"]!, "why": iss["why"]!, "issued_at": at["created_at"]!,
                                  "last_correct": l.map { $0.0 } ?? NSNull(), "last_at": l.map { $0.1 } ?? NSNull(), "tries": l?.2 ?? 0, "wrong": l?.3 ?? 0])
                }
            }
            for p in phrases where p["mastered_at"] is NSNull || p["mastered_at"] == nil {   // 습득 완료는 시험지에서 뺀다
                let key = "\(p["sentence_id"]!)|\(p["phrase"]!)"; let l = last[key]
                let s = sentences.first { $0["id"] as? String == p["sentence_id"] as? String }
                items.append(["key": key, "kind": "phrase", "sentence_id": p["sentence_id"]!, "article_id": p["article_id"]!, "article_title": p["article_title"]!, "sentence_idx": s?["idx"] ?? 0, "sentence_text": s?["text"] ?? "",
                              "source": p["phrase"]!, "mine": "", "meaning": p["meaning"]!, "why": "", "issued_at": p["created_at"]!,
                              "last_correct": l.map { $0.0 } ?? NSNull(), "last_at": l.map { $0.1 } ?? NSNull(), "tries": l?.2 ?? 0, "wrong": l?.3 ?? 0])
            }
            for h in highlights {
                let key = "h|\(h["id"]!)"; let l = last[key]
                let s = sentences.first { $0["id"] as? String == h["sentence_id"] as? String }
                let a = articles.first { $0["id"] as? String == h["article_id"] as? String }
                let ans = h["answer"] as! [String: Any]
                items.append(["key": key, "kind": "highlight", "sentence_id": h["sentence_id"]!, "article_id": h["article_id"]!, "article_title": a?["title"] ?? "", "sentence_idx": s?["idx"] ?? 0, "sentence_text": s?["text"] ?? "",
                              "source": h["span"]!, "mine": "", "meaning": ans["meaning"]!, "why": ans["why"]!, "issued_at": h["created_at"]!,
                              "last_correct": l.map { $0.0 } ?? NSNull(), "last_at": l.map { $0.1 } ?? NSNull(), "tries": l?.2 ?? 0, "wrong": l?.3 ?? 0])
            }
            return (200, items)
        case "POST /api/quiz/results":
            let key = body["key"] as? String ?? "", correct = body["correct"] as? Bool ?? false
            quizResults.append(["id": nextId("q"), "key": key, "source": body["source"] ?? "", "correct": correct, "created_at": Date().ms, "kind": key.contains("|") ? "issue" : "phrase"])
            // 표현장 시험에서 몰랐다 → 습득 완료였으면 도장을 떼고 기록 (2026-11-18)
            if key.hasPrefix("pr|") || key.hasPrefix("pm|"), !correct, let i = phrases.firstIndex(where: { $0["id"] as? String == String(key.dropFirst(3)) }), !(phrases[i]["mastered_at"] is NSNull) {
                phrases[i]["mastered_at"] = NSNull()
                masteryLog.append(["id": nextId("ml"), "phrase_id": phrases[i]["id"]!, "action": "revoked", "note": "표현장 시험에서 몰랐음", "attempt_id": NSNull(), "sentence_id": phrases[i]["sentence_id"]!, "created_at": Date().ms])
                return (200, ["ok": true, "revoked": true])
            }
            return (200, ["ok": true])
        case "GET /api/sessions":
            return (200, sessions.sorted { ($0["started_at"] as! Int64) > ($1["started_at"] as! Int64) })
        case "POST /api/sessions":
            let start = (body["started_at"] as? NSNumber)?.int64Value ?? 0
            let done = sentences.compactMap { s -> (Int64, String, String)? in
                guard let at = s["attempt"] as? [String: Any], let t = at["created_at"] as? Int64, t >= start else { return nil }
                return (t, at["grade"] as! String, s["article_id"] as! String)
            }
            let drsCheck = drills.filter { !($0["feedback"] is NSNull) && (($0["answered_at"] as? Int64) ?? 0) >= start }
            guard !done.isEmpty || !drsCheck.isEmpty else { return (400, ["error": "시작 이후 채점한 문장이 없습니다"]) }
            let pts: [String: Int] = ["A": 100, "B": 80, "C": 50, "D": 20]
            // 응용(써 보기·응용 탭)도 함께 센다
            let drs = drills.filter { !($0["feedback"] is NSNull) && (($0["answered_at"] as? Int64) ?? 0) >= start }
            let g = done.compactMap { pts[$0.1] } + drs.compactMap { pts[$0["grade"] as? String ?? ""] }
            let titles = Array(Set(done.map { $0.2 })).compactMap { id in articles.first { $0["id"] as? String == id }?["title"] as? String }
            let ended = max(done.map(\.0).max() ?? 0, drs.compactMap { $0["answered_at"] as? Int64 }.max() ?? 0)
            let s: [String: Any] = ["id": nextId("ss"), "started_at": start, "ended_at": ended, "attempts": done.count + drs.count, "drills": drs.count, "score": g.isEmpty ? NSNull() : Int((Double(g.reduce(0, +)) / Double(g.count)).rounded()), "articles": titles, "created_at": Date().ms,
                                    "review": ["summary": "(모의) 오늘은 관용구를 직역하는 버릇이 줄었다.", "keep": "숫자와 고유명사를 정확히 옮긴 것", "next": "weigh on 같은 구동사는 우리말 표현부터 떠올리기",
                                               // 기사별 총평: 그 시간에 둘 이상 번역했으면 기사마다 (화면 확인용 LBN_BYARTICLE=1이면 하나여도 두 기사로)
                                               "by_article": (titles.count > 1 || ProcessInfo.processInfo.environment["LBN_BYARTICLE"] == "1")
                                                   ? (titles.count > 1 ? titles : titles + ["Seoul to expand bike lanes along Han River"]).map { ["title": $0, "summary": "(모의) \($0.prefix(12))… 기사에서는 동사 시제를 잘 살렸다. 전치사구 위치는 아직 흔들린다.", "next": "때를 나타내는 구는 앞으로 빼기"] }
                                                   : []]]
            sessions.append(s); return (200, s)
        case "POST /api/sessions/:id/review":
            if let i = sessions.firstIndex(where: { $0["id"] as? String == id }) {
                if sessions[i]["review"] == nil || sessions[i]["review"] is NSNull { sessions[i]["review"] = ["summary": "(모의 재시도) 총평", "keep": "꾸준함", "next": "다음엔 응용도 같이"] }
                return (200, ["review": sessions[i]["review"]!])
            }
            return (404, ["error": "없는 세션"])
        case "DELETE /api/sessions/:id":
            sessions.removeAll { $0["id"] as? String == id }; return (200, ["ok": true])
        case "PUT /api/sessions/:id/memo":
            // 내 메모 (2026-11-24): trim + 1000자, 빈 문자열이면 null로 지움
            guard let i = sessions.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 기록"]) }
            let t = String(((body["memo"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
            sessions[i]["memo"] = t.isEmpty ? NSNull() : t
            return (200, ["ok": true, "memo": sessions[i]["memo"]!])
        case "PUT /api/sentences/:id/structure/memo":
            guard structures[id] != nil else { return (404, ["error": "분석이 없다"]) }
            let t = String(((body["memo"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
            structures[id]!["memo"] = t.isEmpty ? NSNull() : t
            return (200, ["ok": true, "memo": structures[id]!["memo"]!])
        case "GET /api/log":
            var attempts: [[String: Any]] = []
            for s in sentences {
                let a = articles.first { $0["id"] as? String == s["article_id"] as? String }
                let all = ((s["history"] as? [[String: Any]]) ?? []) + [s["attempt"] as? [String: Any]].compactMap { $0 }
                for at in all {
                    attempts.append(["id": at["id"] ?? "\(s["id"]!)-\(at["created_at"]!)", "sentence_id": s["id"]!, "article_id": s["article_id"]!, "translation": at["translation"]!, "grade": at["grade"]!, "created_at": at["created_at"]!, "void": ((at["void"] as? Bool) ?? false) ? 1 : 0, "idx": s["idx"]!, "text": s["text"]!, "title": a?["title"] ?? ""])
                }
            }
            attempts.sort { ($0["created_at"] as! Int64) < ($1["created_at"] as! Int64) }
            let revs = reviews.map { r -> [String: Any] in
                let a = articles.first { $0["id"] as? String == r["article_id"] as? String }
                return ["id": r["id"]!, "article_id": r["article_id"]!, "title": a?["title"] ?? "", "score": r["score"]!, "created_at": r["created_at"]!, "summary": r["summary"]!,
                        "patterns": r["patterns"] ?? [], "praise": r["praise"] ?? "", "compare": r["compare"] ?? NSNull()]
            }
            let ds = drills.filter { !($0["feedback"] is NSNull) }.map { d -> [String: Any] in
                let sid = d["sentence_id"] as? String
                let aid = sentences.first { $0["id"] as? String == sid }?["article_id"] as? String
                    ?? phrases.first { $0["id"] as? String == d["phrase_id"] as? String }?["article_id"] as? String
                let title = articles.first { $0["id"] as? String == aid }?["title"] as? String
                return ["id": d["id"]!, "phrase": d["phrase"]!, "korean": d["korean"]!, "kind": d["kind"] ?? "prompt", "answer": d["answer"]!, "grade": d["grade"]!, "used_expression": (d["feedback"] as! [String: Any])["used_expression"]!, "answered_at": d["answered_at"]!, "article_id": aid ?? NSNull(), "title": title ?? NSNull()]
            }
            let qs = quizResults.map { q -> [String: Any] in
                var o = q
                let sid = (q["key"] as? String ?? "").split(separator: "|").first.map(String.init)
                let aid = sentences.first { $0["id"] as? String == sid }?["article_id"] as? String
                o["article_id"] = aid ?? NSNull(); o["title"] = articles.first { $0["id"] as? String == aid }?["title"] ?? NSNull()
                return o
            }
            return (200, ["since": now - 60 * 86_400_000, "attempts": attempts, "sessions": sessions, "reviews": revs, "quiz": qs, "drills": ds])
        case "GET /api/articles/:id/pass":
            return (200, passes[id].map { ["done": $0, "updated_at": Date().ms] as [String: Any] } ?? NSNull())
        case "PUT /api/articles/:id/pass":
            let done = body["done"] as? [String] ?? []
            let sids = sentences.filter { $0["article_id"] as? String == id }.compactMap { $0["id"] as? String }
            if !sids.isEmpty, sids.allSatisfy(done.contains) { passes[id] = nil; return (200, ["ok": true, "finished": true, "updated_at": Date().ms]) }
            passes[id] = done; return (200, ["ok": true, "updated_at": Date().ms])
        case "DELETE /api/articles/:id/pass":
            passes[id] = nil; return (200, ["ok": true])
        case "GET /api/session-start":
            // 2026-12-04: last_at(시작 뒤 마지막 채점, 없으면 null)·gap_min·now
            if ProcessInfo.processInfo.environment["LBN_RESTED"] == "1", sessionStart == nil { sessionStart = Date().ms - 3_600_000 }
            guard let st = sessionStart else { return (200, NSNull()) }
            let graded = sentences.compactMap { ($0["attempt"] as? [String: Any])?["created_at"] as? Int64 }.filter { $0 >= st }
            let lastAt: Any = restedLastAt ?? graded.max() ?? NSNull()
            return (200, ["started_at": st, "last_at": lastAt, "gap_min": gapMin, "now": Date().ms])
        case "GET /api/settings":
            return (200, ["session_gap_min": gapMin, "rewrite_gap_days": gapDays])
        case "PUT /api/settings":
            // 준 것만 바꾼다 (2026-12-23)
            if let g = body["session_gap_min"] { guard let g = g as? Int, (5...600).contains(g) else { return (400, ["error": "쉬는 시간은 5~600분"]) }; gapMin = g }
            if let d = body["rewrite_gap_days"] { guard let d = d as? Int, (1...30).contains(d) else { return (400, ["error": "다시 쓰기 간격은 1~30일"]) }; gapDays = d }
            return (200, ["ok": true, "session_gap_min": gapMin, "rewrite_gap_days": gapDays])
        case "PUT /api/reviews/:id/carry":
            guard let i = reviews.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 총평"]) }
            guard var c = reviews[i]["carry"] as? [String: Any], !((c["line"] as? String) ?? "").isEmpty else { return (404, ["error": "들고 갈 한 줄이 없는 총평"]) }
            let v = (body["pinned"] as? Bool) ?? true
            c["pinned"] = v; reviews[i]["carry"] = c
            return (200, ["ok": true, "pinned": v])
        case "GET /api/rewrites":
            let all = rewriteItems(); let nowMs = Date().ms
            let isDue: ([String: Any]) -> Bool = { it in (it["stage"] as! Int) != 3 && ((it["due_at"] as? Int64) ?? 0) <= nowMs }
            let today: ([String: Any]) -> Bool = { it in (it["tries"] as! [[String: Any]]).contains { Self.kday($0["answered_at"] as! Int64) == Self.kday(nowMs) } }
            let kinds = Self.kindOrder.map { k -> [String: Any] in
                let xs = all.filter { $0["kind"] as? String == k }
                return ["kind": k, "label": Self.kindLabels[k]!, "total": xs.count, "due": xs.filter(isDue).count, "todo": xs.filter { ($0["stage"] as! Int) == 0 }.count,
                        "going": xs.filter { [1, 2].contains($0["stage"] as! Int) }.count, "done": xs.filter { ($0["stage"] as! Int) == 3 }.count]
            }
            var params: [String: String] = [:]
            for kv in query.split(separator: "&") { let p = kv.split(separator: "=", maxSplits: 1).map(String.init); if p.count == 2 { params[p[0]] = p[1].removingPercentEncoding } }
            var kind = params["kind"].flatMap { $0.isEmpty ? nil : $0 }
            if kind == nil {
                // 갈래를 안 고르고 들어오면 들고 있는 한 줄의 갈래(차례인 문장이 있을 때), 아니면 차례가 가장 많은 갈래
                if let ck = currentCarry(except: "")?["kind"] as? String, let kk = kinds.first(where: { $0["kind"] as? String == ck }), (kk["due"] as! Int) > 0 { kind = ck }
                else { kind = kinds.max { ($0["due"] as! Int) < ($1["due"] as! Int) }?["kind"] as? String }
            }
            var items = all.filter { $0["kind"] as? String == kind && (today($0) || isDue($0)) }
            // 오늘 한 것 → 새 문장 차례 → 간격이 지난 것 → 최근에 걸린 것
            let rank: ([String: Any]) -> (Int, Int64) = { it in let st = it["stage"] as! Int; return (today(it) ? 0 : st == 2 ? 1 : st == 1 ? 2 : 3, -(it["missed_at"] as! Int64)) }
            items.sort { let a = rank($0), b = rank($1); return a.0 != b.0 ? a.0 < b.0 : a.1 < b.1 }
            let nextAt = all.filter { $0["kind"] as? String == kind && !isDue($0) && !($0["due_at"] is NSNull) }.compactMap { $0["due_at"] as? Int64 }.min()
            return (200, ["gap_days": gapDays, "kind": kind ?? NSNull(), "kinds": kinds, "items": Array(items.prefix(40)), "next_at": nextAt ?? NSNull()])
        case "POST /api/rewrites":
            guard let sid = body["sentence_id"] as? String, let kind = body["kind"] as? String, let tr = (body["translation"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !tr.isEmpty else { return (400, ["error": "sentence_id·kind·translation이 필요하다"]) }
            guard let it = rewriteItems().first(where: { $0["sentence_id"] as? String == sid && $0["kind"] as? String == kind }) else { return (404, ["error": "다시 쓸 문장이 아니다"]) }
            let issues = (it["then"] as! [String: Any])["issues"] as! [[String: Any]]
            let meaning = issues.first?["meaning"] as? String ?? "", source = issues.first?["source"] as? String ?? ""
            // 모의 채점: 맞는 뜻이 그대로 들어 있으면 잡은 것으로(그 갈래만 본다)
            let caught = tr.contains(meaning)
            let note = caught ? "'\(source)'를 '\(meaning)'으로 잡았다. 이 갈래만 봤다." : "'\(source)'를 또 낱말대로 읽었다. 뜻은 알려 주지 않는다 — 이 갈래 하나만 봤고 다른 데는 보지 않았다."
            let nowMs = Date().ms
            var rid: String
            if let fid = body["fresh_id"] as? String {
                guard let i = rewrites.firstIndex(where: { $0["id"] as? String == fid && ($0["answered_at"] == nil || $0["answered_at"] is NSNull) }) else { return (400, ["error": "그 새 문장은 없거나 이미 풀었다"]) }
                rewrites[i]["translation"] = tr; rewrites[i]["caught"] = caught; rewrites[i]["note"] = note; rewrites[i]["answered_at"] = nowMs; rid = fid
            } else {
                rid = nextId("rw")
                rewrites.append(["id": rid, "sentence_id": sid, "article_id": it["article_id"]!, "kind": kind, "attempt_id": (it["then"] as! [String: Any])["attempt_id"]!, "fresh": NSNull(), "translation": tr, "caught": caught, "note": note, "created_at": nowMs, "answered_at": nowMs])
            }
            let item = rewriteItems().first { $0["sentence_id"] as? String == sid && $0["kind"] as? String == kind }!
            let counted = (item["tries"] as! [[String: Any]]).first { $0["id"] as? String == rid }?["counted"] as? Bool ?? false
            return (200, ["id": rid, "caught": caught, "counted": counted, "note": note, "item": item])
        case "POST /api/rewrites/fresh":
            guard let sid = body["sentence_id"] as? String, let kind = body["kind"] as? String else { return (400, ["error": "sentence_id·kind가 필요하다"]) }
            guard let it = rewriteItems().first(where: { $0["sentence_id"] as? String == sid && $0["kind"] as? String == kind }) else { return (404, ["error": "다시 쓸 문장이 아니다"]) }
            if let f = it["fresh"] as? [String: Any] { return (200, f) }   // 안 푼 새 문장이 있으면 그것
            guard (it["stage"] as! Int) == 2 else { return (400, ["error": "두 번 잡은 문장이 아니다"]) }
            let issues = (it["then"] as! [String: Any])["issues"] as! [[String: Any]]
            let fid = nextId("rw")
            let fresh: [String: Any] = ["text": "Rising costs have weighed on small businesses this year.", "trap": issues.first?["source"] ?? "", "meaning": issues.first?["meaning"] ?? "", "reference": "오르는 비용이 올해 소상공인들에게 부담을 주었다."]
            rewrites.append(["id": fid, "sentence_id": sid, "article_id": it["article_id"]!, "kind": kind, "attempt_id": (it["then"] as! [String: Any])["attempt_id"]!, "fresh": fresh, "translation": NSNull(), "caught": NSNull(), "note": NSNull(), "created_at": Date().ms, "answered_at": NSNull()])
            return (200, ["id": fid, "text": fresh["text"]!])
        case "PUT /api/session-start":
            let t = (body["started_at"] as? NSNumber)?.int64Value ?? 0
            if let last = sessions.compactMap({ ($0["started_at"] as? NSNumber)?.int64Value }).max(), t <= last {
                return (400, ["error": "이미 기록된 세션보다 앞선 시작점입니다"])
            }
            sessionStart = t; return (200, ["started_at": t])
        case "DELETE /api/session-start":
            sessionStart = nil; return (200, ["ok": true])
        case "POST /api/drills/next":
            if let open = drills.last(where: { $0["feedback"] is NSNull }), body["phrase_id"] == nil { return (200, open) }
            let p = phrases.first { $0["id"] as? String == body["phrase_id"] as? String } ?? phrases.filter { $0["mastered_at"] is NSNull }.randomElement()   // 무작위 출제는 습득 완료를 뺀다
            guard let p else { return (400, ["error": "표현장이 비어 있습니다"]) }
            let d: [String: Any] = ["id": nextId("d"), "phrase_id": p["id"]!, "phrase": p["phrase"]!, "meaning": p["meaning"]!,
                                    "korean": "(모의) '\(p["meaning"]!)'를 써서 한 문장을 영어로 옮겨 보자.", "created_at": Date().ms,
                                    "answer": NSNull(), "grade": NSNull(), "feedback": NSNull(), "answered_at": NSNull()]
            drills.append(d); return (200, d)
        case "POST /api/drills/free":
            let a = body["answer"] as? String ?? "", ph = body["phrase"] as? String ?? ""
            let did = body["drill_id"] as? String
            if let did, let dup = drills.first(where: { $0["id"] as? String == did }) { var r = dup; r["duplicate"] = true; return (200, r) }
            if let did, cancelledDrills.remove(did) != nil { return (409, ["error": "멈추기로 취소된 채점", "cancelled": true]) }
            let used = a.lowercased().contains(ph.lowercased().split(separator: " ").first.map(String.init) ?? "")
            let d: [String: Any] = ["id": did ?? nextId("d"), "phrase_id": body["phrase_id"] ?? NSNull(), "phrase": ph, "meaning": body["meaning"] ?? "", "korean": "", "kind": "free", "sentence_id": body["sentence_id"] ?? NSNull(),
                                    "created_at": Date().ms, "answer": a, "grade": used ? "B" : "C", "answered_at": Date().ms,
                                    "feedback": ["grade": used ? "B" : "C", "used_expression": used, "issues": [["mine": String(a.prefix(5)), "better": "(better)", "why": "어순"]], "reference": "(모의 참고) " + a, "reference_ko": "(모의) 한국어 뜻", "note": "자유 작문 좋다."] as [String: Any],
                                    "reference": "(모의 참고) " + a]
            drills.append(d); return (200, d)
        case "POST /api/drills/batch":
            let count = max(1, min(30, (body["count"] as? Int) ?? 5))
            var made = 0
            var used = Set(drills.filter { $0["feedback"] is NSNull }.compactMap { $0["phrase_id"] as? String })
            while drills.filter({ $0["feedback"] is NSNull }).count < count {
                let pool = phrases.filter { $0["mastered_at"] is NSNull }
                guard let p = pool.first(where: { !used.contains($0["id"] as! String) }) ?? pool.randomElement() else { break }
                used.insert(p["id"] as! String)
                drills.append(["id": nextId("d"), "phrase_id": p["id"]!, "phrase": p["phrase"]!, "meaning": p["meaning"]!,
                               "korean": "(모의) '\(p["meaning"]!)'를 써서 한 문장을 영어로 옮겨 보자.", "created_at": Date().ms,
                               "answer": NSNull(), "grade": NSNull(), "feedback": NSNull(), "answered_at": NSNull()])
                made += 1
                if made > 60 { break }
            }
            return (200, ["drills": drills.filter { $0["feedback"] is NSNull }, "made": made])
        case "POST /api/drills/:id/answer":
            guard let i = drills.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문제"]) }
            if cancelledDrills.remove(id) != nil { return (409, ["error": "멈추기로 취소된 채점", "cancelled": true]) }
            let a = body["answer"] as? String ?? ""
            let used = a.lowercased().contains((drills[i]["phrase"] as! String).lowercased().split(separator: " ").first.map(String.init) ?? "")
            drills[i]["answer"] = a; drills[i]["grade"] = used ? "B" : "C"; drills[i]["answered_at"] = Date().ms
            let ref = "(모의 참고 영문) " + a
            drills[i]["feedback"] = ["grade": used ? "B" : "C", "used_expression": used, "issues": [["mine": String(a.prefix(6)), "better": "(better)", "why": "관사·시제"]],
                                     "reference": ref, "reference_ko": "(모의) 참고 영문의 한국어 뜻", "note": used ? "표현은 잘 썼다." : "표현을 꼭 넣어 보자."] as [String: Any]
            drills[i]["reference"] = ref
            return (200, drills[i])
        case "POST /api/highlights/:id/explain":
            // 메모만 한 형광펜에도 "이게 뭐야?"(2026-12-09): 설명이 빈 형광펜에만. 이미 있으면 400, 없으면 404
            guard let i = highlights.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 형광펜"]) }
            if let a = highlights[i]["answer"] as? [String: Any], !((a["meaning"] as? String) ?? "").isEmpty { return (400, ["error": "이미 설명이 있습니다"]) }
            let span = highlights[i]["span"] as? String ?? ""
            let answer: [String: Any] = ["meaning": "(모의) \(span)의 뜻", "why": "문맥상 이런 뜻", "similar": "similar phrase"]
            highlights[i]["answer"] = answer   // note는 그대로
            return (200, ["answer": answer])
        case "POST /api/highlights/:id/qa":
            // 형광펜 설명에 물어보기(2026-12-08): 없는 형광펜 404, 빈 질문 400
            guard let i = highlights.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 형광펜"]) }
            let q = (body["question"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return (400, ["error": "질문을 입력하세요"]) }
            let row: [String: Any] = ["id": nextId("hq"), "question": q, "answer": "(모의) \(q)\n**\(highlights[i]["span"] ?? "")**는 이 문장에서 그 뜻이고, 비슷한 말과는 어감이 조금 다르다.", "created_at": Date().ms]
            var qa = (highlights[i]["qa"] as? [[String: Any]]) ?? []; qa.append(row); highlights[i]["qa"] = qa
            return (200, row)
        case "DELETE /api/highlights/:id/qa/:id":
            let qid = parts.last ?? ""
            guard let i = highlights.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 형광펜"]) }
            highlights[i]["qa"] = ((highlights[i]["qa"] as? [[String: Any]]) ?? []).filter { $0["id"] as? String != qid }
            return (200, ["ok": true])
        case "POST /api/drills/:id/structure":
            // 참고 문장 구조 분석(2026-12-09): 404 없는 응용, 400 안 푼 문제. 응용 id로 저장돼 두 번째부터 cached
            guard let d = drills.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 응용"]) }
            guard let fb = d["feedback"] as? [String: Any], let ref = fb["reference"] as? String, !ref.isEmpty else { return (400, ["error": "아직 채점되지 않았다"]) }
            if let saved = drillStructures[id], (body["force"] as? Bool) != true { var o = saved; o["cached"] = true; return (200, o) }
            var o = mockStructure(ref, mine: "", memo: nil); o["qa"] = []
            drillStructures[id] = o
            return (200, o)
        case "POST /api/drills/:id/qa":
            // 응용 결과에 바로 물어보기(2026-12-08): 안 푼 문제 400, 없는 응용 404
            guard let i = drills.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 응용"]) }
            guard !(drills[i]["feedback"] is NSNull), drills[i]["answer"] != nil else { return (400, ["error": "아직 채점되지 않았다"]) }
            let q = (body["question"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return (400, ["error": "질문을 입력하세요"]) }
            let row: [String: Any] = ["id": nextId("dq"), "question": q, "answer": "(모의) \(q)\n이 문장은 **자연스럽다**. 다만 의도를 드러내려면 deliberately를 앞에 둘 수 있다.", "created_at": Date().ms]
            var qa = (drills[i]["qa"] as? [[String: Any]]) ?? []; qa.append(row); drills[i]["qa"] = qa
            return (200, row)
        case "DELETE /api/drills/:id/qa/:id":
            let qid = parts.last ?? ""
            guard let i = drills.firstIndex(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 응용"]) }
            drills[i]["qa"] = ((drills[i]["qa"] as? [[String: Any]]) ?? []).filter { $0["id"] as? String != qid }
            return (200, ["ok": true])
        case "DELETE /api/drills/:id":
            drills.removeAll { $0["id"] as? String == id }; return (200, ["ok": true])
        case "DELETE /api/drills/:id/grading":
            // 서버와 같은 규칙: 자유 작문은 행 삭제, 채점 끝난 출제형은 답·등급을 비워 안 푼 문제로(removed:true), 아직이면 묘비(removed:false)
            if let i = drills.firstIndex(where: { $0["id"] as? String == id }) {
                if drills[i]["kind"] as? String == "free" { drills.remove(at: i); return (200, ["ok": true, "removed": true]) }
                if !(drills[i]["answered_at"] is NSNull) && drills[i]["answered_at"] != nil {
                    drills[i]["answer"] = NSNull(); drills[i]["grade"] = NSNull(); drills[i]["feedback"] = NSNull(); drills[i]["answered_at"] = NSNull()
                    return (200, ["ok": true, "removed": true])
                }
            }
            cancelledDrills.insert(id); return (200, ["ok": true, "removed": false])
        case "GET /api/drills":
            // ?phrase= : 그 표현으로 한 응용만(답한 것, 최신순 50개). 없으면 전체(days는 무시)
            var params: [String: String] = [:]
            for kv in query.split(separator: "&") { let p = kv.split(separator: "=", maxSplits: 1).map(String.init); if p.count == 2 { params[p[0]] = p[1].removingPercentEncoding } }
            let answered = drills.filter { !($0["feedback"] is NSNull) && $0["answer"] != nil }
            if let ph = params["phrase"]?.trimmingCharacters(in: .whitespaces), !ph.isEmpty {
                return (200, Array(answered.filter { $0["phrase"] as? String == ph }.reversed().prefix(50)) as [[String: Any]])
            }
            return (200, answered.reversed() as [[String: Any]])
        case "POST /api/sentences/:id/qa":   // 구조 상자 안 질문 (형광펜 묻기 /ask와 경로가 다르다, 2026-11-20 3ae0d47)
            guard sentences.contains(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let q = (body["question"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return (400, ["error": "질문을 입력하세요"]) }
            let row: [String: Any] = ["id": nextId("q"), "sentence_id": id, "question": q, "answer": "(모의) \(q)\n이 문장에서는 **주어 뒤 동사구**가 핵심이고, 마지막 전치사구는 때를 나타낸다.", "created_at": Date().ms, "marks": ["마지막 전치사구는"]]   // 화면 확인용 밑줄 하나
            sentenceQA.append(row)
            return (200, row)
        case "POST /api/sentences/:id/ask":
            guard let sent = sentences.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let span = body["span"] as? String ?? ""
            let h: [String: Any] = ["id": nextId("h"), "sentence_id": id, "article_id": sent["article_id"]!, "start_word": body["start_word"] ?? 0, "end_word": body["end_word"] ?? 0, "span": span,
                                    "answer": ["meaning": "(모의) \(span)의 뜻", "why": "문맥상 이런 뜻", "similar": "similar phrase"], "created_at": Date().ms]
            highlights.append(h)
            let a = articles.first { $0["id"] as? String == sent["article_id"] as? String }
            let p: [String: Any] = ["id": nextId("p"), "phrase": span, "meaning": "(모의) \(span)의 뜻", "sentence_id": id, "article_id": sent["article_id"]!, "created_at": Date().ms, "sentence_text": sent["text"]!, "article_title": a?["title"] ?? ""]
            phrases.append(p)
            var out = h; out["phrase"] = p
            return (200, out)
        case "GET /api/related":
            var params: [String: String] = [:]
            for kv in query.split(separator: "&") { let p = kv.split(separator: "=", maxSplits: 1).map(String.init); if p.count == 2 { params[p[0]] = p[1].removingPercentEncoding } }
            let exS = params["exclude_sentence"], ex = params["exclude"], q = (params["q"] ?? "").lowercased()
            let want = Cache.roots(params["span"] ?? "")
            var out: [([String: Any], Int)] = []
            for h in highlights where h["sentence_id"] as? String != exS && h["id"] as? String != ex {
                let a = articles.first { $0["id"] as? String == h["article_id"] as? String }
                let note = (h["note"] as? String) ?? ((h["answer"] as? [String: Any])?["meaning"] as? String) ?? ""
                let r: [String: Any] = ["kind": "highlight", "id": h["id"]!, "text": h["span"]!, "note": note, "sentence_id": h["sentence_id"]!, "article_id": h["article_id"]!, "title": a?["title"] ?? "", "created_at": h["created_at"]!]
                if !q.isEmpty { if (h["span"] as! String).lowercased().contains(q) || note.lowercased().contains(q) { out.append((r, 1)) } }
                else { let n = Cache.overlap(want, Cache.roots(h["span"] as! String)); if n > 0 { out.append((r, n)) } }
            }
            for p in phrases where p["sentence_id"] as? String != exS && p["id"] as? String != ex {
                let r: [String: Any] = ["kind": "phrase", "id": p["id"]!, "text": p["phrase"]!, "note": p["meaning"]!, "sentence_id": p["sentence_id"]!, "article_id": p["article_id"]!, "title": p["article_title"] ?? "", "created_at": p["created_at"]!]
                if !q.isEmpty { if (p["phrase"] as! String).lowercased().contains(q) || (p["meaning"] as! String).lowercased().contains(q) { out.append((r, 1)) } }
                else { let n = Cache.overlap(want, Cache.roots(p["phrase"] as! String)); if n > 0 { out.append((r, n)) } }
            }
            return (200, out.sorted { $0.1 > $1.1 }.map { $0.0 })
        case "POST /api/highlights/:id/links", "POST /api/phrases/:id/links":
            let from = route.hasPrefix("POST /api/phrases") ? "phrase" : "highlight"
            let kind = body["to_kind"] as? String ?? "", to = body["to_id"] as? String ?? ""
            if kind == from, to == id { return (400, ["error": "자기 자신"]) }
            let exists = kind == "highlight" ? highlights.contains { $0["id"] as? String == to } : phrases.contains { $0["id"] as? String == to }
            guard exists else { return (400, ["error": "없는 대상"]) }
            if let e = links.first(where: { fromKind($0) == from && $0["from_highlight"] as? String == id && $0["to_kind"] as? String == kind && $0["to_id"] as? String == to }) { return (200, decorateLink(e)) }
            let l: [String: Any] = ["id": nextId("l"), "from_kind": from, "from_highlight": id, "to_kind": kind, "to_id": to, "created_at": Date().ms]
            links.append(l); return (200, decorateLink(l))
        case "DELETE /api/links/:id":
            links.removeAll { $0["id"] as? String == id }; return (200, ["ok": true])
        case "POST /api/sentences/:id/memo":
            guard let sent = sentences.first(where: { $0["id"] as? String == id }) else { return (404, ["error": "없는 문장"]) }
            let span = body["span"] as? String ?? "", note = body["note"] as? String ?? ""
            let h: [String: Any] = ["id": nextId("h"), "sentence_id": id, "article_id": sent["article_id"]!, "start_word": body["start_word"] ?? 0, "end_word": body["end_word"] ?? 0, "span": span,
                                    "answer": ["meaning": "", "why": "", "similar": ""], "note": note, "created_at": Date().ms]
            highlights.append(h)
            let a = articles.first { $0["id"] as? String == sent["article_id"] as? String }
            let p: [String: Any] = ["id": nextId("p"), "phrase": span, "meaning": note, "sentence_id": id, "article_id": sent["article_id"]!, "created_at": Date().ms, "sentence_text": sent["text"]!, "article_title": a?["title"] ?? ""]
            phrases.append(p)
            var made: [[String: Any]] = []
            for t in (body["links"] as? [[String: Any]]) ?? [] {
                let l: [String: Any] = ["id": nextId("l"), "from_highlight": h["id"]!, "to_kind": t["to_kind"] ?? "", "to_id": t["to_id"] ?? "", "created_at": Date().ms]
                links.append(l); made.append(decorateLink(l))
            }
            var out = h; out["phrase"] = p; out["links"] = made; out["backlinks"] = []
            return (200, out)
        case "PATCH /api/highlights/:id":
            if let i = highlights.firstIndex(where: { $0["id"] as? String == id }) { highlights[i]["note"] = (body["note"] as? String ?? "").isEmpty ? NSNull() : body["note"]! }
            return (200, ["ok": true, "note": body["note"] ?? ""])
        case "DELETE /api/highlights/:id":
            highlights.removeAll { $0["id"] as? String == id }; return (200, ["ok": true])
        case "GET /api/bookmark":
            guard let b = bookmark, let s = sentences.first(where: { $0["id"] as? String == b["sentence_id"] as? String }) else { return (200, NSNull()) }
            let a = articles.first { $0["id"] as? String == b["article_id"] as? String }
            var o = b; o["article_title"] = a?["title"] ?? ""; o["sentence_idx"] = s["idx"]!; o["sentence_text"] = s["text"]!
            let aid = b["article_id"] as? String ?? ""
            o["current_round"] = max(reviews.filter { $0["article_id"] as? String == aid }.count + (passes[aid] != nil ? 1 : 0), 1)
            return (200, o)
        case "PUT /api/bookmark":
            bookmark = ["article_id": body["article_id"] ?? "", "sentence_id": body["sentence_id"] ?? "", "round": body["round"] ?? NSNull(), "created_at": Date().ms]
            return (200, ["ok": true])
        case "DELETE /api/bookmark":
            bookmark = nil; return (200, ["ok": true])
        case "GET /api/export":
            let since = Int64(query.split(separator: "=").dropFirst().joined()) ?? 0
            var attempts: [[String: Any]] = []
            for s in sentences {
                let all = ((s["history"] as? [[String: Any]]) ?? []) + [s["attempt"] as? [String: Any]].compactMap { $0 }
                for at in all where (at["created_at"] as! Int64) > since {
                    attempts.append(["id": "\(s["id"]!)-\(at["created_at"]!)", "sentence_id": s["id"]!, "article_id": s["article_id"]!, "translation": at["translation"]!, "grade": at["grade"]!, "feedback": at["feedback"]!, "created_at": at["created_at"]!])
                }
            }
            let revs = reviews.filter { ($0["created_at"] as! Int64) > since }.map { r -> [String: Any] in
                ["id": r["id"]!, "article_id": r["article_id"]!, "score": r["score"]!, "created_at": r["created_at"]!, "review": ["summary": r["summary"]!, "patterns": r["patterns"]!, "praise": r["praise"]!, "compare": r["compare"] ?? NSNull()]]
            }
            return (200, ["exported_at": Date().ms, "since": since,
                          "articles": articles.map { a in var o = a; o["sentence_count"] = sents(of: a["id"] as! String).count; o["done_count"] = 0; return o },
                          "sentences": sentences.map { ["id": $0["id"]!, "article_id": $0["article_id"]!, "idx": $0["idx"]!, "paragraph": $0["paragraph"]!, "text": $0["text"]!] },
                          "attempts": attempts,
                          "phrases": phrases.filter { ($0["created_at"] as! Int64) > since },
                          "reviews": revs,
                          "quiz_results": quizResults.filter { ($0["created_at"] as! Int64) > since }.map { ["id": $0["id"]!, "key": $0["key"]!, "sentence_id": "", "source": $0["source"]!, "correct": ($0["correct"] as! Bool) ? 1 : 0, "created_at": $0["created_at"]!] },
                          "sessions": sessions.filter { ($0["created_at"] as! Int64) > since },
                          "highlights": highlights.filter { ($0["created_at"] as! Int64) > since },
                          "bookmark": bookmark ?? NSNull(),
                          "drills": drills.filter { !($0["feedback"] is NSNull) && (($0["answered_at"] as? Int64) ?? 0) > since }])
        case "POST /api/logs":
            let n = (body["entries"] as? [Any])?.count ?? 0
            return (200, ["ok": true, "saved": n])
        default:
            return (404, ["error": "not found: \(method) \(path)"])
        }
    }
}
#endif

/// 단어를 넷으로 끊어 역할을 붙인 모의 구조 분석 (화면 확인용). 기사 문장·응용 참고 문장 공용
func mockStructure(_ text: String, mine: String, memo: Any?) -> [String: Any] {
    // 단어를 넷으로 끊어 역할을 붙인 모의 분석 (화면 확인용)
    let words = text.split(separator: " ").map(String.init)
    let n = max(1, words.count / 5)   // 넷으로 끊되 마지막 덩어리가 길게(6단어 이상이면 "한 번 더 분석"을 누를 수 있다, 2026-12-10)
    // 13단어 이상이면 두 번째 덩어리를 길게(2·6·2·나머지): 가운데 줄 아래에 칸이 끼고 뒤 줄이 밀리는지·화살표가 칸을 피하는지 확인용
    let b: [Int] = words.count >= 13 ? [2, 8, 10] : [n, 2 * n, 3 * n]
    let cuts = [Array(words[0..<min(b[0], words.count)]), Array(words[min(b[0], words.count)..<min(b[1], words.count)]), Array(words[min(b[1], words.count)..<min(b[2], words.count)]), Array(words[min(b[2], words.count)...])]
    let roles = ["주어", "동사", "목적어", "전치사구(시간)"]
    let notes = ["문장의 주체", "주어의 동작 — 과거형", "동사가 받는 대상", "앞 전체를 꾸미는 때 표시 — 한국어에서는 맨 앞으로"]
    let chunks: [[String: Any]] = cuts.enumerated().filter { !$0.element.isEmpty }.map { ["text": $0.element.joined(separator: " "), "role": roles[$0.offset], "note": notes[$0.offset]] }
    let o: [String: Any] = [
        "skeleton": "주어(\(cuts[0].joined(separator: " "))) + 동사(\(cuts[1].joined(separator: " "))) + 목적어 — 뒤에 때를 나타내는 전치사구",
        "chunks": chunks,
        // 꾸밈 관계 화살표 확인용 (2026-11-23): 같은 줄 / 아랫줄→윗줄 / 윗줄→아랫줄 하나씩 (덩어리가 넷일 때)
        "links": chunks.count >= 4 ? [["from": 3, "to": 2, "label": "시간"], ["from": 2, "to": 1, "label": "꾸밈"], ["from": 0, "to": 3, "label": "동격"],
                                      ["from": 3, "to": 0, "label": "부연", "from_group": 1, "to_group": 0]] : [],   // 묶음(술어부) → 묶음(주어부)
        // 묶음 괄호 확인용: 안쪽 둘(0층) + 전체를 품는 하나(1층)
        "groups": chunks.count >= 4 ? [["from": 0, "to": 1, "label": "주어부"], ["from": 2, "to": 3, "label": "술어부"], ["from": 0, "to": 3, "label": "문장 전체"]] : [],
        "memo": memo ?? NSNull(),   // 다시 분석해도 메모는 남는다
        "reading": "주어와 동사를 먼저 잡고, 뒤의 전치사구는 때를 나타내므로 한국어에서는 맨 앞으로 옮겨 읽는다. 목적어는 동사 바로 뒤에 붙여 읽으면 된다.",
        "pitfalls": ["전치사구를 목적어에 걸어 읽기 쉽다", "과거형 동사를 현재로 옮기기 쉽다"],
        "mine": mine,
        "created_at": Date().ms, "cached": false,
    ]
    return o
}
