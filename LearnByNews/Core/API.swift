import Foundation
import UIKit

/// 채점·총평 요청 중 홈으로 나가거나 화면이 꺼져도 iOS가 바로 앱을 정지시키지 않게 시간을 청한다(약 30초, goni 2026-11-18 "채점 중에 백그라운드로 가면 실패").
/// 요청이 끝나면 돌려준다. 시간이 다 되면 iOS가 만료 핸들러로 알려 주고, 그때 끊긴 요청은 네트워크 오류 → 큐 경로로 간다
@MainActor
final class BackgroundGuard {
    private var id: UIBackgroundTaskIdentifier = .invalid
    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }
    func end() { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
}

enum APIError: LocalizedError {
    case unauthorized
    case server(String)
    case network(String)
    /// 서버는 2xx를 줬는데 앱이 응답을 해석 못 함(앱 쪽 계약 불일치). 서버 거절(.server)과 다르게 다뤄야 한다 —
    /// 11/15 PUT session-start `{started_at}`를 `{ok}`로 기대해 실패했고, 그걸 거절로 보고 시작점을 지웠다(2026-11-18 분리)
    case decode(String)
    /// 서버 422 {code: "too_long"}: Claude 답이 출력 한도에서 끊겼다(채점·구조 분석). 문장을 나누라고 권한다 (2026-12-10, 웹 e254070). 다른 엔진·짧은 분석으로 넘어가지 않는다
    case tooLong(String)

    /// 네트워크(오프라인) 때문인가. 서버가 돌려준 오류(4xx/5xx)는 아니다
    var isNetwork: Bool { if case .network = self { return true }; return false }
    var isTooLong: Bool { if case .tooLong = self { return true }; return false }
    /// too_long 오류 줄 문구: 서버 메시지 + "문장을 나눠서 다시 해 보세요."
    static func splitHint(_ m: String) -> String { "\(m)\(m.hasSuffix(".") ? "" : ".") 문장을 나눠서 다시 해 보세요." }

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "비밀번호가 필요합니다"
        case .server(let m): return m
        case .network(let m): return m
        case .decode(let m): return m
        case .tooLong(let m): return m
        }
    }
}

extension Notification.Name { static let lbnUnauthorized = Notification.Name("lbn.unauthorized") }

