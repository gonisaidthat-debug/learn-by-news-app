import Foundation
import SwiftData

// MARK: - SwiftData 모델 (서버 표의 사본. 서버가 진실, 여기는 캐시)

@Model final class CachedArticle {
    @Attribute(.unique) var id: String
    var title: String
    var source: String
    var createdAt: Int64
    init(id: String, title: String, source: String, createdAt: Int64) { self.id = id; self.title = title; self.source = source; self.createdAt = createdAt }
}

@Model final class CachedSentence {
    @Attribute(.unique) var id: String
    var articleId: String
    var idx: Int
    var paragraph: Int
    var text: String
    init(id: String, articleId: String, idx: Int, paragraph: Int, text: String) { self.id = id; self.articleId = articleId; self.idx = idx; self.paragraph = paragraph; self.text = text }
}

@Model final class CachedAttempt {
    @Attribute(.unique) var id: String
    var sentenceId: String
    var articleId: String
    var translation: String
    var grade: String
    var feedback: Data          // Feedback JSON
    var createdAt: Int64
    var isVoid: Bool = false    // "잘못 눌렀다": 목록·상세 지금 번역·세션·시험지·기록에서 뺀다 (2026-11-16)
    init(id: String, sentenceId: String, articleId: String, translation: String, grade: String, feedback: Data, createdAt: Int64, isVoid: Bool = false) {
        self.id = id; self.sentenceId = sentenceId; self.articleId = articleId; self.translation = translation; self.grade = grade; self.feedback = feedback; self.createdAt = createdAt; self.isVoid = isVoid
    }
}

@Model final class CachedPhrase {
    @Attribute(.unique) var id: String
    var phrase: String
    var meaning: String
    var sentenceId: String
    var articleId: String
    var createdAt: Int64
    var masteredAt: Int64?      // 습득 완료 (2026-11-18, 선택 속성이라 가벼운 마이그레이션)
    var seq: Int?               // 붙인 순서 번호 (2026-11-18)
    var weight: Int?            // 중요도 별 0~3 (2026-11-19)
    var note: String?           // 표현 내 메모 (2026-11-19)
    init(id: String, phrase: String, meaning: String, sentenceId: String, articleId: String, createdAt: Int64, masteredAt: Int64? = nil, seq: Int? = nil, weight: Int? = nil, note: String? = nil) {
        self.id = id; self.phrase = phrase; self.meaning = meaning; self.sentenceId = sentenceId; self.articleId = articleId; self.createdAt = createdAt; self.masteredAt = masteredAt; self.seq = seq; self.weight = weight; self.note = note
    }
}

@Model final class CachedReview {
    @Attribute(.unique) var id: String
    var articleId: String
    var score: Int?
    var summary: String
    var patterns: Data          // [ReviewPattern] JSON
    var praise: String
    var compare: Data? = nil    // ReviewCompare JSON (2026-11-23, 없으면 nil)
    var refs: [String]? = nil   // "N번" → 문장 id (2026-12-09, 옛 총평엔 없음)
    var createdAt: Int64
    init(id: String, articleId: String, score: Int?, summary: String, patterns: Data, praise: String, compare: Data? = nil, createdAt: Int64, refs: [String]? = nil) {
        self.id = id; self.articleId = articleId; self.score = score; self.summary = summary; self.patterns = patterns; self.praise = praise; self.compare = compare; self.createdAt = createdAt; self.refs = refs
    }
    var compareValue: ReviewCompare? { compare.flatMap { try? JSONDecoder.api.decode(ReviewCompare.self, from: $0) } }
}

@Model final class CachedQuizResult {
    @Attribute(.unique) var id: String
    var key: String
    var sentenceId: String
    var source: String
    var correct: Bool
    var createdAt: Int64
    init(id: String, key: String, sentenceId: String, source: String, correct: Bool, createdAt: Int64) {
        self.id = id; self.key = key; self.sentenceId = sentenceId; self.source = source; self.correct = correct; self.createdAt = createdAt
    }
}

@Model final class CachedSession {
    @Attribute(.unique) var id: String
    var startedAt: Int64
    var endedAt: Int64
    var attempts: Int
    var score: Int?
    var articles: [String]
    var createdAt: Int64
    var drills: Int?
    var review: Data?           // SessionReview JSON
    var memo: String? = nil     // 내 메모 (2026-11-24)
    init(id: String, startedAt: Int64, endedAt: Int64, attempts: Int, score: Int?, articles: [String], createdAt: Int64, drills: Int? = nil, review: SessionReview? = nil, memo: String? = nil) {
        self.id = id; self.startedAt = startedAt; self.endedAt = endedAt; self.attempts = attempts; self.score = score; self.articles = articles; self.createdAt = createdAt; self.drills = drills; self.memo = memo
        self.review = review.flatMap { try? JSONEncoder.api.encode($0) }
    }
}

@Model final class CachedHighlight {
    @Attribute(.unique) var id: String
    var sentenceId: String
    var articleId: String
    var startWord: Int
    var endWord: Int
    var span: String
    var meaning: String
    var why: String
    var similar: String
    var createdAt: Int64
    var note: String?
    init(_ h: Highlight) {
        id = h.id; sentenceId = h.sentenceId; articleId = h.articleId; startWord = h.startWord; endWord = h.endWord; span = h.span
        meaning = h.answer.meaning; why = h.answer.why; similar = h.answer.similar; createdAt = h.createdAt; note = h.note
    }
    var value: Highlight { Highlight(id: id, sentenceId: sentenceId, articleId: articleId, startWord: startWord, endWord: endWord, span: span, answer: HighlightAnswer(meaning: meaning, why: why, similar: similar), createdAt: createdAt, note: note) }
}

/// 푼 응용 문제 (기록 탭용)
@Model final class CachedDrill {
    @Attribute(.unique) var id: String
    var phrase: String
    var korean: String
    var answer: String
    var grade: String
    var usedExpression: Bool
    var answeredAt: Int64
    var kind: String?
    var reference: String?
    var referenceKo: String?
    var feedback: Data?          // DrillFeedback JSON (지난 시도 펼쳐 보기용)
    var sentenceId: String?
    var phraseId: String?
    init(_ d: Drill) {
        id = d.id; phrase = d.phrase; korean = d.korean; answer = d.answer ?? ""; grade = d.grade?.rawValue ?? ""
        usedExpression = d.feedback?.usedExpression ?? false; answeredAt = d.answeredAt ?? d.createdAt; kind = d.kind
        reference = d.feedback?.reference ?? d.reference; referenceKo = d.feedback?.referenceKo
        feedback = d.feedback.flatMap { try? JSONEncoder.api.encode($0) }
        sentenceId = d.sentenceId; phraseId = d.phraseId
    }
}

