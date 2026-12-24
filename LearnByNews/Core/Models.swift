import Foundation

enum Grade: String, Codable, CaseIterable, Hashable {
    case A, B, C, D, skip
    static let points: [Grade: Int] = [.A: 100, .B: 80, .C: 50, .D: 20]
}

/// 약점 갈래 (설계 16장, 2026-12-23). 왜 그렇게 읽게 됐는지(원인)로 나눈다. 목록은 고정 — 웹 `KINDS`와 같이 바꾼다
enum WeakKind: String, Codable, CaseIterable, Hashable {
    case skeleton, modifier, logic, idiom, term, lookalike, small, other
    var label: String {
        switch self {
        case .skeleton: return "문장 뼈대"; case .modifier: return "수식 범위"; case .logic: return "연결·논리"; case .idiom: return "관용구·구동사"
        case .term: return "전문 용어"; case .lookalike: return "닮은 단어·다의어"; case .small: return "작은 말"; case .other: return "기타"
        }
    }
}

struct Issue: Codable, Hashable {
    var source: String
    var mine: String
    var meaning: String
    var why: String
    var kind: WeakKind?        // 약점 갈래. 2026-12-23 뒤의 채점에만 있다(소급 분류된 옛 지적 포함). 모르는 값이면 nil

    init(source: String, mine: String, meaning: String, why: String, kind: WeakKind? = nil) { self.source = source; self.mine = mine; self.meaning = meaning; self.why = why; self.kind = kind }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        mine = try c.decodeIfPresent(String.self, forKey: .mine) ?? ""
        meaning = try c.decodeIfPresent(String.self, forKey: .meaning) ?? ""
        why = try c.decodeIfPresent(String.self, forKey: .why) ?? ""
        kind = try? c.decodeIfPresent(WeakKind.self, forKey: .kind)
    }
}

struct Expression: Codable, Hashable {
    var phrase: String
    var meaning: String
}

struct Feedback: Codable, Hashable {
    var grade: Grade
    var issues: [Issue]
    var reference: String
    var expressions: [Expression]

    init(grade: Grade, issues: [Issue], reference: String, expressions: [Expression]) { self.grade = grade; self.issues = issues; self.reference = reference; self.expressions = expressions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grade = try c.decode(Grade.self, forKey: .grade)
        issues = try c.decodeIfPresent([Issue].self, forKey: .issues) ?? []
        reference = try c.decodeIfPresent(String.self, forKey: .reference) ?? ""
        expressions = try c.decodeIfPresent([Expression].self, forKey: .expressions) ?? []
    }
}

struct Attempt: Codable, Hashable {
    var id: String?            // 서버 시도 id (2026-11-16, 잘못 눌렀다/되살리기에 쓴다). 캐시의 local- id는 서버에 없다
    var translation: String
    var grade: Grade
    var feedback: Feedback
    var createdAt: Int64
    var isVoid: Bool = false   // "잘못 눌렀다": 집계에서 빠지고 이전 시도에만 흐리게 남는다

    enum CodingKeys: String, CodingKey { case id, translation, grade, feedback, createdAt, isVoid = "void" }
    init(id: String? = nil, translation: String, grade: Grade, feedback: Feedback, createdAt: Int64, isVoid: Bool = false) {
        self.id = id; self.translation = translation; self.grade = grade; self.feedback = feedback; self.createdAt = createdAt; self.isVoid = isVoid
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        translation = try c.decode(String.self, forKey: .translation)
        grade = try c.decode(Grade.self, forKey: .grade)
        feedback = try c.decode(Feedback.self, forKey: .feedback)
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
        isVoid = (try? c.decodeIfPresent(Bool.self, forKey: .isVoid)) ?? false
    }
}

struct Sentence: Codable, Identifiable, Hashable {
    var id: String
    var idx: Int
    var paragraph: Int
    var text: String
    var attempt: Attempt?
    var history: [Attempt]

    init(id: String, idx: Int, paragraph: Int, text: String, attempt: Attempt?, history: [Attempt]) {
        self.id = id; self.idx = idx; self.paragraph = paragraph; self.text = text; self.attempt = attempt; self.history = history
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        idx = try c.decode(Int.self, forKey: .idx)
        paragraph = try c.decodeIfPresent(Int.self, forKey: .paragraph) ?? 0
        text = try c.decode(String.self, forKey: .text)
        attempt = try c.decodeIfPresent(Attempt.self, forKey: .attempt)
        history = try c.decodeIfPresent([Attempt].self, forKey: .history) ?? []
    }
}

struct Phrase: Codable, Identifiable, Hashable {
    var id: String
    var phrase: String
    var meaning: String
    var sentenceId: String
    var articleId: String
    var createdAt: Int64
    var sentenceText: String?
    var articleTitle: String?
    var backlinks: [Backlink]?
    var links: [HighlightLink]?  // 이 표현에서 엮은 것 (from_kind "phrase", 2026-11-18)
    var masteredAt: Int64?      // 습득 완료 도장 (null = 아직). 기본 숨김, 응용 출제·시험지에서 빠진다 (2026-11-18)
    var masteryLog: [MasteryLogEntry]?   // 찍기/떼기/자동 취소 기록(최신순, GET /api/phrases)
    var seq: Int?               // 붙인 순서 번호(1부터, 2026-11-18). 범위 재생·시험에 쓴다. 지워도 뒤 번호는 안 당겨진다
    var weight: Int?            // 중요도 별 0~3 (2026-11-19): 응용 출제에서 별 하나당 이틀 먼저, 시험은 같은 묶음 안에서 별 많은 것부터
    var note: String?           // 표현 내 메모 (2026-11-19 "breakout 도약이라고 해석됨")
    var explain: PhraseExplain? // 느낌 + 용법·예문 (goni 2026-12-24 표현장 카드). null이면 카드를 처음 볼 때 서버가 쓴다
    var memoLevel: Int?         // 암기 끝 시험을 통과한 횟수(용법이 이만큼 더 열린다)
    var memoAt: Int64?          // 마지막으로 통과한 때
    var stars: Int { max(0, min(3, weight ?? 0)) }
    var isMastered: Bool { masteredAt != nil }
    /// 카드에 보여 줄 용법 수: 대표 하나부터, 단계가 오를 때마다 둘씩 더(설명을 한 번에 다 받아도 여기서 자른다)
    var visibleUsages: Int { 1 + 2 * max(0, memoLevel ?? 0) }