/// 웹 api.ts와 같은 호출. 모든 요청에 Bearer 비밀번호.
final class API {
    static let shared = API()
    static let base = URL(string: "https://learn-by-news.goni-said-that.workers.dev")!
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120  // 채점·총평은 수 초~수십 초 (세션 총평은 10~20초)
        c.waitsForConnectivity = false
        #if DEBUG
        if MockServer.enabled { c.protocolClasses = [MockServer.self] }
        #endif
        return URLSession(configuration: c)
    }()

    struct Empty: Encodable {}

    /// 이번 실행 동안의 비밀번호. 로그인 때 넣고, 시작 때 Keychain에서 읽는다. Keychain 저장이 실패해도 세션은 동작한다
    static var token: String? = Keychain.get()

    /// 모든 요청의 Authorization 값. 헤더는 ASCII만 실리므로 비밀번호(한글 가능)를 percent-encoding한다.
    /// 서버가 decodeURIComponent 해서 비교한다. Keychain에는 원문 그대로 둔다.
    static func authHeader() -> String {
        let raw = token ?? Keychain.get() ?? ""
        return "Bearer " + (raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }

    func send<T: Decodable>(_ method: String, _ path: String, body: (any Encodable)? = nil) async throws -> T {
        var req = URLRequest(url: URL(string: Self.base.absoluteString + path)!)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.authHeader(), forHTTPHeaderField: "Authorization")
        // 읽기(GET)는 DB 조회만이라 20초면 충분하다. 연결은 있어도 인터넷이 안 되는 상태에서 120초를 기다리면 화면이 빈 채로 멈춘다 → 빨리 네트워크 오류로 끝내 캐시로 넘어간다(2026-11-15)
        if method == "GET" { req.timeoutInterval = 20 }
        if let body { req.httpBody = try JSONEncoder.api.encode(body) }
        let t0 = Date()
        let data: Data, http: HTTPURLResponse
        // 쓰기 요청(채점·총평·큐 전송)은 백그라운드 보호. 읽기(GET)는 짧고 다시 읽으면 되니 제외
        let bg: BackgroundGuard? = method == "GET" ? nil : await MainActor.run { BackgroundGuard("\(method) \(path)") }
        defer { if let bg { Task { @MainActor in bg.end() } } }
        do {
            let (d, r) = try await session.data(for: req)
            data = d; http = r as! HTTPURLResponse
        } catch {
            AppLog.shared.error("api", "\(method) \(path) 네트워크 실패", ["error": error.localizedDescription])
            throw APIError.network(error.localizedDescription)
        }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        if http.statusCode == 401 {
            AppLog.shared.warn("api", "\(method) \(path) 401", ["tokenChars": "\((Self.token ?? Keychain.get() ?? "").count)"])
            Self.token = nil
            Keychain.delete()
            await MainActor.run { NotificationCenter.default.post(name: .lbnUnauthorized, object: nil) }
            throw APIError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            var msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            var code: String?
            if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { if let e = j["error"] as? String { msg = e }; code = j["code"] as? String }
            if msg.isEmpty { msg = "HTTP \(http.statusCode)" }
            AppLog.shared.error("api", "\(method) \(path) \(http.statusCode)", ["error": msg, "ms": "\(ms)", "code": code ?? ""])
            if http.statusCode == 422, code == "too_long" { throw APIError.tooLong(msg) }
            throw APIError.server(msg)
        }
        AppLog.shared.debug("api", "\(method) \(path) \(http.statusCode)", ["ms": "\(ms)"])
        do { return try JSONDecoder.api.decode(T.self, from: data) }
        catch {
            // DecodingError 상세(keyNotFound/typeMismatch + codingPath)를 그대로 남긴다 — 어느 키가 안 맞는지 바로 보이게
            AppLog.shared.error("api", "\(method) \(path) 응답 해석 실패", ["error": "\(error)", "body": String(decoding: data.prefix(300), as: UTF8.self)])
            throw APIError.decode("응답을 읽을 수 없습니다: \(error.localizedDescription)")
        }
    }

    struct OK: Decodable { var ok: Bool }

    // MARK: auth
    func checkAuth() async throws { let _: OK = try await send("GET", "/api/auth") }

    // MARK: articles
    func articles() async throws -> [ArticleSummary] { try await send("GET", "/api/articles") }
    func article(_ id: String) async throws -> ArticleDetail { try await send("GET", "/api/articles/\(id)") }
    struct CreateArticle: Encodable { var title: String; var source: String; var sentences: [SentenceBody] }
    struct SentenceBody: Encodable { var paragraph: Int; var text: String }
    struct Created: Decodable { var id: String }
    func createArticle(title: String, sentences: [SplitSentence], source: String) async throws -> String {
        let r: Created = try await send("POST", "/api/articles", body: CreateArticle(title: title, source: source, sentences: sentences.map { .init(paragraph: $0.paragraph, text: $0.text) }))
        return r.id
    }
    struct SourceBody: Encodable { var source: String }
    func setSource(_ id: String, _ source: String) async throws { let _: OK = try await send("PATCH", "/api/articles/\(id)", body: SourceBody(source: source)) }
    func deleteArticle(_ id: String) async throws { let _: OK = try await send("DELETE", "/api/articles/\(id)") }
    struct ReviewBody: Encodable { var score: Int? }
    func review(_ id: String, score: Int?) async throws -> Review { try await send("POST", "/api/articles/\(id)/review", body: ReviewBody(score: score)) }

    // MARK: sentences
    struct TranslationBody: Encodable { var translation: String; var attemptId: String; var writtenAt: Int64? }
    struct SkipBody: Encodable { var skip = true; var attemptId: String; var writtenAt: Int64? }
    /// attemptId는 클라이언트 UUID. 멈추기(DELETE /api/attempts/:id)에 쓴다.
    /// writtenAt: 오프라인에서 쓴 시각(ms). 큐 재생 때 보내면 서버가 created_at으로 쓴다(미래·30일 초과는 무시)
    func attempt(_ sentenceId: String, translation: String, attemptId: String, writtenAt: Int64? = nil) async throws -> AttemptResult {
        try await send("POST", "/api/sentences/\(sentenceId)/attempts", body: translation.isEmpty ? SkipBody(attemptId: attemptId, writtenAt: writtenAt) as any Encodable : TranslationBody(translation: translation, attemptId: attemptId, writtenAt: writtenAt))
    }
    struct Cancelled: Decodable { var ok: Bool; var removed: Bool? }
    /// 멈추기: 채점이 끝났으면 삭제, 아직이면 결과 도착 시 버린다
    func cancelAttempt(_ attemptId: String) async throws -> Cancelled { try await send("DELETE", "/api/attempts/\(attemptId)") }
    struct MergeBody: Encodable { var dir: String }
    struct Merged: Decodable { var ok: Bool; var kept: String; var text: String }
    struct SplitBody: Encodable { var at: Int }
    struct SplitResult: Decodable { var ok: Bool; var kept: String; var added: String; var text: String; var addedText: String }
    /// 문장 둘로 나누기(2026-11-30, 합치기의 반대): at = 뒤 문장이 시작하는 단어 번호(trim 뒤 공백으로 끊은 0부터). 1 ≤ at < 단어 수 아니면 400. 앞 문장이 id·채점을 그대로, 뒤는 시도 없는 새 문장
    func split(_ sentenceId: String, at: Int) async throws -> SplitResult { try await send("POST", "/api/sentences/\(sentenceId)/split", body: SplitBody(at: at)) }
    func merge(_ sentenceId: String, dir: String) async throws -> Merged { try await send("POST", "/api/sentences/\(sentenceId)/merge", body: MergeBody(dir: dir)) }
    struct Trashed: Decodable { var ok: Bool; var trashId: String? }
    /// 문장·채점·표현·형광펜을 서버 휴지통에 담고 지운다. trash_id로 되살릴 수 있다
    func deleteSentence(_ id: String) async throws -> String? { let r: Trashed = try await send("DELETE", "/api/sentences/\(id)"); return r.trashId }
    struct Restored: Decodable { var ok: Bool; var sentenceId: String? }
    func restoreTrash(_ trashId: String) async throws -> String? { let r: Restored = try await send("POST", "/api/trash/\(trashId)/restore"); return r.sentenceId }

    // MARK: phrases
    func phrases(q: String = "") async throws -> [Phrase] {
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?.replacingOccurrences(of: "&", with: "%26") ?? ""
        return try await send("GET", "/api/phrases?q=\(enc)")
    }
    struct PhraseBody: Encodable { var phrase: String; var meaning: String; var sentenceId: String; var articleId: String }
    func savePhrase(_ e: Expression, sentenceId: String, articleId: String) async throws -> Phrase {
        try await send("POST", "/api/phrases", body: PhraseBody(phrase: e.phrase, meaning: e.meaning, sentenceId: sentenceId, articleId: articleId))
    }
    func deletePhrase(_ id: String) async throws { let _: OK = try await send("DELETE", "/api/phrases/\(id)") }
    /// 첨삭 설명 속 패턴을 표현장에(2026-12-10): 뜻이 설명에 바로 없을 때. 서버가 Claude에게 한 줄 뜻을 받아 붙여 Phrase를 돌려준다(같은 문장·같은 표현이 있으면 그것, 비었거나 120자 초과 400, 상한 429)
    struct PatternBody: Encodable { var phrase: String; var source: String; var meaning: String; var why: String }
    func sentencePattern(_ sentenceId: String, body: PatternBody) async throws -> Phrase { try await send("POST", "/api/sentences/\(sentenceId)/pattern", body: body) }
    /// 표현장 시험 카드: 습득 완료 아닌 표현 전부 + 기록(last_correct·tries·wrong)
    func phraseTest() async throws -> [PhraseTestItem] { try await send("GET", "/api/phrases/test") }
    struct StructureBody: Encodable { var force: Bool }
    /// 문장 구조 분석(2026-11-20): 저장본이 있으면 즉시(cached true), 없거나 force면 Claude 5~10초(하루 상한에 셈). 404 없는 문장, 429 상한
    func structure(_ sentenceId: String, force: Bool) async throws -> Structure { try await send("POST", "/api/sentences/\(sentenceId)/structure", body: StructureBody(force: force)) }
    /// 구조 분석 모아보기(2026-11-20): 분석한 문장 전부, 최근 분석 순(최대 1000). 본문은 structure(저장본)
    /// 참고 문장 구조 분석(2026-12-09): 채점된 응용의 feedback.reference를 기사 문장과 같은 모양으로. 응용 id로 저장돼 두 번째부터 cached. 404 없는 응용, 400 안 푼 문제
    func drillStructure(_ id: String, force: Bool) async throws -> Structure { try await send("POST", "/api/drills/\(id)/structure", body: StructureBody(force: force)) }
    /// 덩어리 한 번 더 분석(2026-12-10): {chunk, force?} → {subs 전체, cached}. 404 분석 없음, 400 번호 틀림·짧음, 422 too_long
    struct SubBody: Encodable { var chunk: Int; var force: Bool }
    struct SubResult: Decodable { var subs: [Structure.Sub]; var cached: Bool? }
    func subStructure(_ sentenceId: String, chunk: Int, force: Bool) async throws -> SubResult { try await send("POST", "/api/sentences/\(sentenceId)/structure/sub", body: SubBody(chunk: chunk, force: force)) }
    func drillSubStructure(_ id: String, chunk: Int, force: Bool) async throws -> SubResult { try await send("POST", "/api/drills/\(id)/structure/sub", body: SubBody(chunk: chunk, force: force)) }
    func structures() async throws -> [StructureItem] { try await send("GET", "/api/structures") }
    struct QuestionBody: Encodable { var question: String }
    /// 구조 상자 안 질문(2026-11-20): 서버가 문장·분석·최신 번역·첨삭·이전 문답을 맥락으로 Claude 5~10초(하루 상한에 셈). 400 빈 질문, 404, 429
    func askSentence(_ sentenceId: String, question: String) async throws -> SentenceQA { try await send("POST", "/api/sentences/\(sentenceId)/qa", body: QuestionBody(question: question)) }
    struct OneLineMemoBody: Encodable { var memo: String }
    struct MemoResult: Decodable { var ok: Bool; var memo: String? }
    /// 구조 분석 내 메모(2026-11-24): 서버가 trim + 1000자, 빈 문자열이면 null로 지움. 분석이 없으면 404
    func setStructureMemo(_ sentenceId: String, memo: String) async throws -> String? { let r: MemoResult = try await send("PUT", "/api/sentences/\(sentenceId)/structure/memo", body: OneLineMemoBody(memo: memo)); return r.memo }
    /// 공부 기록 내 메모(2026-11-24): 같은 규칙, 없는 기록이면 404
    func setSessionMemo(_ id: String, memo: String) async throws -> String? { let r: MemoResult = try await send("PUT", "/api/sessions/\(id)/memo", body: OneLineMemoBody(memo: memo)); return r.memo }
    struct MarksBody: Encodable { var marks: [String] }
    struct Marked: Decodable { var ok: Bool; var marks: [String] }
    /// 답에 밑줄(2026-11-20): 고른 글자 목록을 통째로(최대 50). 404 없는 문답
    func setQAMarks(_ sentenceId: String, qid: String, marks: [String]) async throws -> [String] { let r: Marked = try await send("PUT", "/api/sentences/\(sentenceId)/qa/\(qid)/marks", body: MarksBody(marks: marks)); return r.marks }
    func deleteSentenceQA(_ sentenceId: String, qid: String) async throws { let _: OK = try await send("DELETE", "/api/sentences/\(sentenceId)/qa/\(qid)") }
    struct PhraseNoteBody: Encodable { var note: String }
    struct PhraseNoted: Decodable { var ok: Bool; var id: String; var note: String? }
    /// 표현 내 메모 (빈 문자열 → null)
    func setPhraseNote(_ id: String, note: String) async throws -> PhraseNoted { try await send("PUT", "/api/phrases/\(id)/note", body: PhraseNoteBody(note: note)) }
    struct WeightBody: Encodable { var weight: Int }
    struct Weighted: Decodable { var ok: Bool; var id: String; var weight: Int }
    /// 중요도 별 0~3 (범위 밖은 서버가 잘라 저장). 응용 출제에서 별 하나당 이틀 먼저 돌아온다
    func setWeight(_ id: String, weight: Int) async throws -> Weighted { try await send("PUT", "/api/phrases/\(id)/weight", body: WeightBody(weight: weight)) }
    struct MasteredBody: Encodable { var on: Bool }
    struct Mastered: Decodable { var ok: Bool; var id: String; var masteredAt: Int64? }
    /// 습득 완료 도장: 지우지 않고 mastered_at만 찍는다/뗀다. 찍힌 표현은 서버가 응용 무작위 출제·batch·시험지에서 뺀다
    func setMastered(_ id: String, on: Bool) async throws -> Mastered { try await send("PUT", "/api/phrases/\(id)/mastered", body: MasteredBody(on: on)) }

    // MARK: 표현 암기 (설계 2장, 전부 온라인 전용)
    /// 느낌·용법: 저장된 것이 있으면 바로, 처음이면 Claude가 쓰느라 몇 초
    func explainPhrase(_ id: String) async throws -> PhraseExplain { try await send("POST", "/api/phrases/\(id)/explain") }
    struct MemoBox: Decodable { var memo: Memo? }
    /// 열려 있는 암기장(없으면 nil)
    func currentMemo() async throws -> Memo? { let r: MemoBox = try await send("GET", "/api/phrases/memo"); return r.memo }
    func startMemo() async throws -> Memo { try await send("POST", "/api/phrases/memo/start") }
    struct MemoSeenBody: Encodable { var phraseId: String }
    func memoSeen(_ id: String, phraseId: String) async throws { let _: OK = try await send("PUT", "/api/phrases/memo/\(id)/seen", body: MemoSeenBody(phraseId: phraseId)) }
    struct MemoResultBody: Encodable { var phraseId: String; var recall: Bool; var drillId: String? }
    /// 끝 시험 결과: 통과 여부는 서버가 drillId의 채점에서 읽는다. 다시 보내면 덮어쓴다
    func memoResult(_ id: String, phraseId: String, recall: Bool, drillId: String? = nil) async throws -> MemoVerdict { try await send("PUT", "/api/phrases/memo/\(id)/result", body: MemoResultBody(phraseId: phraseId, recall: recall, drillId: drillId)) }
    func finishMemo(_ id: String) async throws -> Memo { try await send("POST", "/api/phrases/memo/\(id)/finish") }

    // MARK: quiz
    func quiz() async throws -> [QuizItem] { try await send("GET", "/api/quiz") }
    struct QuizResultBody: Codable { var key: String; var sentenceId: String; var source: String; var correct: Bool }
    func answerQuiz(_ it: QuizItem, correct: Bool) async throws {
        let _: OK = try await send("POST", "/api/quiz/results", body: QuizResultBody(key: it.key, sentenceId: it.sentenceId, source: it.source, correct: correct))
    }

    // MARK: sessions
    func sessions() async throws -> [StudySession] { try await send("GET", "/api/sessions") }
    struct SessionBody: Encodable { var startedAt: Int64 }
    func closeSession(startedAt: Int64) async throws -> StudySession { try await send("POST", "/api/sessions", body: SessionBody(startedAt: startedAt)) }
    func deleteSession(_ id: String) async throws { let _: OK = try await send("DELETE", "/api/sessions/\(id)") }
    struct SessionReviewResult: Decodable { var review: SessionReview? }
    /// 총평이 없는 세션에 다시 시도
    func sessionReview(_ id: String) async throws -> SessionReview? { let r: SessionReviewResult = try await send("POST", "/api/sessions/\(id)/review"); return r.review }

    // MARK: log
    func activityLog(days: Int) async throws -> ActivityLog { try await send("GET", "/api/log?days=\(days)") }

    /// "잘못 눌렀다"(void:true, 그 문장의 가장 최근 시도만, 아니면 400) / 되살리기(void:false). 응답 {ok, id, void}
    struct VoidBody: Encodable { var void: Bool }
    func voidAttempt(_ attemptId: String, void: Bool) async throws { let _: OK = try await send("PUT", "/api/attempts/\(attemptId)/void", body: VoidBody(void: void)) }

    // MARK: 기기 상태 → 서버 (다시 쓰기 진행, 공부 시작점). 서버가 진실, 로컬은 캐시
    func pass(_ articleId: String) async throws -> PassState? { let r: PassState? = try await send("GET", "/api/articles/\(articleId)/pass"); return r }
    struct PassBody: Codable { var done: [String] }
    /// 서버는 done이 그 기사의 모든 문장을 덮으면 저장하지 않고 행을 지우고 finished:true (2026-11-23)
    struct PassPutResult: Decodable { var ok: Bool; var finished: Bool? }
    func putPass(_ articleId: String, done: [String]) async throws -> PassPutResult { try await send("PUT", "/api/articles/\(articleId)/pass", body: PassBody(done: done)) }
    func deletePass(_ articleId: String) async throws { let _: OK = try await send("DELETE", "/api/articles/\(articleId)/pass") }
    func sessionStart() async throws -> SessionStartState? { let r: SessionStartState? = try await send("GET", "/api/session-start"); return r }
    /// 응답은 `{started_at}` (서버는 처음부터 이 형식. 앱·모의 서버가 `{ok}`로 잘못 맞춰져 있어 디코드 실패가 났고, c012d1c부터 그 실패를 거절로 오인해 시작점을 지웠다, 2026-11-15 수정)
    func putSessionStart(_ startedAt: Int64) async throws { let _: SessionStartState = try await send("PUT", "/api/session-start", body: SessionStartState(startedAt: startedAt)) }
    func deleteSessionStart() async throws { let _: OK = try await send("DELETE", "/api/session-start") }
    /// 쉬는 시간 설정(2026-12-04): GET → {session_gap_min}, PUT {session_gap_min}(5~600 정수 아니면 400)
    func settings() async throws -> AppSettings { try await send("GET", "/api/settings") }
    /// 보낸 필드만 바뀐다(2026-12-23): 쉬는 시간만, 또는 다시 쓰기 간격(1~30일)만
    func putSettings(_ s: AppSettings) async throws -> AppSettings { try await send("PUT", "/api/settings", body: s) }

    // MARK: 약점: 이어지는 총평 + 다시 쓰기 (설계 16장, 2026-12-23). 전부 온라인에서만(Claude 호출·서버 상태)
    struct CarryBody: Encodable { var pinned: Bool }
    struct CarryResult: Decodable { var ok: Bool?; var pinned: Bool? }
    /// 그 총평의 "들고 갈 한 줄"을 다음 공책 첫 장에 붙일지. 들고 갈 한 줄이 없는 총평이면 404
    func pinCarry(_ reviewId: String, pinned: Bool) async throws { let _: CarryResult = try await send("PUT", "/api/reviews/\(reviewId)/carry", body: CarryBody(pinned: pinned)) }
    /// 다시 쓰기 목록. kind가 nil이면 서버가 고른다(들고 있는 한 줄의 갈래 → 차례가 가장 많은 갈래)
    func rewrites(kind: WeakKind?) async throws -> RewriteList { try await send("GET", "/api/rewrites" + (kind.map { "?kind=\($0.rawValue)" } ?? "")) }
    struct RewriteBody: Encodable { var sentenceId: String; var kind: WeakKind; var translation: String; var freshId: String? }
    /// 그 갈래 하나만 채점(Claude 호출 1). fresh_id가 있으면 새 문장에 대한 답
    func answerRewrite(sentenceId: String, kind: WeakKind, translation: String, freshId: String?) async throws -> RewriteAnswer {
        try await send("POST", "/api/rewrites", body: RewriteBody(sentenceId: sentenceId, kind: kind, translation: translation, freshId: freshId))
    }
    struct FreshBody: Encodable { var sentenceId: String; var kind: WeakKind }
    /// 같은 함정이 든 새 문장(Claude 호출 1, 안 푼 것이 있으면 그것). 두 번 잡은 문장이 아니면 400
    func freshRewrite(sentenceId: String, kind: WeakKind) async throws -> RewriteFresh { try await send("POST", "/api/rewrites/fresh", body: FreshBody(sentenceId: sentenceId, kind: kind)) }

    // MARK: 응용
    struct DrillNextBody: Encodable { var phraseId: String? }
    func nextDrill(phraseId: String? = nil) async throws -> Drill { try await send("POST", "/api/drills/next", body: DrillNextBody(phraseId: phraseId)) }
    struct DrillAnswerBody: Encodable { var answer: String; var answeredAt: Int64? }
    /// answeredAt: 오프라인에서 쓴 시각(ms). 큐 재생 때 보낸다
    func answerDrill(_ id: String, answer: String, answeredAt: Int64? = nil) async throws -> Drill { try await send("POST", "/api/drills/\(id)/answer", body: DrillAnswerBody(answer: answer, answeredAt: answeredAt)) }
    func deleteDrill(_ id: String) async throws { let _: OK = try await send("DELETE", "/api/drills/\(id)") }
    /// 응용 결과에 바로 물어보기(2026-12-08): Claude 호출 1(하루 상한). 안 푼 문제 400, 없는 응용 404, 상한 429
    /// 형광펜 설명에 물어보기(2026-12-08): 맥락(구절·설명·메모·문장·번역·이전 문답)은 서버가 모은다. 빈 질문 400, 없는 형광펜 404, 상한 429
    /// 메모만 한 형광펜에도 "이게 뭐야?"(2026-12-09): 설명이 빈 형광펜에만. 이미 설명 있으면 400, 없으면 404, 상한 429. note·표현장 뜻은 서버가 안 바꾼다
    struct ExplainResult: Decodable { var answer: HighlightAnswer }
    func explainHighlight(_ id: String) async throws -> HighlightAnswer { let r: ExplainResult = try await send("POST", "/api/highlights/\(id)/explain"); return r.answer }
    func askHighlight(_ id: String, question: String) async throws -> DrillQA { try await send("POST", "/api/highlights/\(id)/qa", body: QuestionBody(question: question)) }
    func deleteHighlightQA(_ id: String, qid: String) async throws { let _: OK = try await send("DELETE", "/api/highlights/\(id)/qa/\(qid)") }
    func askDrill(_ id: String, question: String) async throws -> DrillQA { try await send("POST", "/api/drills/\(id)/qa", body: QuestionBody(question: question)) }
    func deleteDrillQA(_ id: String, qid: String) async throws { let _: OK = try await send("DELETE", "/api/drills/\(id)/qa/\(qid)") }
    func drills(days: Int = 30) async throws -> [Drill] { try await send("GET", "/api/drills?days=\(days)") }
    /// 그 표현으로 한 응용만(답한 것, 최신순 50개). 써 보기 상자의 "지난 시도" — 1년치 전체를 받아 거르지 않는다 (2026-11-23)
    func drills(phrase: String) async throws -> [Drill] { try await send("GET", "/api/drills?phrase=\(phrase.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")") }
    struct DrillFreeBody: Codable { var phrase: String; var meaning: String?; var phraseId: String?; var sentenceId: String?; var answer: String; var drillId: String? }
    /// 자유 작문: 한국어 원문 없이 표현을 써서 지은 내 문장을 채점. drillId(클라이언트 UUID)를 주면 멈추기(DELETE grading)가 되고 같은 id 재전송은 저장된 것을 돌려준다(duplicate)
    func freeDrill(_ b: DrillFreeBody) async throws -> Drill { try await send("POST", "/api/drills/free", body: b) }
    /// 응용 채점 멈추기: 채점이 끝났으면 되돌리고(자유 작문은 삭제, 출제형은 안 푼 문제로), 아직이면 결과 도착 시 버린다(그 요청은 409 cancelled)
    func cancelDrillGrading(_ id: String) async throws -> Cancelled { try await send("DELETE", "/api/drills/\(id)/grading") }
    struct DrillBatchBody: Encodable { var count: Int }
    struct DrillBatch: Decodable { var drills: [Drill]; var made: Int? }
    /// 안 푼 문제를 count개까지 채워 전부 돌려준다 (오프라인용 미리 받기, 중복 생성 없음)
    func batchDrills(count: Int) async throws -> DrillBatch { try await send("POST", "/api/drills/batch", body: DrillBatchBody(count: max(1, min(30, count)))) }

    // MARK: 형광펜
    struct AskBody: Encodable { var startWord: Int; var endWord: Int; var span: String }
    func ask(_ sentenceId: String, startWord: Int, endWord: Int, span: String) async throws -> AskResult {
        try await send("POST", "/api/sentences/\(sentenceId)/ask", body: AskBody(startWord: startWord, endWord: endWord, span: span))
    }
    func deleteHighlight(_ id: String) async throws { let _: OK = try await send("DELETE", "/api/highlights/\(id)") }
    struct MemoBody: Codable { var startWord: Int; var endWord: Int; var span: String; var note: String; var links: [LinkTarget]? }
    /// 내 메모만 붙인 형광펜 (Claude 없음). links는 메모와 함께 엮을 대상
    func memo(_ sentenceId: String, startWord: Int, endWord: Int, span: String, note: String, links: [LinkTarget] = []) async throws -> AskResult {
        try await send("POST", "/api/sentences/\(sentenceId)/memo", body: MemoBody(startWord: startWord, endWord: endWord, span: span, note: note, links: links.isEmpty ? nil : links))
    }
    /// 엮을 후보: span이면 어근이 같은 것, q면 글자 검색. 자기 문장 것은 뺀다
    func related(span: String?, q: String?, excludeSentence: String?, exclude: String?) async throws -> [Related] {
        var qs: [String] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { qs.append("\(k)=\(v.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")") } }
        add("span", span); add("q", q); add("exclude_sentence", excludeSentence); add("exclude", exclude)
        return try await send("GET", "/api/related?" + qs.joined(separator: "&"))
    }
    func addLink(_ highlightId: String, to: LinkTarget) async throws -> HighlightLink { try await send("POST", "/api/highlights/\(highlightId)/links", body: to) }
    /// 붙여 둔 표현에서 엮기 (from_kind "phrase"). 규칙은 형광펜 엮기와 같다 (2026-11-18)
    func addPhraseLink(_ phraseId: String, to: LinkTarget) async throws -> HighlightLink { try await send("POST", "/api/phrases/\(phraseId)/links", body: to) }
    func deleteLink(_ id: String) async throws { let _: OK = try await send("DELETE", "/api/links/\(id)") }
    struct NoteBody: Codable { var note: String }
    struct NoteResult: Decodable { var ok: Bool; var note: String? }
    /// 기존 형광펜에 내 메모 넣기·고치기 (빈 문자열이면 지움)
    func setHighlightNote(_ id: String, note: String) async throws { let _: NoteResult = try await send("PATCH", "/api/highlights/\(id)", body: NoteBody(note: note)) }

    // MARK: bookmark (서버에 하나)
    func bookmark() async throws -> Bookmark? {
        // 없으면 본문이 "null" → Optional로 해석
        let r: Bookmark? = try await send("GET", "/api/bookmark")
        return r
    }
    struct BookmarkBody: Encodable { var articleId: String; var sentenceId: String; var round: Int? }
    func setBookmark(articleId: String, sentenceId: String, round: Int?) async throws {
        let _: OK = try await send("PUT", "/api/bookmark", body: BookmarkBody(articleId: articleId, sentenceId: sentenceId, round: round))
    }
    func clearBookmark() async throws { let _: OK = try await send("DELETE", "/api/bookmark") }

    // MARK: export (오프라인 캐시)
    func export(since: Int64?) async throws -> ExportPayload {
        try await send("GET", since.map { "/api/export?since=\($0)" } ?? "/api/export")
    }
}