/// 책갈피 사본 (하나, id "main")
@Model final class CachedBookmark {
    @Attribute(.unique) var id: String
    var articleId: String
    var sentenceId: String
    var round: Int?
    var currentRound: Int?
    var createdAt: Int64
    init(articleId: String, sentenceId: String, round: Int?, currentRound: Int? = nil, createdAt: Int64) { id = "main"; self.articleId = articleId; self.sentenceId = sentenceId; self.round = round; self.currentRound = currentRound; self.createdAt = createdAt }
}

/// 오프라인 큐. 연결되면 순서대로 보낸다
@Model final class PendingOp {
    @Attribute(.unique) var id: String
    var kind: String            // quiz_result | phrase_save | phrase_delete
    var payload: Data           // kind별 JSON
    var createdAt: Int64
    /// 제출 즉시 큐에 넣고 바로 보내는 구조(goni 2026-11-18): 직접 보내는 중이면 그 시각. 큐 전송은 이걸 건너뛰고, 응답이 오면 항목을 지운다.
    /// 네트워크 오류면 nil로 풀어 큐가 다시 보낸다. 앱이 정지 중 죽어도 디스크에 남아 다음 실행 때 보내진다(프로세스가 새로 뜨면 claim은 전부 푼다)
    var claimedAt: Int64? = nil
    init(kind: String, payload: Data) { self.id = UUID().uuidString; self.kind = kind; self.payload = payload; self.createdAt = Date().ms }
    /// 직접 보내는 중(150초 안): 큐 전송이 건너뛴다. 요청 타임아웃(120초)보다 길어 겹쳐 보내지 않는다
    var isClaimed: Bool { claimedAt.map { Date().ms - $0 < 150_000 } ?? false }
}

// MARK: - 캐시 질의·저장

@MainActor
final class Cache {
    static let shared = Cache()
    let container: ModelContainer
    var ctx: ModelContext { container.mainContext }

    private static let exportedAtKey = "lbn_cache_exported_at"
    private static let lastFullKey = "lbn_cache_last_full"
    private static let needsFullKey = "lbn_cache_needs_full"