    init(id: String, phrase: String, meaning: String, sentenceId: String, articleId: String, createdAt: Int64, sentenceText: String? = nil, articleTitle: String? = nil, backlinks: [Backlink]? = nil, masteredAt: Int64? = nil, seq: Int? = nil, weight: Int? = nil, note: String? = nil) {
        self.id = id; self.phrase = phrase; self.meaning = meaning; self.sentenceId = sentenceId; self.articleId = articleId; self.createdAt = createdAt; self.sentenceText = sentenceText; self.articleTitle = articleTitle; self.backlinks = backlinks; self.masteredAt = masteredAt; self.seq = seq; self.weight = weight; self.note = note
    }
}

/// 표현 설명 (goni 2026-12-24 "그 표현의 느낌을 잘 살리게 설명… 용법과 간단한 예문… 대표적인 것부터"). 필드가 빠져도 표현 목록 전체가 안 깨지게 느슨하게 읽는다
struct PhraseExplain: Codable, Hashable {
    var nuance: String          // 한국어 뜻이 같아 보이는 다른 표현과 무엇이 다른지 한 문단
    var usages: [PhraseUsage]   // 대표적인 것부터
    var createdAt: Int64?
    init(nuance: String, usages: [PhraseUsage], createdAt: Int64? = nil) { self.nuance = nuance; self.usages = usages; self.createdAt = createdAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nuance = (try? c.decodeIfPresent(String.self, forKey: .nuance)) ?? ""
        usages = (try? c.decodeIfPresent([PhraseUsage].self, forKey: .usages)) ?? []
        createdAt = try? c.decodeIfPresent(Int64.self, forKey: .createdAt)
    }
}
struct PhraseUsage: Codable, Hashable {
    var pattern: String         // 틀: "A weighs on B"
    var note: String            // 짧은 꼬리표: "마음", "조심"
    var example: String         // 영어 예문
    var exampleKo: String       // 우리말
    init(pattern: String, note: String = "", example: String, exampleKo: String) { self.pattern = pattern; self.note = note; self.example = example; self.exampleKo = exampleKo }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pattern = (try? c.decodeIfPresent(String.self, forKey: .pattern)) ?? ""
        note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
        example = (try? c.decodeIfPresent(String.self, forKey: .example)) ?? ""
        exampleKo = (try? c.decodeIfPresent(String.self, forKey: .exampleKo)) ?? ""
    }
}

/// 암기장 (goni 2026-12-24 "표현 암기 시작같이 시작과 끝을 마킹해서"): 시작 ▶ ~ 끝 사이에 본 표현(본 순서)과 끝 시험 결과
struct Memo: Codable, Identifiable, Hashable {
    var id: String
    var startedAt: Int64
    var endedAt: Int64?
    var items: [MemoItem]
    var resumed: Bool?          // POST start가 이미 열린 것을 돌려줬으면 true
}
struct MemoItem: Codable, Hashable {
    var phraseId: String
    var seenAt: Int64
    var recall: Bool?           // ① 표현 쓰기 (nil = 아직)
    var advanced: Bool?         // ② 내 문장 쓰기 (nil = 아직)
    var passed: Bool
    var drillId: String?
    var testedAt: Int64?
}
/// 끝 시험 결과 하나를 적은 뒤의 서버 판정
struct MemoVerdict: Codable, Hashable {
    var phraseId: String
    var recall: Bool
    var advanced: Bool?
    var passed: Bool
    var masteredAt: Int64?
    var revoked: Bool           // 있던 습득 완료 도장이 떨어졌다
    var memoLevel: Int
}

struct ReviewPattern: Codable, Hashable {
    var title: String
    var detail: String
    var kind: WeakKind?        // 약점 갈래 (2026-12-23 뒤의 총평에만)
    var before: String?        // 지난 공책에서 어땠는지 한 줄. 있으면 "또 나온 것", 비었거나 없으면 "처음 보인 것"
    var isAgain: Bool { !(before ?? "").isEmpty }

    init(title: String, detail: String, kind: WeakKind? = nil, before: String? = nil) { self.title = title; self.detail = detail; self.kind = kind; self.before = before }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        kind = try? c.decodeIfPresent(WeakKind.self, forKey: .kind)
        before = try? c.decodeIfPresent(String.self, forKey: .before)
    }
}

/// 이 공책에 들고 온 한 줄과 이번 결과 (다른 공책의 총평이 남긴 것, 설계 16장). result: caught 잡았다 · partly 반쯤 · missed 또 걸렸다 · none 나올 일이 없었다
struct ReviewCarried: Codable, Hashable {
    var line: String
    var kind: WeakKind?
    var fromTitle: String
    var fromAt: Int64
    var result: String
    var note: String
    var resultLabel: String { ["caught": "잡았다", "partly": "반쯤", "missed": "또 걸렸다", "none": "나올 일이 없었다"][result] ?? result }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        kind = try? c.decodeIfPresent(WeakKind.self, forKey: .kind)
        fromTitle = try c.decodeIfPresent(String.self, forKey: .fromTitle) ?? ""
        fromAt = try c.decodeIfPresent(Int64.self, forKey: .fromAt) ?? 0
        result = try c.decodeIfPresent(String.self, forKey: .result) ?? "none"
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
    init(line: String, kind: WeakKind?, fromTitle: String, fromAt: Int64, result: String, note: String) { self.line = line; self.kind = kind; self.fromTitle = fromTitle; self.fromAt = fromAt; self.result = result; self.note = note }
}
/// 다음 공책에 들고 갈 한 줄. pinned = 다음 공책 첫 장에 붙일지 (PUT /api/reviews/:id/carry)
struct ReviewCarry: Codable, Hashable {
    var line: String
    var kind: WeakKind?
    var pinned: Bool
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        kind = try? c.decodeIfPresent(WeakKind.self, forKey: .kind)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? true
    }
    init(line: String, kind: WeakKind?, pinned: Bool) { self.line = line; self.kind = kind; self.pinned = pinned }
}
/// 지금 들고 있는 한 줄 (GET /api/articles/:id 의 carried): 다른 공책의 가장 최근 총평이 남긴 것. 붙여 두기를 껐으면 null
struct Carried: Codable, Hashable {
    var line: String
    var kind: WeakKind?
    var fromTitle: String
    var fromAt: Int64
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        kind = try? c.decodeIfPresent(WeakKind.self, forKey: .kind)
        fromTitle = try c.decodeIfPresent(String.self, forKey: .fromTitle) ?? ""
        fromAt = try c.decodeIfPresent(Int64.self, forKey: .fromAt) ?? 0
    }
    init(line: String, kind: WeakKind?, fromTitle: String, fromAt: Int64) { self.line = line; self.kind = kind; self.fromTitle = fromTitle; self.fromAt = fromAt }
}

/// 총평의 "지난 회차와 견주어" (2026-11-23): 좋아진 점 ↑ · 나빠진 점 ↓ · 달라진 점 =. 첫 회차·옛 총평은 없거나 전부 비어 있다
struct ReviewCompare: Codable, Hashable {
    var better: [String] = []
    var worse: [String] = []
    var changed: String = ""
    var isEmpty: Bool { better.isEmpty && worse.isEmpty && changed.isEmpty }
    init(better: [String] = [], worse: [String] = [], changed: String = "") { self.better = better; self.worse = worse; self.changed = changed }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        better = (try? c.decodeIfPresent([String].self, forKey: .better)) ?? []
        worse = (try? c.decodeIfPresent([String].self, forKey: .worse)) ?? []
        changed = (try? c.decodeIfPresent(String.self, forKey: .changed)) ?? ""
    }
}

struct Review: Codable, Identifiable, Hashable {
    var id: String
    var score: Int?
    var createdAt: Int64
    var summary: String
    var patterns: [ReviewPattern]
    var praise: String
    var compare: ReviewCompare?     // 지난 회차와 견주어 (없으면 nil)
    /// 총평의 "N번" → refs[N-1] 문장 id(2026-12-09). 채점된 문장만 센 것이라 순번(idx)과 다르다. 2026-12-09 전 총평(export)엔 없음
    var refs: [String]?
    /// 이어지는 총평 (설계 16장, 2026-12-23 뒤의 총평에만): 들고 온 한 줄과 결과 · 다음 공책에 들고 갈 한 줄. 기기 캐시에는 안 남는다(오프라인엔 옛 모양)
    var carried: ReviewCarried?
    var carry: ReviewCarry?
    /// "총평 — 지난 공책에서 이어서"로 보일지: 들고 온 한 줄이 있거나 또 나온 것이 있을 때
    var isContinued: Bool { carried != nil || patterns.contains { $0.isAgain } }

    init(id: String, score: Int?, createdAt: Int64, summary: String, patterns: [ReviewPattern], praise: String, compare: ReviewCompare? = nil, refs: [String]? = nil, carried: ReviewCarried? = nil, carry: ReviewCarry? = nil) {
        self.id = id; self.score = score; self.createdAt = createdAt; self.summary = summary; self.patterns = patterns; self.praise = praise; self.compare = compare; self.refs = refs; self.carried = carried; self.carry = carry
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        score = try c.decodeIfPresent(Int.self, forKey: .score)
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        patterns = try c.decodeIfPresent([ReviewPattern].self, forKey: .patterns) ?? []
        praise = try c.decodeIfPresent(String.self, forKey: .praise) ?? ""
        compare = try? c.decodeIfPresent(ReviewCompare.self, forKey: .compare)
        refs = try? c.decodeIfPresent([String].self, forKey: .refs)
        carried = try? c.decodeIfPresent(ReviewCarried.self, forKey: .carried)
        carry = try? c.decodeIfPresent(ReviewCarry.self, forKey: .carry)
    }
}

struct ArticleSummary: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var source: String?
    var createdAt: Int64
    var sentenceCount: Int
    var doneCount: Int
    var grades: [String: Int]
    var reviewCount: Int?          // 총평 개수 = 완주 회차
    var passDone: [String]?        // 서버에 저장된 다시 쓰기 진행(제출한 문장 id). null이면 진행 중 아님

    var isDone: Bool { doneCount >= sentenceCount }
    var rounds: Int { reviewCount ?? 0 }
    func count(_ g: Grade) -> Int { grades[g.rawValue] ?? 0 }
}

struct ArticleDetail: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var source: String?
    var createdAt: Int64
    var sentences: [Sentence]
    var phrases: [Phrase]
    var reviews: [Review]
    var highlights: [Highlight]
    var drillCounts: [String: Int]     // 표현(포스트잇 phrase·형광펜 span)별 채점 끝난 응용·자유 작문 수
    var carried: Carried?              // 지금 들고 있는 한 줄 (설계 16장). 총평이 아직 없는 공책의 첫 장 맨 위에 붙는다. 캐시엔 안 남는다

    init(id: String, title: String, source: String?, createdAt: Int64, sentences: [Sentence], phrases: [Phrase], reviews: [Review], highlights: [Highlight] = [], drillCounts: [String: Int] = [:], carried: Carried? = nil) {
        self.id = id; self.title = title; self.source = source; self.createdAt = createdAt; self.sentences = sentences; self.phrases = phrases; self.reviews = reviews; self.highlights = highlights; self.drillCounts = drillCounts; self.carried = carried
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        source = try c.decodeIfPresent(String.self, forKey: .source)
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        sentences = try c.decodeIfPresent([Sentence].self, forKey: .sentences) ?? []
        phrases = try c.decodeIfPresent([Phrase].self, forKey: .phrases) ?? []
        reviews = try c.decodeIfPresent([Review].self, forKey: .reviews) ?? []
        highlights = try c.decodeIfPresent([Highlight].self, forKey: .highlights) ?? []
        drillCounts = try c.decodeIfPresent([String: Int].self, forKey: .drillCounts) ?? [:]
        carried = try? c.decodeIfPresent(Carried.self, forKey: .carried)
    }

    /// 등급 평균. 건너뜀 제외. 채점된 문장이 없으면 nil (웹 scoreOf와 동일)
    static func score(of sentences: [Sentence]) -> Int? {
        let pts = sentences.compactMap { s -> Int? in
            guard let g = s.attempt?.grade, g != .skip else { return nil }
            return Grade.points[g]
        }
        guard !pts.isEmpty else { return nil }
        return Int((Double(pts.reduce(0, +)) / Double(pts.count)).rounded())
    }
}