    private init() {
        let schema = Schema([CachedArticle.self, CachedSentence.self, CachedAttempt.self, CachedPhrase.self, CachedReview.self, CachedQuizResult.self, CachedSession.self, CachedHighlight.self, CachedBookmark.self, CachedDrill.self, PendingOp.self])
        let url = URL.applicationSupportDirectory.appendingPathComponent("cache.store")
        do {
            container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        } catch {
            // 스키마가 바뀌어 못 열면 캐시를 버리고 새로 만든다 (서버가 진실)
            AppLog.shared.warn("cache", "store open failed, recreating: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: url)
            container = try! ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
            UserDefaults.standard.removeObject(forKey: Self.exportedAtKey)
        }
        ctx.autosaveEnabled = false
        // 새 프로세스: 지난 실행에서 "보내는 중"이던 큐 항목은 요청이 함께 죽었으니 전부 풀어 큐가 다시 보내게 한다
        for op in all(PendingOp.self) where op.claimedAt != nil { op.claimedAt = nil }
        try? ctx.save()
    }

    /// 마지막 동기화(exported_at). 없으면 한 번도 안 받은 것
    var exportedAt: Int64? {
        get { let v = UserDefaults.standard.object(forKey: Self.exportedAtKey) as? Int64; return v == 0 ? nil : v }
        set { UserDefaults.standard.set(newValue ?? 0, forKey: Self.exportedAtKey) }
    }
    var lastFullAt: Int64? {
        get { let v = UserDefaults.standard.object(forKey: Self.lastFullKey) as? Int64; return v == 0 ? nil : v }
        set { UserDefaults.standard.set(newValue ?? 0, forKey: Self.lastFullKey) }
    }
    /// 공책 삭제·문장 합치기 뒤: 다음엔 전체를 다시 받아 삭제를 반영한다
    var needsFull: Bool {
        get { UserDefaults.standard.bool(forKey: Self.needsFullKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.needsFullKey) }
    }
    var isEmpty: Bool { (try? ctx.fetchCount(FetchDescriptor<CachedArticle>())) ?? 0 == 0 }

    private func all<T: PersistentModel>(_ t: T.Type) -> [T] { (try? ctx.fetch(FetchDescriptor<T>())) ?? [] }
    private func deleteAll<T: PersistentModel>(_ t: T.Type) { try? ctx.delete(model: T.self) }

    // MARK: 내보내기 적용

    /// full: 전부 지우고 교체. 아니면 articles·sentences는 교체, 나머지는 id로 upsert(증분)
    func apply(_ x: ExportPayload, full: Bool) throws {
        if full {
            deleteAll(CachedArticle.self); deleteAll(CachedSentence.self); deleteAll(CachedAttempt.self)
            deleteAll(CachedPhrase.self); deleteAll(CachedReview.self); deleteAll(CachedQuizResult.self); deleteAll(CachedSession.self)
            deleteAll(CachedHighlight.self); deleteAll(CachedDrill.self)
        } else {
            deleteAll(CachedArticle.self); deleteAll(CachedSentence.self)
            let aIds = Set(x.attempts.map(\.id)), pIds = Set(x.phrases.map(\.id)), rIds = Set(x.reviews.map(\.id)), qIds = Set(x.quizResults.map(\.id)), sIds = Set(x.sessions.map(\.id))
            if !aIds.isEmpty { try ctx.delete(model: CachedAttempt.self, where: #Predicate { aIds.contains($0.id) }) }
            if !pIds.isEmpty { try ctx.delete(model: CachedPhrase.self, where: #Predicate { pIds.contains($0.id) }) }
            if !rIds.isEmpty { try ctx.delete(model: CachedReview.self, where: #Predicate { rIds.contains($0.id) }) }
            if !qIds.isEmpty { try ctx.delete(model: CachedQuizResult.self, where: #Predicate { qIds.contains($0.id) }) }
            if !sIds.isEmpty { try ctx.delete(model: CachedSession.self, where: #Predicate { sIds.contains($0.id) }) }
            let hIds = Set((x.highlights ?? []).map(\.id))
            if !hIds.isEmpty { try ctx.delete(model: CachedHighlight.self, where: #Predicate { hIds.contains($0.id) }) }
            let dIds = Set((x.drills ?? []).map(\.id))
            if !dIds.isEmpty { try ctx.delete(model: CachedDrill.self, where: #Predicate { dIds.contains($0.id) }) }
        }
        for d in x.drills ?? [] where d.feedback != nil { ctx.insert(CachedDrill(d)) }
        for h in x.highlights ?? [] { ctx.insert(CachedHighlight(h)) }
        // 책갈피는 항상 전체(하나)
        deleteAll(CachedBookmark.self)
        if let b = x.bookmark { ctx.insert(CachedBookmark(articleId: b.articleId, sentenceId: b.sentenceId, round: b.round, currentRound: b.currentRound, createdAt: b.createdAt ?? 0)) }
        for a in x.articles { ctx.insert(CachedArticle(id: a.id, title: a.title, source: a.source ?? "", createdAt: a.createdAt)) }
        for s in x.sentences { ctx.insert(CachedSentence(id: s.id, articleId: s.articleId, idx: s.idx, paragraph: s.paragraph ?? 0, text: s.text)) }
        for a in x.attempts {
            ctx.insert(CachedAttempt(id: a.id, sentenceId: a.sentenceId, articleId: a.articleId, translation: a.translation, grade: a.grade.rawValue, feedback: (try? JSONEncoder.api.encode(a.feedback)) ?? Data(), createdAt: a.createdAt, isVoid: a.void == 1))
        }
        for p in x.phrases { ctx.insert(CachedPhrase(id: p.id, phrase: p.phrase, meaning: p.meaning, sentenceId: p.sentenceId, articleId: p.articleId, createdAt: p.createdAt, masteredAt: p.masteredAt, seq: p.seq, weight: p.weight, note: p.note)) }
        for r in x.reviews {
            ctx.insert(CachedReview(id: r.id, articleId: r.articleId, score: r.score, summary: r.review.summary ?? "", patterns: (try? JSONEncoder.api.encode(r.review.patterns ?? [])) ?? Data(), praise: r.review.praise ?? "",
                                    compare: r.review.compare.flatMap { try? JSONEncoder.api.encode($0) }, createdAt: r.createdAt, refs: r.review.refs))
        }
        for q in x.quizResults { ctx.insert(CachedQuizResult(id: q.id, key: q.key, sentenceId: q.sentenceId, source: q.source, correct: q.correct, createdAt: q.createdAt)) }
        for s in x.sessions { ctx.insert(CachedSession(id: s.id, startedAt: s.startedAt, endedAt: s.endedAt, attempts: s.attempts, score: s.score, articles: s.articles, createdAt: s.createdAt, drills: s.drills, review: s.review, memo: s.memo)) }
        try ctx.save()
        exportedAt = x.exportedAt
        if full { lastFullAt = Date().ms; needsFull = false }
        AppLog.shared.info("cache", full ? "full applied" : "incremental applied", ["articles": "\(x.articles.count)", "attempts": "\(x.attempts.count)", "phrases": "\(x.phrases.count)"])
        applyStoredServerPass()   // 문장 캐시가 생겼으니 서버 다시 쓰기 진행을 기기 캐시로
    }

    // MARK: 화면용 질의 (서버 핸들러와 같은 계산)

    private func attemptsBySentence() -> [String: [CachedAttempt]] {
        Dictionary(grouping: all(CachedAttempt.self), by: \.sentenceId).mapValues { $0.sorted { $0.createdAt < $1.createdAt } }
    }
    private func toAttempt(_ a: CachedAttempt) -> Attempt {
        let fb = (try? JSONDecoder.api.decode(Feedback.self, from: a.feedback)) ?? Feedback(grade: Grade(rawValue: a.grade) ?? .skip, issues: [], reference: "", expressions: [])
        return Attempt(id: a.id.hasPrefix("local-") ? nil : a.id, translation: a.translation, grade: Grade(rawValue: a.grade) ?? .skip, feedback: fb, createdAt: a.createdAt, isVoid: a.isVoid)
    }
    /// "잘못 눌렀다"/되살리기를 캐시에 반영 (오프라인 큐와 함께)
    func setAttemptVoid(_ id: String, _ v: Bool) {
        if let a = all(CachedAttempt.self).first(where: { $0.id == id }) { a.isVoid = v; try? ctx.save() }
    }
    private func toReview(_ r: CachedReview) -> Review {
        Review(id: r.id, score: r.score, createdAt: r.createdAt, summary: r.summary, patterns: (try? JSONDecoder.api.decode([ReviewPattern].self, from: r.patterns)) ?? [], praise: r.praise, compare: r.compareValue, refs: r.refs)
    }
    private func toSession(_ s: CachedSession) -> StudySession {
        StudySession(id: s.id, startedAt: s.startedAt, endedAt: s.endedAt, attempts: s.attempts, score: s.score, articles: s.articles, createdAt: s.createdAt, drills: s.drills, review: s.review.flatMap { try? JSONDecoder.api.decode(SessionReview.self, from: $0) }, memo: s.memo)
    }

    func articles() -> [ArticleSummary]? {
        let arts = all(CachedArticle.self)
        guard !arts.isEmpty else { return nil }
        let sents = Dictionary(grouping: all(CachedSentence.self), by: \.articleId)
        let latest = attemptsBySentence().compactMapValues { $0.last { !$0.isVoid } }   // 지금 번역 = 마지막 유효 시도
        let reviewCount = Dictionary(grouping: all(CachedReview.self), by: \.articleId).mapValues(\.count)
        return arts.sorted { $0.createdAt > $1.createdAt }.map { a in
            let ss = sents[a.id] ?? []
            var grades: [String: Int] = [:]
            for s in ss { if let l = latest[s.id] { grades[l.grade, default: 0] += 1 } }
            return ArticleSummary(id: a.id, title: a.title, source: a.source, createdAt: a.createdAt, sentenceCount: ss.count, doneCount: grades.values.reduce(0, +), grades: grades, reviewCount: reviewCount[a.id] ?? 0)
        }
    }

    /// 제목만(불러오는 동안 제목 표시용). article(_:)은 문장·시도까지 다 만들어 무겁다
    func articleTitle(_ id: String) -> String? { all(CachedArticle.self).first { $0.id == id }?.title }

    func article(_ id: String) -> ArticleDetail? {
        guard let a = all(CachedArticle.self).first(where: { $0.id == id }) else { return nil }
        let bySentence = attemptsBySentence()
        let sentences = all(CachedSentence.self).filter { $0.articleId == id }.sorted { $0.idx < $1.idx }.map { s -> Sentence in
            // 지금 번역 = 마지막 유효 시도. 무효("잘못 눌렀다")는 이전 시도에만 남는다 (서버와 같은 계산)
            let list = (bySentence[s.id] ?? []).map(toAttempt)
            let cur = list.last { !$0.isVoid }
            return Sentence(id: s.id, idx: s.idx, paragraph: s.paragraph, text: s.text, attempt: cur, history: list.filter { $0 != cur })
        }
        let phrases = all(CachedPhrase.self).filter { $0.articleId == id }.sorted { $0.createdAt < $1.createdAt }.map { p in
            Phrase(id: p.id, phrase: p.phrase, meaning: p.meaning, sentenceId: p.sentenceId, articleId: p.articleId, createdAt: p.createdAt, sentenceText: sentences.first { $0.id == p.sentenceId }?.text, articleTitle: a.title, masteredAt: p.masteredAt, seq: p.seq, weight: p.weight, note: p.note)
        }
        let reviews = all(CachedReview.self).filter { $0.articleId == id }.sorted { $0.createdAt > $1.createdAt }.map(toReview)
        let highlights = all(CachedHighlight.self).filter { $0.articleId == id }.sorted { $0.createdAt < $1.createdAt }.map(\.value)
        // 표현별 채점 끝난 응용·자유 작문 수 (이 공책의 포스트잇·형광펜 구절만)
        let keys = Set(phrases.map(\.phrase) + highlights.map(\.span))
        var counts: [String: Int] = [:]
        for d in all(CachedDrill.self) where keys.contains(d.phrase) && !d.grade.isEmpty { counts[d.phrase, default: 0] += 1 }
        return ArticleDetail(id: a.id, title: a.title, source: a.source, createdAt: a.createdAt, sentences: sentences, phrases: phrases, reviews: reviews, highlights: highlights, drillCounts: counts)
    }

    /// 캐시된 책갈피 (제목·문장 번호·본문은 캐시 표에서 채운다)
    func bookmark() -> Bookmark? {
        guard let b = all(CachedBookmark.self).first else { return nil }
        let s = all(CachedSentence.self).first { $0.id == b.sentenceId }
        let a = all(CachedArticle.self).first { $0.id == b.articleId }
        return Bookmark(articleId: b.articleId, sentenceId: b.sentenceId, round: b.round, currentRound: b.currentRound ?? currentRound(of: b.articleId), createdAt: b.createdAt, articleTitle: a?.title, sentenceIdx: s?.idx, sentenceText: s?.text)
    }
    /// 공책 목록(GET /api/articles)의 pass_done으로 기기의 다시 쓰기 진행 캐시(RedoProgress)를 맞춘다.
    /// 서버가 진실: 진행이 있으면 캐시된 문장 순서로 저장, null이면 지운다(아직 못 보낸 pass_put이 있는 공책은 그대로).
    /// 서버 값은 따로 기억해 두고(`lbn_server_pass`) 문장 캐시가 아직 없으면 내보내기 적용 뒤에 다시 맞춘다 — 문장 없이 만든 진행은 "끝난 것"으로 보여 pass를 지우는 사고(2026-11-15).
    /// 공책을 온라인에서 한 번도 안 열었던 기기가 오프라인에서 "완료·1회차"로 잘못 열리던 사고(2026-11-15)
    func syncPassProgress(_ list: [ArticleSummary]) {
        let real = list.filter { !SyncManager.isTemp($0.id) }
        let snap = ServerPass(ids: real.map(\.id), done: Dictionary(uniqueKeysWithValues: real.compactMap { a in a.passDone.map { (a.id, $0) } }))
        if let d = try? JSONEncoder().encode(snap) { UserDefaults.standard.set(d, forKey: Self.serverPassKey) }
        applyServerPass(snap)
    }
    struct ServerPass: Codable { var ids: [String]; var done: [String: [String]] }
    private static let serverPassKey = "lbn_server_pass"
    private func applyStoredServerPass() {
        guard let d = UserDefaults.standard.data(forKey: Self.serverPassKey), let s = try? JSONDecoder().decode(ServerPass.self, from: d) else { return }
        applyServerPass(s)
    }
    private func applyServerPass(_ s: ServerPass) {
        let queued = Set(pending(kind: "pass_put").compactMap { try? JSONDecoder().decode(SyncManager.PassOp.self, from: $0.payload) }.map(\.articleId))
        let sents = Dictionary(grouping: all(CachedSentence.self), by: \.articleId)
        for id in s.ids where !queued.contains(id) {
            if let done = s.done[id] {
                let ids = (sents[id] ?? []).sorted { $0.idx < $1.idx }.map(\.id)
                guard !ids.isEmpty else { continue }   // 문장 캐시가 아직 없으면 만들지 않는다(내보내기 적용 뒤 다시 온다)
                let p = RedoProgress(ids: ids, done: done)
                if p.remaining.isEmpty {
                    // 모든 문장을 덮는 pass_done은 끝난 회차의 찌꺼기(진행 없음)로 본다 (2026-11-23, 웹 6ebbc32와 같은 규칙)
                    if RedoProgress.load(id) != nil { AppLog.shared.info("cache", "server pass covers all sentences; treating as none", ["article": id]); RedoProgress.clear(id) }
                    continue
                }
                if RedoProgress.load(id) != p { p.save(id) }
            } else if RedoProgress.load(id) != nil {
                AppLog.shared.info("cache", "server pass is null; dropping local progress", ["article": id])
                RedoProgress.clear(id)
            }
        }
    }
    /// 공책의 지금 회차(서버 current_round와 같은 규칙): 총평 수 + 다시 쓰기 진행 중이면 1, 최소 1
    func currentRound(of articleId: String) -> Int {
        let reviews = all(CachedReview.self).filter { $0.articleId == articleId }.count
        let inPass = RedoProgress.load(articleId).map { !$0.remaining.isEmpty } ?? false
        return max(reviews + (inPass ? 1 : 0), 1)
    }
    func setBookmark(_ b: Bookmark?) {
        deleteAll(CachedBookmark.self)
        if let b { ctx.insert(CachedBookmark(articleId: b.articleId, sentenceId: b.sentenceId, round: b.round, currentRound: b.currentRound, createdAt: b.createdAt ?? Date().ms)) }
        try? ctx.save()
    }

    func phrases(q: String) -> [Phrase]? {
        guard !isEmpty else { return nil }
        let sents = Dictionary(uniqueKeysWithValues: all(CachedSentence.self).map { ($0.id, $0) })
        let arts = Dictionary(uniqueKeysWithValues: all(CachedArticle.self).map { ($0.id, $0) })
        let needle = q.lowercased()
        return all(CachedPhrase.self)
            .filter { needle.isEmpty || $0.phrase.lowercased().contains(needle) || $0.meaning.lowercased().contains(needle) }
            .sorted { $0.createdAt > $1.createdAt }
            .map { Phrase(id: $0.id, phrase: $0.phrase, meaning: $0.meaning, sentenceId: $0.sentenceId, articleId: $0.articleId, createdAt: $0.createdAt, sentenceText: sents[$0.sentenceId]?.text, articleTitle: arts[$0.articleId]?.title, masteredAt: $0.masteredAt, seq: $0.seq, weight: $0.weight, note: $0.note) }
    }

    /// 표현장 시험 카드(오프라인): 습득 완료 아닌 캐시 표현 + 로컬 quiz_results("pr|<id>")로 기록
    func phraseTest() -> [PhraseTestItem]? {
        guard !isEmpty else { return nil }
        let sents = Dictionary(uniqueKeysWithValues: all(CachedSentence.self).map { ($0.id, $0) })
        let arts = Dictionary(uniqueKeysWithValues: all(CachedArticle.self).map { ($0.id, $0) })
        var last: [String: (correct: Bool, at: Int64, n: Int, wrong: Int)] = [:]
        for r in all(CachedQuizResult.self).sorted(by: { $0.createdAt < $1.createdAt }) where r.key.hasPrefix("pr|") || r.key.hasPrefix("pm|") {
            let p = last[r.key]
            last[r.key] = (r.correct, r.createdAt, (p?.n ?? 0) + 1, (p?.wrong ?? 0) + (r.correct ? 0 : 1))
        }
        return all(CachedPhrase.self).sorted { $0.createdAt > $1.createdAt }.map { p in
            let key = "pr|\(p.id)", l = last[key], s = sents[p.sentenceId]
            let mk = "pm|\(p.id)", ml = last[mk]
            return PhraseTestItem(id: p.id, key: key, phrase: p.phrase, meaning: p.meaning, seq: p.seq, weight: p.weight, note: p.note, masteredAt: p.masteredAt, sentenceId: p.sentenceId, articleId: p.articleId,
                                  sentenceText: s?.text, sentenceIdx: s?.idx, articleTitle: arts[p.articleId]?.title,
                                  lastCorrect: l?.correct, lastAt: l?.at, tries: l?.n ?? 0, wrong: l?.wrong ?? 0,
                                  mKey: mk, mLastCorrect: ml?.correct, mLastAt: ml?.at, mTries: ml?.n ?? 0, mWrong: ml?.wrong ?? 0)
        }
    }
    func quiz() -> [QuizItem]? {
        guard !isEmpty else { return nil }
        let sents = Dictionary(uniqueKeysWithValues: all(CachedSentence.self).map { ($0.id, $0) })
        let arts = Dictionary(uniqueKeysWithValues: all(CachedArticle.self).map { ($0.id, $0) })
        var last: [String: (correct: Bool, at: Int64, n: Int, wrong: Int)] = [:]
        for r in all(CachedQuizResult.self).sorted(by: { $0.createdAt < $1.createdAt }) {
            let p = last[r.key]
            last[r.key] = (r.correct, r.createdAt, (p?.n ?? 0) + 1, (p?.wrong ?? 0) + (r.correct ? 0 : 1))
        }
        var items: [String: QuizItem] = [:]
        var order: [String] = []
        func put(_ it: QuizItem) { if items[it.key] == nil { order.append(it.key) }; items[it.key] = it }
        for a in all(CachedAttempt.self).sorted(by: { $0.createdAt < $1.createdAt }) where a.grade != "skip" && !a.isVoid {
            guard let s = sents[a.sentenceId], let fb = try? JSONDecoder.api.decode(Feedback.self, from: a.feedback) else { continue }
            for i in fb.issues where !i.source.isEmpty {
                let key = "\(a.sentenceId)|\(i.source)"; let l = last[key]
                put(QuizItem(key: key, kind: .issue, sentenceId: a.sentenceId, articleId: s.articleId, articleTitle: arts[s.articleId]?.title ?? "", sentenceIdx: s.idx, sentenceText: s.text,
                             source: i.source, mine: i.mine, meaning: i.meaning, why: i.why, issuedAt: a.createdAt,
                             lastCorrect: l?.correct, lastAt: l?.at, tries: l?.n ?? 0, wrong: l?.wrong ?? 0))
            }
        }
        for p in all(CachedPhrase.self).sorted(by: { $0.createdAt < $1.createdAt }) where p.masteredAt == nil {   // 습득 완료는 시험지에서 뺀다(서버와 같은 규칙)
            let key = "p|\(p.id)"; let l = last[key]; let s = sents[p.sentenceId]
            put(QuizItem(key: key, kind: .phrase, sentenceId: p.sentenceId, articleId: p.articleId, articleTitle: arts[p.articleId]?.title ?? "", sentenceIdx: s?.idx ?? 0, sentenceText: s?.text ?? "",
                         source: p.phrase, mine: "", meaning: p.meaning, why: "", issuedAt: p.createdAt,
                         lastCorrect: l?.correct, lastAt: l?.at, tries: l?.n ?? 0, wrong: l?.wrong ?? 0))
        }
        for h in all(CachedHighlight.self).sorted(by: { $0.createdAt < $1.createdAt }) {
            let key = "h|\(h.id)"; let l = last[key]; let s = sents[h.sentenceId]
            put(QuizItem(key: key, kind: .highlight, sentenceId: h.sentenceId, articleId: h.articleId, articleTitle: arts[h.articleId]?.title ?? "", sentenceIdx: s?.idx ?? 0, sentenceText: s?.text ?? "",
                         source: h.span, mine: "", meaning: h.meaning.isEmpty ? (h.note ?? "") : h.meaning, why: h.why, issuedAt: h.createdAt,
                         lastCorrect: l?.correct, lastAt: l?.at, tries: l?.n ?? 0, wrong: l?.wrong ?? 0))
        }
        return order.compactMap { items[$0] }
    }

    /// 같은 표현으로 푼 응용·자유 작문 (최신순). 써 보기 상자의 "지난 시도"
    func drills(phrase: String) -> [Drill] {
        all(CachedDrill.self).filter { $0.phrase == phrase }.sorted { $0.answeredAt > $1.answeredAt }.map {
            Drill(id: $0.id, phraseId: nil, phrase: $0.phrase, meaning: "", korean: $0.korean, createdAt: $0.answeredAt, kind: $0.kind, sentenceId: nil,
                  answer: $0.answer, grade: Grade(rawValue: $0.grade), feedback: $0.feedback.flatMap { try? JSONDecoder.api.decode(DrillFeedback.self, from: $0) }, answeredAt: $0.answeredAt, reference: $0.reference)
        }
    }

    /// 어근: 소문자 → ingly/edly/ing/ed/es/ly/s 중 하나 떼기 → 겹자음 하나 줄이기(ss/ll/ee 제외) → 끝 e 떼기. 3글자 미만·불용어 제외
    nonisolated static func roots(_ text: String) -> Set<String> {
        let stop: Set<String> = ["the", "and", "for", "that", "with", "this", "from", "are", "was", "were", "have", "has", "had", "not", "but", "you", "they", "his", "her", "its", "our", "their", "will", "would", "can", "could", "should", "into", "than", "then", "them", "been", "being", "also", "more", "most", "some", "such", "very", "what", "when", "where", "which", "who", "why", "how", "all", "any", "each", "about", "after", "before", "over", "under", "out", "off", "said", "says"]
        var out = Set<String>()
        for raw in text.lowercased().split(whereSeparator: { !$0.isLetter }) {
            var w = String(raw)
            for suf in ["ingly", "edly", "ing", "ed", "es", "ly", "s"] where w.hasSuffix(suf) && w.count - suf.count >= 3 { w.removeLast(suf.count); break }
            if w.count >= 4, let l = w.last, w[w.index(w.endIndex, offsetBy: -2)] == l, !["s", "l", "e"].contains(l) { w.removeLast() }
            if w.hasSuffix("e"), w.count > 3 { w.removeLast() }
            if w.count >= 3, !stop.contains(w) { out.insert(w) }
        }
        return out
    }
    /// 두 어근 집합이 겹치는 수 (같거나, 5글자 이상에서 접두 일치)
    nonisolated static func overlap(_ a: Set<String>, _ b: Set<String>) -> Int {
        a.reduce(0) { n, x in n + (b.contains { y in x == y || (x.count >= 5 && y.count >= 5 && (x.hasPrefix(y) || y.hasPrefix(x))) } ? 1 : 0) }
    }

    /// 오프라인 엮기 후보: 캐시된 형광펜·표현에서 어근이 겹치는 것(겹치는 수 많은 순) 또는 q 글자 검색
    func related(span: String?, q: String?, excludeSentence: String?, exclude: String?) -> [Related] {
        let arts = Dictionary(uniqueKeysWithValues: all(CachedArticle.self).map { ($0.id, $0.title) })
        var items: [(Related, Int)] = []
        let needle = (q ?? "").lowercased()
        let want = span.map(Self.roots) ?? []
        for h in all(CachedHighlight.self) where h.sentenceId != excludeSentence && h.id != exclude {
            let r = Related(kind: "highlight", id: h.id, text: h.span, note: h.note ?? (h.meaning.isEmpty ? nil : h.meaning), sentenceId: h.sentenceId, articleId: h.articleId, title: arts[h.articleId], createdAt: h.createdAt)
            if !needle.isEmpty { if h.span.lowercased().contains(needle) || (h.note ?? "").lowercased().contains(needle) || h.meaning.lowercased().contains(needle) { items.append((r, 1)) } }
            else { let n = Self.overlap(want, Self.roots(h.span)); if n > 0 { items.append((r, n)) } }
        }
        for p in all(CachedPhrase.self) where p.sentenceId != excludeSentence && p.id != exclude {
            let r = Related(kind: "phrase", id: p.id, text: p.phrase, note: p.meaning, sentenceId: p.sentenceId, articleId: p.articleId, title: arts[p.articleId], createdAt: p.createdAt)
            if !needle.isEmpty { if p.phrase.lowercased().contains(needle) || p.meaning.lowercased().contains(needle) { items.append((r, 1)) } }
            else { let n = Self.overlap(want, Self.roots(p.phrase)); if n > 0 { items.append((r, n)) } }
        }
        return items.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : ($0.0.createdAt ?? 0) > ($1.0.createdAt ?? 0) }.map(\.0).prefix(30).map { $0 }
    }

    func sessions() -> [StudySession]? {
        guard !isEmpty else { return nil }
        return all(CachedSession.self).sorted { $0.startedAt > $1.startedAt }.map(toSession)
    }

    func activityLog(days: Int) -> ActivityLog? {
        guard !isEmpty else { return nil }
        let since = Date().ms - Int64(days) * 86_400_000
        let sents = Dictionary(uniqueKeysWithValues: all(CachedSentence.self).map { ($0.id, $0) })
        let arts = Dictionary(uniqueKeysWithValues: all(CachedArticle.self).map { ($0.id, $0) })
        let attempts = all(CachedAttempt.self).filter { $0.createdAt >= since && !$0.isVoid }.sorted { $0.createdAt < $1.createdAt }.compactMap { a -> LogAttempt? in
            guard let s = sents[a.sentenceId], let ar = arts[a.articleId] else { return nil }
            return LogAttempt(id: a.id, sentenceId: a.sentenceId, articleId: a.articleId, translation: a.translation, grade: Grade(rawValue: a.grade) ?? .skip, createdAt: a.createdAt, idx: s.idx, text: s.text, title: ar.title)
        }
        let sessions = all(CachedSession.self).filter { $0.endedAt >= since }.sorted { $0.startedAt < $1.startedAt }.map(toSession)
        let reviews = all(CachedReview.self).filter { $0.createdAt >= since }.sorted { $0.createdAt < $1.createdAt }.compactMap { r -> LogReview? in
            guard let ar = arts[r.articleId] else { return nil }
            return LogReview(id: r.id, articleId: r.articleId, title: ar.title, score: r.score, createdAt: r.createdAt, summary: r.summary,
                             patterns: (try? JSONDecoder().decode([ReviewPattern].self, from: r.patterns)) ?? [], praise: r.praise, compare: r.compareValue)
        }
        let phraseArt = Dictionary(uniqueKeysWithValues: all(CachedPhrase.self).map { ($0.id, $0.articleId) })
        let quiz = all(CachedQuizResult.self).filter { $0.createdAt >= since }.sorted { $0.createdAt < $1.createdAt }.map { q -> LogQuiz in
            let aid = sents[q.sentenceId]?.articleId
            return LogQuiz(id: q.id, key: q.key, source: q.source, correct: q.correct, createdAt: q.createdAt, kind: q.key.hasPrefix("p|") ? .phrase : q.key.hasPrefix("h|") ? .highlight : .issue, articleId: aid, title: aid.flatMap { arts[$0]?.title })
        }
        let drills = all(CachedDrill.self).filter { $0.answeredAt >= since }.sorted { $0.answeredAt < $1.answeredAt }.map { d -> LogDrill in
            // 기사: 문장 → 없으면 표현 → 없으면 모름
            let aid = d.sentenceId.flatMap { sents[$0]?.articleId } ?? d.phraseId.flatMap { phraseArt[$0] }
            return LogDrill(id: d.id, phrase: d.phrase, korean: d.korean, kind: d.kind, answer: d.answer, grade: Grade(rawValue: d.grade), usedExpression: d.usedExpression, answeredAt: d.answeredAt, articleId: aid, title: aid.flatMap { arts[$0]?.title })
        }
        return ActivityLog(since: since, attempts: attempts, sessions: sessions, reviews: reviews, quiz: quiz, drills: drills)
    }

    // MARK: 오프라인에서 바뀐 것을 캐시에도 반영 (서버에 보내질 때까지 화면이 맞도록)

    func upsertPhrase(_ p: Phrase) {
        if let e = all(CachedPhrase.self).first(where: { $0.id == p.id }) { e.phrase = p.phrase; e.meaning = p.meaning; e.masteredAt = p.masteredAt; if let s = p.seq { e.seq = s }; if let w = p.weight { e.weight = w }; e.note = p.note }
        else { ctx.insert(CachedPhrase(id: p.id, phrase: p.phrase, meaning: p.meaning, sentenceId: p.sentenceId, articleId: p.articleId, createdAt: p.createdAt, masteredAt: p.masteredAt, seq: p.seq, weight: p.weight, note: p.note)) }
        try? ctx.save()
    }
    /// 습득 완료 도장 찍기/떼기 (증분 동기화는 created_at 기준이라 이 변경을 못 가져온다 → 로컬에서 바로 반영)
    func setPhraseMastered(id: String, at: Int64?) {
        if let e = all(CachedPhrase.self).first(where: { $0.id == id }) { e.masteredAt = at; try? ctx.save() }
    }
    /// 중요도 별 (증분 동기화는 created_at 기준이라 이 변경을 못 가져온다 → 로컬에서 바로 반영)
    func setPhraseWeight(id: String, weight: Int) {
        if let e = all(CachedPhrase.self).first(where: { $0.id == id }) { e.weight = weight; try? ctx.save() }
    }
    /// 표현 내 메모 (빈 문자열 = 지움)
    func setPhraseNote(id: String, note: String?) {
        if let e = all(CachedPhrase.self).first(where: { $0.id == id }) { e.note = (note ?? "").isEmpty ? nil : note; try? ctx.save() }
    }
    func removePhrase(id: String) {
        if let e = all(CachedPhrase.self).first(where: { $0.id == id }) { ctx.delete(e); try? ctx.save() }
    }
    func renamePhrase(from tempId: String, to real: Phrase) {
        if let e = all(CachedPhrase.self).first(where: { $0.id == tempId }) { ctx.delete(e) }
        upsertPhrase(real)
    }
    func upsertHighlight(_ h: Highlight) {
        if let e = all(CachedHighlight.self).first(where: { $0.id == h.id }) { ctx.delete(e) }
        ctx.insert(CachedHighlight(h)); try? ctx.save()
    }
    func setHighlightNote(id: String, note: String?) {
        if let e = all(CachedHighlight.self).first(where: { $0.id == id }) { e.note = note; try? ctx.save() }
    }
    func removeHighlight(id: String) {
        if let e = all(CachedHighlight.self).first(where: { $0.id == id }) { ctx.delete(e); try? ctx.save() }
    }
    func addQuizResult(key: String, sentenceId: String, source: String, correct: Bool) {
        ctx.insert(CachedQuizResult(id: "local-" + UUID().uuidString, key: key, sentenceId: sentenceId, source: source, correct: correct, createdAt: Date().ms))
        try? ctx.save()
    }

    // MARK: 오프라인에서 공책 구조를 바꿀 때 캐시에 먼저 반영 (서버에 보내질 때까지 화면이 맞도록)

    /// 새 공책(임시 id). 전송 뒤 renameArticle로 서버 id로 바꾼다
    func insertArticle(id: String, title: String, source: String, sentences: [SplitSentence]) {
        ctx.insert(CachedArticle(id: id, title: title, source: source, createdAt: Date().ms))
        for (i, s) in sentences.enumerated() { ctx.insert(CachedSentence(id: "\(id)-\(i)", articleId: id, idx: i, paragraph: s.paragraph, text: s.text)) }
        try? ctx.save()
    }
    /// 임시 공책 id → 서버 id. 문장은 idx로 맞춰 서버 문장 id로 바꾼다. (임시 문장 id → 서버 문장 id) 표를 돌려준다
    func renameArticle(from temp: String, to real: ArticleDetail) -> [String: String] {
        var map: [String: String] = [:]
        if let a = all(CachedArticle.self).first(where: { $0.id == temp }) { ctx.delete(a) }
        ctx.insert(CachedArticle(id: real.id, title: real.title, source: real.source ?? "", createdAt: real.createdAt))
        let temps = all(CachedSentence.self).filter { $0.articleId == temp }
        for t in temps {
            if let r = real.sentences.first(where: { $0.idx == t.idx }) { map[t.id] = r.id }
            ctx.delete(t)
        }
        for r in real.sentences { ctx.insert(CachedSentence(id: r.id, articleId: real.id, idx: r.idx, paragraph: r.paragraph, text: r.text)) }
        for x in all(CachedAttempt.self) where x.articleId == temp { x.articleId = real.id; if let n = map[x.sentenceId] { x.sentenceId = n } }
        for x in all(CachedPhrase.self) where x.articleId == temp { x.articleId = real.id; if let n = map[x.sentenceId] { x.sentenceId = n } }
        if let b = all(CachedBookmark.self).first, b.articleId == temp { b.articleId = real.id; if let n = map[b.sentenceId] { b.sentenceId = n } }
        try? ctx.save()
        return map
    }
    func deleteArticleLocal(_ id: String) {
        for x in all(CachedArticle.self) where x.id == id { ctx.delete(x) }
        for x in all(CachedSentence.self) where x.articleId == id { ctx.delete(x) }
        for x in all(CachedAttempt.self) where x.articleId == id { ctx.delete(x) }
        for x in all(CachedPhrase.self) where x.articleId == id { ctx.delete(x) }
        for x in all(CachedReview.self) where x.articleId == id { ctx.delete(x) }
        for x in all(CachedHighlight.self) where x.articleId == id { ctx.delete(x) }
        try? ctx.save()
    }
    func setSourceLocal(_ id: String, _ source: String) {
        if let a = all(CachedArticle.self).first(where: { $0.id == id }) { a.source = source; try? ctx.save() }
    }
    /// 문장 제거 (뒤 문장 idx 당김)
    func deleteSentenceLocal(_ sid: String) {
        guard let s = all(CachedSentence.self).first(where: { $0.id == sid }) else { return }
        let aid = s.articleId, idx = s.idx
        ctx.delete(s)
        for x in all(CachedAttempt.self) where x.sentenceId == sid { ctx.delete(x) }
        for x in all(CachedSentence.self) where x.articleId == aid && x.idx > idx { x.idx -= 1 }
        try? ctx.save()
    }
    /// 오프라인 삭제 취소: 문장과 그 시도들을 캐시에 되돌린다 (idx 자리도 벌려 준다)
    func restoreSentenceLocal(_ s: Sentence, articleId: String) {
        for x in all(CachedSentence.self) where x.articleId == articleId && x.idx >= s.idx { x.idx += 1 }
        ctx.insert(CachedSentence(id: s.id, articleId: articleId, idx: s.idx, paragraph: s.paragraph, text: s.text))
        for a in s.history + [s.attempt].compactMap({ $0 }) {
            ctx.insert(CachedAttempt(id: a.id ?? "local-" + UUID().uuidString, sentenceId: s.id, articleId: articleId, translation: a.translation, grade: a.grade.rawValue, feedback: (try? JSONEncoder.api.encode(a.feedback)) ?? Data(), createdAt: a.createdAt, isVoid: a.isVoid))
        }
        try? ctx.save()
    }

    /// 합치기 (서버와 같은 규칙: prev면 앞 문장이 남고 이 문장이 붙는다, next면 이 문장이 남고 다음 문장이 붙는다). 남은 문장 id를 돌려준다
    @discardableResult
    func mergeLocal(_ sid: String, dir: String) -> String? {
        let sents = all(CachedSentence.self)
        guard let s = sents.first(where: { $0.id == sid }) else { return nil }
        let mine = sents.filter { $0.articleId == s.articleId }.sorted { $0.idx < $1.idx }
        guard let pos = mine.firstIndex(where: { $0.id == sid }) else { return nil }
        let other = dir == "prev" ? pos - 1 : pos + 1
        guard mine.indices.contains(other) else { return nil }
        let keep = dir == "prev" ? mine[other] : mine[pos]
        let drop = dir == "prev" ? mine[pos] : mine[other]
        let keepWords = keep.text.split(separator: " ").count
        keep.text = keep.text + " " + drop.text
        let dropId = drop.id, dropIdx = drop.idx
        ctx.delete(drop)
        // 붙는 쪽의 채점·표현·형광펜은 kept로 옮긴다 (서버와 같은 규칙). 형광펜 단어 위치는 앞 문장 단어 수만큼 민다
        for x in all(CachedAttempt.self) where x.sentenceId == dropId { x.sentenceId = keep.id }
        for x in all(CachedPhrase.self) where x.sentenceId == dropId { x.sentenceId = keep.id }
        for x in all(CachedHighlight.self) where x.sentenceId == dropId { x.sentenceId = keep.id; x.startWord += keepWords; x.endWord += keepWords }
        if let b = all(CachedBookmark.self).first, b.sentenceId == dropId { b.sentenceId = keep.id }
        for x in mine where x.idx > dropIdx && x.id != dropId { x.idx -= 1 }
        try? ctx.save()
        return keep.id
    }

    /// 오프라인에서 "오늘 여기까지": 시작 이후 번역+응용을 세어 임시 세션을 만든다 (서버와 같은 규칙). 둘 다 없으면 nil
    func closeSessionLocally(startedAt: Int64) -> StudySession? {
        let atts = all(CachedAttempt.self).filter { $0.createdAt >= startedAt && !$0.isVoid }
        let drs = all(CachedDrill.self).filter { $0.answeredAt >= startedAt }
        // 채점 대기(큐)도 센다: 채점이 안 끝나도 세션은 닫을 수 있다(goni 2026-11-15). 점수는 채점된 것만, 연결되면 서버가 다시 계산
        let pendAtt = pending(kind: "attempt").compactMap { try? JSONDecoder.api.decode(SyncManager.AttemptOp.self, from: $0.payload) }.filter { $0.createdAt >= startedAt }
        let pendDr = pending(kind: "drill_answer").compactMap { try? JSONDecoder.api.decode(SyncManager.DrillAnswerOp.self, from: $0.payload) }.filter { $0.answeredAtLocal >= startedAt }
        guard !atts.isEmpty || !drs.isEmpty || !pendAtt.isEmpty || !pendDr.isEmpty else { return nil }
        let grades = atts.compactMap { Grade(rawValue: $0.grade) }.filter { $0 != .skip } + drs.compactMap { Grade(rawValue: $0.grade) }
        let pts = grades.compactMap { Grade.points[$0] }
        let score = pts.isEmpty ? nil : Int((Double(pts.reduce(0, +)) / Double(pts.count)).rounded())
        let arts = Dictionary(uniqueKeysWithValues: all(CachedArticle.self).map { ($0.id, $0.title) })
        let titles = Array(Set(atts.map(\.articleId) + pendAtt.map(\.articleId))).compactMap { arts[$0] }
        let ended = [atts.map(\.createdAt).max(), drs.map(\.answeredAt).max(), pendAtt.map(\.createdAt).max(), pendDr.map(\.answeredAtLocal).max()].compactMap { $0 }.max() ?? startedAt
        let s = StudySession(id: "local-" + UUID().uuidString.lowercased(), startedAt: startedAt, endedAt: ended, attempts: atts.count + drs.count + pendAtt.count + pendDr.count, score: score, articles: titles, createdAt: Date().ms, drills: drs.count + pendDr.count)
        ctx.insert(CachedSession(id: s.id, startedAt: s.startedAt, endedAt: s.endedAt, attempts: s.attempts, score: s.score, articles: s.articles, createdAt: s.createdAt, drills: s.drills)); try? ctx.save()
        return s
    }

    // MARK: 오프라인 큐

    /// claimed: 바로 보낼 참이라 큐 전송은 건너뛴다(응답이 오면 removePending, 끊기면 releasePending)
    @discardableResult
    func enqueue(_ kind: String, _ payload: some Encodable, claimed: Bool = false) -> PendingOp {
        let op = PendingOp(kind: kind, payload: (try? JSONEncoder.api.encode(payload)) ?? Data())
        if claimed { op.claimedAt = Date().ms }
        ctx.insert(op)
        try? ctx.save()
        AppLog.shared.info("queue", "enqueued \(kind)" + (claimed ? " (sending)" : ""))
        return op
    }
    func pending() -> [PendingOp] { all(PendingOp.self).sorted { $0.createdAt < $1.createdAt } }
    func remove(_ op: PendingOp) { ctx.delete(op); try? ctx.save() }
    /// 직접 보낸 요청의 응답이 왔다(또는 서버가 거절했다) → 큐에서 뺀다. 이미 없으면 그냥 지나간다
    func removePending(id: String) { if let op = all(PendingOp.self).first(where: { $0.id == id }) { ctx.delete(op); try? ctx.save(); AppLog.shared.info("queue", "done \(op.kind) (direct)") } }
    /// 직접 보내다 끊겼다 → 큐가 보내도록 푼다
    func releasePending(id: String) { if let op = all(PendingOp.self).first(where: { $0.id == id }) { op.claimedAt = nil; try? ctx.save(); AppLog.shared.info("queue", "released \(op.kind) → queue") } }
    func pendingOp(id: String) -> PendingOp? { all(PendingOp.self).first { $0.id == id } }
    /// 화면의 "채점 대기 N개": 직접 보내는 중인 건 세지 않는다
    var pendingCount: Int { pending().filter { !$0.isClaimed }.count }
    /// 지금 채점 중(직접 보내는 중)인 번역·응용 수 — "오늘 여기까지 ✂"는 이게 0일 때만
    var gradingCount: Int { pending().filter { $0.isClaimed && ["attempt", "drill_answer", "drill_free"].contains($0.kind) }.count }
    func pending(kind: String) -> [PendingOp] { pending().filter { $0.kind == kind } }
    /// 큐에서 조건에 맞는 항목을 뺀다(직접 보내는 중인 것은 두고). 다시 쓰기 진행 PUT을 DELETE 앞에서 빼는 데 쓴다 (2026-11-23)
    func dropPending(kind: String, where match: (PendingOp) -> Bool) {
        let hit = pending(kind: kind).filter { !$0.isClaimed && match($0) }
        guard !hit.isEmpty else { return }
        for op in hit { ctx.delete(op) }
        try? ctx.save()
        AppLog.shared.info("queue", "dropped \(hit.count) \(kind)")
    }
    func pendingUnclaimed(kind: String) -> [PendingOp] { pending(kind: kind).filter { !$0.isClaimed } }
    /// 임시 세션(오프라인 닫기)을 서버 세션으로 교체
    func replaceLocalSession(startedAt: Int64, with s: StudySession) {
        for x in all(CachedSession.self) where x.id.hasPrefix("local-") && x.startedAt == startedAt { ctx.delete(x) }
        ctx.insert(CachedSession(id: s.id, startedAt: s.startedAt, endedAt: s.endedAt, attempts: s.attempts, score: s.score, articles: s.articles, createdAt: s.createdAt, drills: s.drills, review: s.review)); try? ctx.save()
    }
}