/// 번역 채점의 지적과 겹쳐 서버가 습득 완료를 자동 취소한 표현 (2026-11-18)
struct RevokedPhrase: Codable, Identifiable, Hashable { var id: String; var phrase: String; var note: String? }
/// 습득 완료 기록 (phrase_mastery_log): mastered | unmastered | revoked
struct MasteryLogEntry: Codable, Identifiable, Hashable {
    var id: String
    var phraseId: String?
    var action: String
    var note: String?
    var attemptId: String?
    var sentenceId: String?
    var createdAt: Int64
}

struct AttemptResult: Codable {
    var id: String?            // 서버 시도 id (잘못 눌렀다에 쓴다)
    var grade: Grade
    var issues: [Issue]
    var reference: String
    var expressions: [Expression]
    var translation: String
    var createdAt: Int64
    var phrases: [Phrase]      // 서버가 이번에 표현장에 새로 저장한 포스트잇
    var revoked: [RevokedPhrase]   // 이 번역의 지적과 겹쳐 습득 완료가 자동 취소된 표현 (큐 재전송의 duplicate 응답에는 없다)

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        grade = try c.decode(Grade.self, forKey: .grade)
        issues = try c.decodeIfPresent([Issue].self, forKey: .issues) ?? []
        reference = try c.decodeIfPresent(String.self, forKey: .reference) ?? ""
        expressions = try c.decodeIfPresent([Expression].self, forKey: .expressions) ?? []
        translation = try c.decodeIfPresent(String.self, forKey: .translation) ?? ""
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? Int64(Date().timeIntervalSince1970 * 1000)
        phrases = try c.decodeIfPresent([Phrase].self, forKey: .phrases) ?? []
        revoked = (try? c.decodeIfPresent([RevokedPhrase].self, forKey: .revoked)) ?? []
    }

    var asAttempt: Attempt {
        // Feedback은 커스텀 디코더만 있어서 JSON을 거쳐 만든다
        let fb = try! JSONDecoder.api.decode(Feedback.self, from: try! JSONEncoder.api.encode(FeedbackBody(grade: grade, issues: issues, reference: reference, expressions: expressions)))
        return Attempt(id: id, translation: translation, grade: grade, feedback: fb, createdAt: createdAt)
    }
}

struct FeedbackBody: Encodable {
    var grade: Grade; var issues: [Issue]; var reference: String; var expressions: [Expression]
}

struct QuizItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case issue, phrase, highlight }
    var key: String
    var kind: Kind
    var sentenceId: String
    var articleId: String?
    var articleTitle: String?
    var sentenceIdx: Int?
    var sentenceText: String?
    var source: String
    var mine: String?
    var meaning: String
    var why: String?
    var issuedAt: Int64?
    var lastCorrect: Bool?
    var lastAt: Int64?
    var tries: Int
    var wrong: Int
    var id: String { key }
}

/// 표현장 시험 카드 (GET /api/phrases/test, 2026-11-18): 뜻 → 영어 표현. key "pr|<id>"로 quiz_results에 기록
struct PhraseTestItem: Codable, Identifiable, Hashable {
    var id: String
    var key: String
    var phrase: String
    var meaning: String
    var seq: Int?               // 붙인 순서 번호 (범위 시험용)
    var weight: Int?            // 중요도 별 0~3
    var note: String?           // 표현 내 메모
    var masteredAt: Int64?      // 묶음(아직/습득 완료/전체)은 클라가 거른다 (2026-11-18)
    var sentenceId: String?
    var articleId: String?
    var sentenceText: String?
    var sentenceIdx: Int?
    var articleTitle: String?
    var lastCorrect: Bool?
    var lastAt: Int64?
    var tries: Int
    var wrong: Int
    // 뜻 쓰기(표현 → 뜻) 기록은 따로: key "pm|<id>" (2026-11-18)
    var mKey: String?
    var mLastCorrect: Bool?
    var mLastAt: Int64?
    var mTries: Int?
    var mWrong: Int?
    var isMastered: Bool { masteredAt != nil }
    var stars: Int { max(0, min(3, weight ?? 0)) }
    var meaningKey: String { mKey ?? "pm|\(id)" }
}

/// 세션 총평: 그 시간의 번역·응용을 모아 쓴 세 줄
struct SessionReview: Codable, Hashable {
    /// 기사별 총평 (goni 2026-11-20 "한 시간에 다른 기사도 함께 봤을 수 있으니 기사별로"): 그 시간에 둘 이상 번역했을 때만, 기사마다 하나. title = 기사 제목 그대로
    struct ByArticle: Codable, Hashable { var title: String; var summary: String; var next: String }
    var summary: String
    var keep: String
    var next: String
    var byArticle: [ByArticle]?       // 하나뿐이면 [], 예전 세션은 nil
    init(summary: String, keep: String, next: String, byArticle: [ByArticle]? = nil) { self.summary = summary; self.keep = keep; self.next = next; self.byArticle = byArticle }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        keep = try c.decodeIfPresent(String.self, forKey: .keep) ?? ""
        next = try c.decodeIfPresent(String.self, forKey: .next) ?? ""
        byArticle = try? c.decodeIfPresent([ByArticle].self, forKey: .byArticle)
    }
    /// 이 공책 몫의 기사별 총평
    func forArticle(_ title: String?) -> ByArticle? { guard let title else { return nil }; return byArticle?.first { $0.title == title } }
}

struct StudySession: Codable, Identifiable, Hashable {
    var id: String
    var startedAt: Int64
    var endedAt: Int64
    var attempts: Int          // 번역 + 응용
    var score: Int?
    var articles: [String]
    var createdAt: Int64
    var drills: Int?           // 그중 응용(써 보기·응용 탭) 수
    var review: SessionReview?
    var reviewError: String?   // POST /api/sessions 응답에만: 총평 실패 이유
    var memo: String?          // 내 메모 한 줄 (2026-11-24, PUT /api/sessions/:id/memo)

    init(id: String, startedAt: Int64, endedAt: Int64, attempts: Int, score: Int?, articles: [String], createdAt: Int64, drills: Int? = nil, review: SessionReview? = nil, reviewError: String? = nil, memo: String? = nil) {
        self.id = id; self.startedAt = startedAt; self.endedAt = endedAt; self.attempts = attempts; self.score = score; self.articles = articles; self.createdAt = createdAt; self.drills = drills; self.review = review; self.reviewError = reviewError; self.memo = memo
    }
    enum CodingKeys: String, CodingKey { case id, startedAt, endedAt, attempts, score, articles, createdAt, drills, review, reviewError, memo }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        startedAt = try c.decode(Int64.self, forKey: .startedAt)
        endedAt = try c.decode(Int64.self, forKey: .endedAt)
        attempts = try c.decodeIfPresent(Int.self, forKey: .attempts) ?? 0
        score = try c.decodeIfPresent(Int.self, forKey: .score)
        articles = try c.decodeIfPresent([String].self, forKey: .articles) ?? []
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        drills = try c.decodeIfPresent(Int.self, forKey: .drills)
        review = try? c.decodeIfPresent(SessionReview.self, forKey: .review)
        reviewError = try c.decodeIfPresent(String.self, forKey: .reviewError)
        memo = try? c.decodeIfPresent(String.self, forKey: .memo)
    }

    var minutes: Int { max(1, Int((Double(endedAt - startedAt) / 60000).rounded())) }
    /// "18문장 (응용 6)" — 응용이 0이면 괄호 생략
    var countLabel: String { "\(attempts)문장" + ((drills ?? 0) > 0 ? " (응용 \(drills!))" : "") }

    /// 웹 fmtSession과 동일: "11/6 14:03–14:40 · 37분 · 18문장 (응용 6) · 85점"
    var line: String {
        let d = Date(ms: startedAt)
        var s = "\(d.monthDay) \(Date(ms: startedAt).hm)–\(Date(ms: endedAt).hm) · \(minutes)분 · \(countLabel)"
        if let score { s += " · \(score)점" }
        return s
    }
}

struct LogAttempt: Codable, Identifiable, Hashable {
    var id: String
    var sentenceId: String
    var articleId: String
    var translation: String
    var grade: Grade
    var createdAt: Int64
    var idx: Int
    var text: String
    var title: String
    var void: Int?             // 1이면 "잘못 눌렀다" — 기록에서 통째로 뺀다 (2026-11-16)
    var isVoid: Bool { void == 1 }
}

struct LogReview: Codable, Identifiable, Hashable {
    var id: String
    var articleId: String
    var title: String
    var score: Int?
    var createdAt: Int64
    var summary: String
    var patterns: [ReviewPattern] = []     // 2026-11-23: 기록 탭에서 총평 본문("자세히"). 없으면 빈 값
    var praise: String = ""
    var compare: ReviewCompare? = nil      // 지난 회차와 견주어
    init(id: String, articleId: String, title: String, score: Int?, createdAt: Int64, summary: String, patterns: [ReviewPattern] = [], praise: String = "", compare: ReviewCompare? = nil) {
        self.id = id; self.articleId = articleId; self.title = title; self.score = score; self.createdAt = createdAt; self.summary = summary; self.patterns = patterns; self.praise = praise; self.compare = compare
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); articleId = try c.decode(String.self, forKey: .articleId)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        score = try c.decodeIfPresent(Int.self, forKey: .score); createdAt = try c.decode(Int64.self, forKey: .createdAt)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        patterns = (try? c.decodeIfPresent([ReviewPattern].self, forKey: .patterns)) ?? []
        praise = (try? c.decodeIfPresent(String.self, forKey: .praise)) ?? ""
        compare = try? c.decodeIfPresent(ReviewCompare.self, forKey: .compare)
    }
}

struct LogQuiz: Codable, Identifiable, Hashable {
    var id: String
    var key: String
    var source: String
    var correct: Bool
    var createdAt: Int64
    var kind: QuizItem.Kind
    var articleId: String?
    var title: String?

    init(id: String, key: String, source: String, correct: Bool, createdAt: Int64, kind: QuizItem.Kind, articleId: String? = nil, title: String? = nil) {
        self.id = id; self.key = key; self.source = source; self.correct = correct; self.createdAt = createdAt; self.kind = kind; self.articleId = articleId; self.title = title
    }
}

struct LogDrill: Codable, Identifiable, Hashable {
    var id: String
    var phrase: String
    var korean: String
    var kind: String?
    var isFree: Bool { kind == "free" }
    var answer: String?
    var grade: Grade?
    var usedExpression: Bool?
    var answeredAt: Int64?
    var articleId: String?
    var title: String?

    init(id: String, phrase: String, korean: String, kind: String? = nil, answer: String? = nil, grade: Grade? = nil, usedExpression: Bool? = nil, answeredAt: Int64? = nil, articleId: String? = nil, title: String? = nil) {
        self.id = id; self.phrase = phrase; self.korean = korean; self.kind = kind; self.answer = answer; self.grade = grade; self.usedExpression = usedExpression; self.answeredAt = answeredAt; self.articleId = articleId; self.title = title
    }
}

struct ActivityLog: Codable {
    var since: Int64
    var attempts: [LogAttempt]
    var sessions: [StudySession]
    var reviews: [LogReview]
    var quiz: [LogQuiz]
    var drills: [LogDrill]?

    init(since: Int64, attempts: [LogAttempt], sessions: [StudySession], reviews: [LogReview], quiz: [LogQuiz], drills: [LogDrill]? = nil) {
        self.since = since; self.attempts = attempts; self.sessions = sessions; self.reviews = reviews; self.quiz = quiz; self.drills = drills
    }
}

// MARK: - 날짜 도우미

extension Date {
    init(ms: Int64) { self.init(timeIntervalSince1970: Double(ms) / 1000) }
    var ms: Int64 { Int64(timeIntervalSince1970 * 1000) }

    var hm: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "HH:mm"
        return f.string(from: self)
    }
    var monthDay: String {
        let c = Calendar.current.dateComponents([.month, .day], from: self)
        return "\(c.month ?? 0)/\(c.day ?? 0)"
    }
    var isToday: Bool { Calendar.current.isDateInToday(self) }
    /// "11월 6일 (목)"
    var dayLabel: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 (E)"
        return f.string(from: self)
    }
    var fullLabel: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: self)
    }
}

extension JSONDecoder {
    static let api: JSONDecoder = {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d
    }()
}
extension JSONEncoder {
    static let api: JSONEncoder = {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase; return e
    }()
}


/// 서버에 저장된 다시 쓰기 진행 (GET /api/articles/:id/pass)
struct PassState: Codable, Hashable { var done: [String]; var updatedAt: Int64? }
/// 서버에 저장된 공부 세션 시작점 (GET /api/session-start)
/// 서버 시작점(GET /api/session-start). 2026-12-04 쉬는 시간: last_at(마지막 채점 시각, 없으면 null)·gap_min(설정, 기본 30)·now(서버 시각). PUT 본문은 started_at만
struct SessionStartState: Codable, Hashable { var startedAt: Int64; var lastAt: Int64? = nil; var gapMin: Int? = nil; var now: Int64? = nil }
/// GET/PUT /api/settings (2026-12-04): 쉬는 시간(분, 5~600). 서버에 하나라 기기 공통.
/// 2026-12-23: 다시 쓰기 간격 `rewrite_gap_days`(일, 1~30, 기본 3). PUT은 보낸 필드만 바꾼다(nil은 안 보낸다)
struct AppSettings: Codable, Hashable { var sessionGapMin: Int? = nil; var rewriteGapDays: Int? = nil }

// MARK: - 약점: 다시 쓰기 (설계 16장, 2026-12-23)

/// 다시 쓰기 한 번. counted = 단계가 바뀐 시도(간격 전에 또 잡은 것은 연습으로만). fresh_text가 있으면 새 문장에 쓴 것
struct RewriteTry: Codable, Hashable, Identifiable {
    var id: String
    var translation: String
    var caught: Bool
    var counted: Bool
    var note: String
    var answeredAt: Int64
    var freshText: String?
    var freshReference: String?
}
struct RewriteThen: Codable, Hashable { var attemptId: String; var translation: String; var reference: String; var issues: [Issue] }
struct RewriteFresh: Codable, Hashable { var id: String; var text: String }
/// 틀렸던 내 문장 하나 = (문장, 갈래) 한 쌍. stage 0 아직 · 1 한 번 잡음 · 2 두 번 잡음(새 문장 차례) · 3 졸업
struct RewriteItem: Codable, Hashable, Identifiable {
    var sentenceId: String
    var articleId: String
    var articleTitle: String
    var kind: WeakKind
    var text: String
    var missedAt: Int64
    var then: RewriteThen
    var stage: Int
    var dueAt: Int64?
    var tries: [RewriteTry]
    var fresh: RewriteFresh?
    var caughtAt: Int64?       // 걸린 뒤 공책에서 다시 써서 A를 받은 때. 서버가 한 번 잡음으로 친다
    var id: String { "\(sentenceId)|\(kind.rawValue)" }
    enum CodingKeys: String, CodingKey { case sentenceId, articleId, articleTitle, kind, text, missedAt, then, stage, dueAt, tries, fresh, caughtAt }
}
struct RewriteKindCount: Codable, Hashable, Identifiable {
    var kind: WeakKind
    var label: String
    var total: Int
    var due: Int
    var todo: Int
    var going: Int
    var done: Int
    var id: String { kind.rawValue }
    enum CodingKeys: String, CodingKey { case kind, label, total, due, todo, going, done }
}
/// GET /api/rewrites?kind= : kinds는 일곱 갈래 전부, items는 고른 갈래의 것만(오늘 한 것 + 차례가 된 것, 최대 40). next_at = 아직 차례가 아닌 것 중 가장 이른 차례
struct RewriteList: Codable, Hashable { var gapDays: Int; var kind: WeakKind?; var kinds: [RewriteKindCount]; var items: [RewriteItem]; var nextAt: Int64? }
struct RewriteAnswer: Codable, Hashable { var id: String; var caught: Bool; var counted: Bool; var note: String; var item: RewriteItem }

extension Int64 {
    /// 한국 날짜로 며칠째인지 (간격은 시각이 아니라 날짜로 센다 — 웹 weak.ts dayOf)
    var kstDay: Int64 { (self + 9 * 3_600_000) / 86_400_000 }
    /// "12월 17일" (한국 시간, 웹 kDay)
    var kstMonthDay: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.timeZone = TimeZone(identifier: "Asia/Seoul"); f.dateFormat = "M월 d일"
        return f.string(from: Date(ms: self))
    }
}

// MARK: - 책갈피 (서버에 하나)

struct Bookmark: Codable, Hashable {
    var articleId: String
    var sentenceId: String
    var round: Int?           // 꽂을 때의 회차(항상 적는다, 2026-11-15). null은 옛 책갈피 → 지금 회차로 본다
    var currentRound: Int?    // 그 공책의 지금 회차 = 총평 수 + 다시 쓰기 진행 중이면 1 (최소 1). GET /api/bookmark
    var createdAt: Int64?
    var articleTitle: String?
    var sentenceIdx: Int?
    var sentenceText: String?

    /// 띠에 보이는 회차. round가 없으면 지금 회차
    var shownRound: Int { round ?? currentRound ?? 1 }
    /// 지난 회차를 가리키는가 → 그 회차 열람으로 연다. 아니면 지금 공책
    var isPastRound: Bool { if let r = round, let c = currentRound { return r < c }; return false }

    /// "🔖 책갈피 · 기사 · n번째 문장 · n회차"
    var line: String { "🔖 책갈피 · \(articleTitle ?? "") · \((sentenceIdx ?? 0) + 1)번째 문장 · \(shownRound)회차" }
}

// MARK: - 형광펜

struct HighlightAnswer: Codable, Hashable {
    var meaning: String
    var why: String
    var similar: String
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meaning = try c.decodeIfPresent(String.self, forKey: .meaning) ?? ""
        why = try c.decodeIfPresent(String.self, forKey: .why) ?? ""
        similar = try c.decodeIfPresent(String.self, forKey: .similar) ?? ""
    }
    init(meaning: String, why: String, similar: String) { self.meaning = meaning; self.why = why; self.similar = similar }
}

struct Highlight: Codable, Identifiable, Hashable {
    var id: String
    var sentenceId: String
    var articleId: String
    var startWord: Int
    var endWord: Int
    var span: String
    var answer: HighlightAnswer
    var createdAt: Int64
    var note: String?          // 내 메모 (Claude 답과 별개)
    var links: [HighlightLink] = []
    var backlinks: [Backlink] = []
    var qa: [DrillQA] = []     // 형광펜 설명에 물어본 문답(2026-12-08, 오래된 순). 새로 만든 응답(/ask·/memo)엔 없음

    init(id: String, sentenceId: String, articleId: String, startWord: Int, endWord: Int, span: String, answer: HighlightAnswer, createdAt: Int64, note: String? = nil) {
        self.id = id; self.sentenceId = sentenceId; self.articleId = articleId; self.startWord = startWord; self.endWord = endWord; self.span = span; self.answer = answer; self.createdAt = createdAt; self.note = note
    }
    enum CodingKeys: String, CodingKey { case id, sentenceId, articleId, startWord, endWord, span, answer, createdAt, note, links, backlinks, qa }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sentenceId = try c.decode(String.self, forKey: .sentenceId)
        articleId = try c.decodeIfPresent(String.self, forKey: .articleId) ?? ""
        startWord = try c.decodeIfPresent(Int.self, forKey: .startWord) ?? 0
        endWord = try c.decodeIfPresent(Int.self, forKey: .endWord) ?? startWord
        span = try c.decodeIfPresent(String.self, forKey: .span) ?? ""
        answer = (try? c.decode(HighlightAnswer.self, forKey: .answer)) ?? HighlightAnswer(meaning: "", why: "", similar: "")
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note)
        links = (try? c.decodeIfPresent([HighlightLink].self, forKey: .links)) ?? []
        backlinks = (try? c.decodeIfPresent([Backlink].self, forKey: .backlinks)) ?? []
        qa = (try? c.decodeIfPresent([DrillQA].self, forKey: .qa)) ?? []
    }
    var hasAnswer: Bool { !answer.meaning.isEmpty }
}

// MARK: - 형광펜 엮기 (메모를 전에 본 형광펜/표현장 표현에 잇는다)

struct LinkTarget: Codable, Hashable { var toKind: String; var toId: String }

/// 엮을 후보 (GET /api/related)
struct Related: Codable, Identifiable, Hashable {
    var kind: String
    var id: String
    var text: String
    var note: String?
    var sentenceId: String?
    var articleId: String?
    var title: String?
    var createdAt: Int64?
    var key: String { "\(kind):\(id)" }
}

/// 이 형광펜에서 나가는 링크
struct HighlightLink: Codable, Identifiable, Hashable {
    var id: String
    var fromKind: String? = nil     // "highlight" | "phrase" (출발점 종류, 2026-11-18). fromHighlight는 그 종류의 id
    var fromHighlight: String?
    var toKind: String
    var toId: String
    var createdAt: Int64?
    var text: String?
    var sentenceId: String?
    var articleId: String?
    var title: String?
    var key: String { "\(toKind):\(toId)" }
}

/// 거꾸로 링크: 다른 형광펜이 이것을 가리킨다
struct Backlink: Codable, Identifiable, Hashable {
    var id: String
    var fromKind: String? = nil     // "highlight" | "phrase": 출발점이 표현이면 fromId/text/note는 표현 id/phrase/meaning (2026-11-18)
    var toKind: String?
    var toId: String?
    var createdAt: Int64?
    var fromId: String
    var text: String?
    var note: String?
    var sentenceId: String?
    var articleId: String?
    var title: String?
}

/// POST /api/sentences/:id/ask 응답: Highlight & {phrase}
struct AskResult: Decodable {
    var highlight: Highlight
    var phrase: Phrase?
    enum CodingKeys: String, CodingKey { case phrase }
    init(from decoder: Decoder) throws {
        highlight = try Highlight(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phrase = try c.decodeIfPresent(Phrase.self, forKey: .phrase)
    }
}

// MARK: - 응용 (표현을 거꾸로 쓰는 한→영 연습)

struct DrillIssue: Codable, Hashable {
    var mine: String
    var better: String
    var why: String
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mine = try c.decodeIfPresent(String.self, forKey: .mine) ?? ""
        better = try c.decodeIfPresent(String.self, forKey: .better) ?? ""
        why = try c.decodeIfPresent(String.self, forKey: .why) ?? ""
    }
}

struct DrillFeedback: Codable, Hashable {
    var grade: Grade
    var usedExpression: Bool
    var issues: [DrillIssue]
    var reference: String
    var referenceKo: String?     // 참고 영문의 한국어 뜻 한 줄 (예전 기록엔 없을 수 있다)
    var note: String
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grade = (try? c.decode(Grade.self, forKey: .grade)) ?? .C
        usedExpression = (try? c.decode(Bool.self, forKey: .usedExpression)) ?? (((try? c.decode(Int.self, forKey: .usedExpression)) ?? 0) != 0)
        issues = try c.decodeIfPresent([DrillIssue].self, forKey: .issues) ?? []
        reference = try c.decodeIfPresent(String.self, forKey: .reference) ?? ""
        referenceKo = try c.decodeIfPresent(String.self, forKey: .referenceKo)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
    /// "참고 영문 — 한국어 뜻"
    var referenceLine: String { reference + ((referenceKo ?? "").isEmpty ? "" : " — \(referenceKo!)") }
}

struct Drill: Codable, Identifiable, Hashable {
    var id: String
    var phraseId: String?
    var phrase: String
    var meaning: String
    var korean: String
    var createdAt: Int64
    var kind: String?          // "prompt"(한국어 문장 받아 쓰기) | "free"(자유 작문)
    var sentenceId: String?
    var isFree: Bool { kind == "free" }

    init(id: String, phraseId: String?, phrase: String, meaning: String, korean: String, createdAt: Int64, kind: String? = nil, sentenceId: String? = nil, answer: String? = nil, grade: Grade? = nil, feedback: DrillFeedback? = nil, answeredAt: Int64? = nil, reference: String? = nil) {
        self.id = id; self.phraseId = phraseId; self.phrase = phrase; self.meaning = meaning; self.korean = korean; self.createdAt = createdAt; self.kind = kind; self.sentenceId = sentenceId; self.answer = answer; self.grade = grade; self.feedback = feedback; self.answeredAt = answeredAt; self.reference = reference
    }
    enum CodingKeys: String, CodingKey { case id, phraseId, phrase, meaning, korean, createdAt, kind, sentenceId, answer, grade, feedback, answeredAt, reference, qa }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        phraseId = try c.decodeIfPresent(String.self, forKey: .phraseId)
        phrase = try c.decodeIfPresent(String.self, forKey: .phrase) ?? ""
        meaning = try c.decodeIfPresent(String.self, forKey: .meaning) ?? ""
        korean = try c.decodeIfPresent(String.self, forKey: .korean) ?? ""
        createdAt = try c.decodeIfPresent(Int64.self, forKey: .createdAt) ?? 0
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        sentenceId = try c.decodeIfPresent(String.self, forKey: .sentenceId)
        answer = try c.decodeIfPresent(String.self, forKey: .answer)
        grade = try? c.decodeIfPresent(Grade.self, forKey: .grade)
        feedback = try? c.decodeIfPresent(DrillFeedback.self, forKey: .feedback)
        answeredAt = try c.decodeIfPresent(Int64.self, forKey: .answeredAt)
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
        qa = try? c.decodeIfPresent([DrillQA].self, forKey: .qa)
    }
    var answer: String?
    var grade: Grade?
    var feedback: DrillFeedback?
    var answeredAt: Int64?
    var reference: String?
    /// 응용 결과에 바로 물어본 문답(2026-12-08, 오래된 순). 새 채점은 빈 배열, 옛 응답엔 없음
    var qa: [DrillQA]?
}

/// 응용 문답 (POST /api/drills/:id/qa). answer는 글(줄바꿈 유지, **굵게**만 해석)
struct DrillQA: Codable, Identifiable, Hashable { var id: String; var question: String; var answer: String; var createdAt: Int64? }

// MARK: - 오프라인 내보내기 (GET /api/export)

struct ExportPayload: Decodable {
    struct Article: Decodable { var id: String; var title: String; var source: String?; var createdAt: Int64 }
    struct Sentence: Decodable { var id: String; var articleId: String; var idx: Int; var paragraph: Int?; var text: String }
    struct Attempt: Decodable { var id: String; var sentenceId: String; var articleId: String; var translation: String; var grade: Grade; var feedback: Feedback; var createdAt: Int64; var void: Int? }
    struct ReviewBody: Decodable { var summary: String?; var patterns: [ReviewPattern]?; var praise: String?; var compare: ReviewCompare?; var refs: [String]? }
    struct Review: Decodable { var id: String; var articleId: String; var score: Int?; var review: ReviewBody; var createdAt: Int64 }
    struct QuizResult: Decodable {
        var id: String; var key: String; var sentenceId: String; var source: String; var correct: Bool; var createdAt: Int64
        enum CodingKeys: String, CodingKey { case id, key, sentenceId, source, correct, createdAt }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id); key = try c.decode(String.self, forKey: .key)
            sentenceId = try c.decodeIfPresent(String.self, forKey: .sentenceId) ?? ""
            source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
            if let b = try? c.decode(Bool.self, forKey: .correct) { correct = b }
            else { correct = ((try? c.decode(Int.self, forKey: .correct)) ?? 0) != 0 }
            createdAt = try c.decode(Int64.self, forKey: .createdAt)
        }
    }
    var exportedAt: Int64
    var since: Int64
    var articles: [Article]
    var sentences: [Sentence]
    var attempts: [Attempt]
    var phrases: [Phrase]
    var reviews: [Review]
    var quizResults: [QuizResult]
    var sessions: [StudySession]
    var highlights: [Highlight]?
    var bookmark: BookmarkRow?
    var drills: [Drill]?          // 푼 것만, answered_at 기준 증분
    struct BookmarkRow: Decodable { var articleId: String; var sentenceId: String; var round: Int?; var currentRound: Int?; var createdAt: Int64? }
}
