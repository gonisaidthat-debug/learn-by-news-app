import SwiftUI

/// 마지막 장: 점수·총평·다시 볼 문장·붙여 둔 표현 (웹 Done.tsx)
@MainActor
final class DoneModel: ObservableObject {
    let id: String
    let newReview: Bool   // 처음부터 다시 쓰기가 끝나면 기존 총평이 있어도 새로 받는다
    @Published var data: ArticleDetail?
    @Published var err: String?
    @Published var open: String? { didSet { scheduleAutoBookmark() } }
    @Published var refOpen: [String: Bool] = [:]
    private var autoBookmarkTask: Task<Void, Never>?

    /// 펼쳐 본 문장이 책갈피가 된다 (0.5초 디바운스)
    private func scheduleAutoBookmark() {
        autoBookmarkTask?.cancel()
        guard let sid = open, bookmark?.sentenceId != sid else { return }
        autoBookmarkTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, self.open == sid, self.bookmark?.sentenceId != sid else { return }
            let s = self.data?.sentences.first { $0.id == sid }
            self.bookmark = Bookmark(articleId: self.id, sentenceId: sid, round: self.bookmarkRound, currentRound: self.currentRound, createdAt: Date().ms, articleTitle: self.data?.title, sentenceIdx: s?.idx, sentenceText: s?.text)
            Cache.shared.setBookmark(self.bookmark)
            await SyncManager.shared.setBookmark(articleId: self.id, sentenceId: sid, round: self.bookmarkRound)
        }
    }
    @Published var reviewing = false
    @Published var reviewErr: String?
    @Published var showOld = false
    @Published var bookmark: Bookmark?
    /// 마지막 장에서 꽂는 책갈피의 회차 = 총평 수(최소 1). 지금 회차는 다시 쓰기 진행 중이면 +1
    var bookmarkRound: Int { max(data?.reviews.count ?? 0, 1) }
    var currentRound: Int { max((data?.reviews.count ?? 0) + (progress.map { !$0.remaining.isEmpty } ?? false ? 1 : 0), 1) }
    @Published var progress: RedoProgress?     // 저장된 다시 쓰기 진행 상태
    @Published var estimated: Int?             // 저장이 없을 때 추정한 "오늘 다시 쓴 앞쪽 문장 수"
    private var autoTried = false

    private var observer: NSObjectProtocol?
    init(id: String, newReview: Bool) {
        self.id = id; self.newReview = newReview
        observer = NotificationCenter.default.addObserver(forName: .lbnDrillGraded, object: nil, queue: .main) { [weak self] n in
            Task { @MainActor in
                guard let self, let d = n.userInfo?["drill"] as? Drill, d.answeredAt != nil else { return }
                if let sid = d.sentenceId, self.data?.sentences.contains(where: { $0.id == sid }) == true { self.bumpDrillCount(d.phrase) }
            }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func load() async {
        if data == nil, let c = Cache.shared.article(id) { data = c; progress = RedoProgress.load(id) }
        do {
            let d: ArticleDetail
            do { d = try await API.shared.article(id) }
            catch let e as APIError where e.isNetwork { if let c = Cache.shared.article(id) { d = c } else { throw e } }
            data = d
            // 다시 쓰기 진행: 서버가 진실. 서버가 null이면 로컬도 지운다(이관 안 함). 못 닿으면 로컬 진행을 쓴다
            progress = RedoProgress.load(id)
            do {
                if let server = try await API.shared.pass(id) { progress = RedoProgress.from(serverDone: server.done, sentenceIds: d.sentences.map(\.id)); progress?.save(id) }
                else { RedoProgress.clear(id); progress = nil }
            } catch { AppLog.shared.warn("done", "pass unreachable, using local: \(error.localizedDescription)", ["article": id]) }
            // 모든 문장을 덮는 진행 상태는 끝난 회차의 찌꺼기: 지우고(DELETE) 평소대로(총평 없으면 새 총평 요청) 간다.
            // "처음부터 다시 쓰기 이어서 (150/150)"를 만들지 않는다 (2026-11-23, 웹 6ebbc32와 같은 규칙)
            if let p = progress, !d.sentences.isEmpty, p.remaining.isEmpty {
                AppLog.shared.warn("done", "stale pass covers all sentences; deleting", ["article": id, "done": "\(p.done.count)"])
                RedoProgress.clear(id); progress = nil
                await SyncManager.shared.deletePass(id)
            }
            bookmark = Cache.shared.bookmark()
            if let b = try? await API.shared.bookmark() { bookmark = b; Cache.shared.setBookmark(b) }
            estimated = progress == nil ? RedoProgress.estimateRewritten(d.sentences) : nil
            // 다시 쓰기가 진행 중이면 총평을 자동 요청하지 않는다
            if progress != nil { return }
            if newReview, !autoTried {
                autoTried = true
                // 이미 있는 최신 총평이 모든 문장의 마지막 시도보다 새로우면 다시 받지 않는다 (같은 화면을 다시 열어 총평이 두 번 생긴 사고, 2026-11-23, 웹 49bef55)
                let lastAttempt = d.sentences.compactMap { $0.attempt?.createdAt }.max() ?? 0
                if let latest = d.reviews.map(\.createdAt).max(), latest > lastAttempt {
                    AppLog.shared.info("done", "review already newer than last attempt; skip", ["article": id])
                    return
                }
                await requestReview(); return
            }
            // 다 끝났는데 총평이 없으면 한 번 자동으로 받는다
            if !autoTried, d.reviews.isEmpty, d.sentences.allSatisfy({ $0.attempt != nil }), d.sentences.contains(where: { $0.attempt != nil && $0.attempt!.grade != .skip }) {
                autoTried = true
                await requestReview()
            }
        } catch { err = error.localizedDescription }
    }

    /// 들고 갈 한 줄을 다음 공책 첫 장에 붙일지 (설계 16장, PUT /api/reviews/:id/carry). 먼저 바꿔 보이고 실패하면 되돌린다. 온라인에서만
    func pinCarry(_ r: Review, _ pinned: Bool) async {
        guard let i = data?.reviews.firstIndex(where: { $0.id == r.id }), let old = data?.reviews[i].carry?.pinned else { return }
        data?.reviews[i].carry?.pinned = pinned; err = nil
        do { try await API.shared.pinCarry(r.id, pinned: pinned); AppLog.shared.info("done", "pin carry", ["review": r.id, "pinned": "\(pinned)"]) }
        catch { data?.reviews[i].carry?.pinned = old; err = error.localizedDescription }
    }

    func requestReview() async {
        guard let d = data, !reviewing else { return }
        guard Connectivity.shared.isOnline else { reviewErr = onlineOnlyMessage; return }
        reviewing = true; reviewErr = nil
        AppLog.shared.info("done", "review request", ["article": d.id])
        do {
            let r = try await API.shared.review(d.id, score: ArticleDetail.score(of: d.sentences))
            data?.reviews.insert(r, at: 0)
        } catch { reviewErr = error.localizedDescription }
        reviewing = false
    }

    /// 중요도 별 (goni 2026-11-19 "여기서 바로 중요도를 더해 줄 수 있게"): 그 문장의 같은 글자 표현(없으면 같은 글자 아무 표현)에. 표현장에 없으면 붙이고 나서 별
    func setWeight(_ sid: String, _ e: Expression, _ w: Int) async {
        guard var d = data else { return }
        var p = d.phrases.first { $0.sentenceId == sid && $0.phrase == e.phrase } ?? d.phrases.first { $0.phrase == e.phrase }
        if p == nil {
            do { let np = try await SyncManager.shared.savePhrase(e, sentenceId: sid, articleId: d.id, articleTitle: d.title, sentenceText: d.sentences.first { $0.id == sid }?.text); d.phrases.append(np); p = np }
            catch { err = error.localizedDescription; return }
        }
        guard let pid = p?.id else { return }
        do {
            let saved = try await SyncManager.shared.setWeight(pid, weight: w)
            if let i = d.phrases.firstIndex(where: { $0.id == pid }) { d.phrases[i].weight = saved }
            data = d
            AppLog.shared.info("notebook", "weight", ["phrase": pid, "weight": "\(saved)"])
        } catch { data = d; err = error.localizedDescription }
    }
    /// 표현 내 메모 (goni 2026-11-19 "breakout 도약이라고 해석됨"): 그 문장의 같은 글자 표현(없으면 같은 글자 아무 표현)에. 표현장에 없으면 붙이면서 쓴다
    func setPhraseNote(_ sid: String, _ e: Expression, _ note: String) async {
        guard var d = data else { return }
        var p = d.phrases.first { $0.sentenceId == sid && $0.phrase == e.phrase } ?? d.phrases.first { $0.phrase == e.phrase }
        if p == nil {
            guard !note.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            do { let np = try await SyncManager.shared.savePhrase(e, sentenceId: sid, articleId: d.id, articleTitle: d.title, sentenceText: d.sentences.first { $0.id == sid }?.text); d.phrases.append(np); p = np }
            catch { err = error.localizedDescription; return }
        }
        guard let pid = p?.id else { return }
        do {
            let saved = try await SyncManager.shared.setPhraseNote(pid, note: note)
            if let i = d.phrases.firstIndex(where: { $0.id == pid }) { d.phrases[i].note = saved }
            data = d
        } catch { data = d; err = error.localizedDescription }
    }
    /// 글자 단추 "붙여 둠 ✓"으로 떼기 (2026-12-08, 공책과 같음)
    func unpinPhrase(_ p: Phrase) async {
        guard var d = data else { return }
        do { try await SyncManager.shared.deletePhrase(id: p.id); d.phrases.removeAll { $0.id == p.id }; data = d; AppLog.shared.info("done", "phrase unpinned", ["id": p.id]) }
        catch { AppLog.shared.warn("done", "unpin failed: \(error.localizedDescription)") }
    }
    /// 첨삭 설명 속 따옴표 친 패턴을 표현장에(2026-12-10): 뜻이 설명에 있으면 그대로, 없으면 서버가 Claude에게. 받은 표현을 이 기사 표현에 더한다(실패는 그 줄이 보여 준다)
    func savePattern(_ sid: String, phrase: String, meaning: String?, issue: Issue) async throws {
        guard var d = data else { return }
        let p = try await SyncManager.shared.savePattern(phrase, meaning: meaning, issue: issue, sentenceId: sid, articleId: d.id, articleTitle: d.title, sentenceText: d.sentences.first { $0.id == sid }?.text)
        if !d.phrases.contains(where: { $0.id == p.id }) { d.phrases.append(p) }
        data = d
    }
    func togglePhrase(_ sid: String, _ e: Expression) async {
        guard var d = data else { return }
        do {
            if let ex = d.phrases.first(where: { $0.sentenceId == sid && $0.phrase == e.phrase }), let i = d.phrases.firstIndex(where: { $0.id == ex.id }) {
                // 붙은 포스트잇: 찍힌 도장을 떼기만("다시 보기 ↻"). 원클릭으로 찍는 건 없앴다(goni 2026-12-24 "표현장에서 외워야 습득 완료가 가능"). 지우는 건 표현장의 ×·"붙여 둠 ✓"
                guard ex.isMastered else { return }
                d.phrases[i].masteredAt = try await SyncManager.shared.setMastered(ex.id, on: false)
                AppLog.shared.info("notebook", "phrase unmastered", ["id": ex.id])
            } else {
                let p = try await SyncManager.shared.savePhrase(e, sentenceId: sid, articleId: d.id, articleTitle: d.title, sentenceText: d.sentences.first { $0.id == sid }?.text)
                d.phrases.append(p)
            }
            data = d
        } catch { err = error.localizedDescription }
    }

    func setSource(_ url: String) async {
        do { try await SyncManager.shared.setSource(id, url); data?.source = url } catch { err = error.localizedDescription }
    }

    func ask(_ sid: String, start: Int, end: Int, span: String) async throws {
        guard Connectivity.shared.isOnline else { throw APIError.server(onlineOnlyMessage) }
        let r = try await API.shared.ask(sid, startWord: start, endWord: end, span: span)
        data?.highlights.append(r.highlight); Cache.shared.upsertHighlight(r.highlight)
        if let p = r.phrase, !(data?.phrases.contains { $0.id == p.id } ?? true) { data?.phrases.append(p); Cache.shared.upsertPhrase(p) }
    }
    /// 형광펜 내 메모 (Claude 없음, 오프라인 큐 가능). links = 메모와 함께 엮을 것
    func memo(_ sid: String, start: Int, end: Int, span: String, note: String, links: [Related] = []) async throws {
        let targets = links.map { LinkTarget(toKind: $0.kind, toId: $0.id) }
        if let r = try await SyncManager.shared.memo(sentenceId: sid, articleId: id, startWord: start, endWord: end, span: span, note: note, links: targets) {
            data?.highlights.append(r.highlight)
            for l in r.highlight.links { addBacklinkLocally(from: r.highlight, link: l) }
            if let p = r.phrase, !(data?.phrases.contains { $0.id == p.id } ?? true) { data?.phrases.append(p) }
        } else if var h = Cache.shared.article(id)?.highlights.last(where: { $0.sentenceId == sid && $0.note == note }) {
            h.links = links.map { HighlightLink(id: "local-" + UUID().uuidString.lowercased(), fromHighlight: h.id, toKind: $0.kind, toId: $0.id, createdAt: Date().ms, text: $0.text, sentenceId: $0.sentenceId, articleId: $0.articleId, title: $0.title) }
            data?.highlights.append(h)
            for l in h.links { addBacklinkLocally(from: h, link: l) }
        }
    }

    // MARK: 엮기
    func related(span: String?, q: String?, excludeSentence: String?, exclude: String?) async -> [Related] {
        await SyncManager.shared.related(span: span, q: q, excludeSentence: excludeSentence, exclude: exclude)
    }
    func addLink(_ h: Highlight, _ r: Related) async {
        guard let i = data?.highlights.firstIndex(where: { $0.id == h.id }) else { return }
        if data!.highlights[i].links.contains(where: { $0.key == r.key }) { return }
        do {
            let l = try await SyncManager.shared.addLink(h.id, to: LinkTarget(toKind: r.kind, toId: r.id), candidate: r)
            data?.highlights[i].links.append(l)
            addBacklinkLocally(from: data!.highlights[i], link: l)
        } catch { err = error.localizedDescription }
    }
    func removeLink(_ h: Highlight, _ l: HighlightLink) async {
        guard let i = data?.highlights.firstIndex(where: { $0.id == h.id }) else { return }
        data?.highlights[i].links.removeAll { $0.id == l.id }
        removeBacklinkLocally(linkId: l.id, toKind: l.toKind, toId: l.toId)
        await SyncManager.shared.deleteLink(l, from: h.id)
    }
    /// 붙여 둔 표현에서 엮기 (goni 2026-11-18). 형광펜 엮기와 같은 경로(SyncManager.addLink from "phrase")
    func addPhraseLink(_ p: Phrase, _ r: Related) async {
        guard let i = data?.phrases.firstIndex(where: { $0.id == p.id }) else { return }
        if (data!.phrases[i].links ?? []).contains(where: { $0.key == r.key }) { return }
        do {
            let l = try await SyncManager.shared.addLink(from: "phrase", id: p.id, to: LinkTarget(toKind: r.kind, toId: r.id), candidate: r)
            data?.phrases[i].links = (data?.phrases[i].links ?? []) + [l]
            let sp = data!.phrases[i]
            insertBacklink(Backlink(id: l.id, fromKind: "phrase", toKind: l.toKind, toId: l.toId, createdAt: l.createdAt, fromId: sp.id, text: sp.phrase, note: sp.meaning, sentenceId: sp.sentenceId, articleId: sp.articleId, title: data?.title), toKind: l.toKind, toId: l.toId)
        } catch { err = error.localizedDescription }
    }
    func removePhraseLink(_ p: Phrase, _ l: HighlightLink) async {
        guard let i = data?.phrases.firstIndex(where: { $0.id == p.id }) else { return }
        data?.phrases[i].links?.removeAll { $0.id == l.id }
        removeBacklinkLocally(linkId: l.id, toKind: l.toKind, toId: l.toId)
        await SyncManager.shared.deleteLink(l, from: p.id)
    }
    /// 대상이 같은 공책의 형광펜/표현이면 그쪽 backlinks도 바로 넣는다
    private func addBacklinkLocally(from h: Highlight, link l: HighlightLink) {
        insertBacklink(Backlink(id: l.id, fromKind: "highlight", toKind: l.toKind, toId: l.toId, createdAt: l.createdAt, fromId: h.id, text: h.span, note: h.note, sentenceId: h.sentenceId, articleId: h.articleId, title: data?.title), toKind: l.toKind, toId: l.toId)
    }
    private func insertBacklink(_ b: Backlink, toKind: String, toId: String) {
        if toKind == "highlight", let j = data?.highlights.firstIndex(where: { $0.id == toId }) { data?.highlights[j].backlinks.append(b) }
        if toKind == "phrase", let j = data?.phrases.firstIndex(where: { $0.id == toId }) { data?.phrases[j].backlinks = (data?.phrases[j].backlinks ?? []) + [b] }
    }
    private func removeBacklinkLocally(linkId: String, toKind: String, toId: String) {
        if toKind == "highlight", let j = data?.highlights.firstIndex(where: { $0.id == toId }) { data?.highlights[j].backlinks.removeAll { $0.id == linkId } }
        if toKind == "phrase", let j = data?.phrases.firstIndex(where: { $0.id == toId }) { data?.phrases[j].backlinks?.removeAll { $0.id == linkId } }
    }
    /// 형광펜 설명에 물어보기 (2026-12-08): 온라인 전용, 문답은 그 형광펜에 저장
    func askHighlight(_ h: Highlight, _ q: String) async throws -> DrillQA { try await SyncManager.shared.askHighlight(id: h.id, question: q) }
    func deleteHighlightQA(_ h: Highlight, _ qid: String) async throws { try await SyncManager.shared.deleteHighlightQA(id: h.id, qid: qid) }
    /// 메모만 한 형광펜 설명 받기(2026-12-09): 온라인 전용, 받은 설명을 그 형광펜에 채운다(메모는 그대로)
    func explainHighlight(_ h: Highlight) async throws {
        let a = try await SyncManager.shared.explainHighlight(id: h.id)
        if let i = data?.highlights.firstIndex(where: { $0.id == h.id }) { data?.highlights[i].answer = a }
    }
    func setHighlightQA(_ h: Highlight, _ qa: [DrillQA]) { if let i = data?.highlights.firstIndex(where: { $0.id == h.id }) { data?.highlights[i].qa = qa } }
    func setNote(_ h: Highlight, _ note: String) async {
        if let i = data?.highlights.firstIndex(where: { $0.id == h.id }) { data?.highlights[i].note = note.isEmpty ? nil : note }
        await SyncManager.shared.setHighlightNote(h.id, note: note)
    }
    /// 포스트잇에서 바로 써 보기 (자유 작문). 오프라인이면 큐 → nil
    func freeDrill(_ sid: String, _ e: Expression, answer: String, drillId: String) async throws -> Drill? {
        let pid = data?.phrases.first { $0.sentenceId == sid && $0.phrase == e.phrase }?.id
        return try await SyncManager.shared.freeDrill(API.DrillFreeBody(phrase: e.phrase, meaning: e.meaning, phraseId: pid, sentenceId: sid, answer: answer, drillId: drillId))
    }
    /// "문제 내줘": 표현장에 붙어 있으면 그 표현으로 한국어 문장을 받는다. 없으면 nil
    func drillFor(_ sid: String, _ e: Expression) async throws -> Drill? {
        guard let pid = data?.phrases.first(where: { $0.sentenceId == sid && $0.phrase == e.phrase })?.id, !SyncManager.isTemp(pid) else { return nil }
        guard Connectivity.shared.isOnline else { throw APIError.server(onlineOnlyMessage) }
        return try await API.shared.nextDrill(phraseId: pid)
    }
    /// 출제형 답: 큐에 먼저 넣고 보낸다. 오프라인이거나 끊기면 nil("연결되면 채점")
    func answerDrill(_ d: Drill, _ answer: String) async throws -> Drill? {
        try await SyncManager.shared.answerDrill(d, answer: answer)
    }
    /// 써 보기 횟수 +1 (상자에서 채점이 끝났거나, 오프라인 큐의 결과가 돌아왔을 때)
    func bumpDrillCount(_ phrase: String) { data?.drillCounts[phrase, default: 0] += 1 }
    func deleteHighlight(_ h: Highlight) async {
        guard Connectivity.shared.isOnline else { err = onlineOnlyMessage; return }
        do { try await API.shared.deleteHighlight(h.id); data?.highlights.removeAll { $0.id == h.id }; Cache.shared.removeHighlight(id: h.id) }
        catch { err = error.localizedDescription }
    }

    func toggleBookmark(_ sid: String) async {
        if bookmark?.sentenceId == sid { bookmark = nil; Cache.shared.setBookmark(nil); await SyncManager.shared.clearBookmark() }
        else {
            let s = data?.sentences.first { $0.id == sid }
            bookmark = Bookmark(articleId: id, sentenceId: sid, round: bookmarkRound, currentRound: currentRound, createdAt: Date().ms, articleTitle: data?.title, sentenceIdx: s?.idx, sentenceText: s?.text)
            Cache.shared.setBookmark(bookmark)
            await SyncManager.shared.setBookmark(articleId: id, sentenceId: sid, round: bookmarkRound)
        }
    }
}

struct DoneView: View {
    var articleId: String
    var newReview: Bool = false
    @EnvironmentObject var router: Router
    @StateObject private var m: DoneModel
    @State private var phrasesSheet: String?   // "표현장 ↗": 그 표현으로 표현장을 시트로

    init(articleId: String, newReview: Bool = false) {
        self.articleId = articleId; self.newReview = newReview
        _m = StateObject(wrappedValue: DoneModel(id: articleId, newReview: newReview))
    }

    var body: some View {
        ZStack {
            Theme.desk.ignoresSafeArea()
            if let d = m.data { content(d) }
            else if let e = m.err { ErrorText(message: e).padding() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.desk, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .principal) { Text(m.data?.title ?? "").font(Theme.hand(22)).lineLimit(1) } }
        .task {
            await m.load()
            #if DEBUG
            // 화면 확인용: LBN_REVIEWING=1 이면 6초 동안 "총평 쓰는 중" 상태로 둔다
            if ProcessInfo.processInfo.environment["LBN_REVIEWING"] == "1" { m.reviewing = true; try? await Task.sleep(for: .seconds(6)); m.reviewing = false }
            #endif
        }
        .sheet(item: Binding(get: { phrasesSheet.map { PhraseRef(id: $0) } }, set: { phrasesSheet = $0?.id })) { r in
            PhrasesView(focusPhraseId: r.id, onClose: { phrasesSheet = nil }).environmentObject(router).keyboardDismissBar()
        }
    }

    private func content(_ d: ArticleDetail) -> some View {
        var counts: [Grade: Int] = [:]
        for s in d.sentences { if let g = s.attempt?.grade { counts[g, default: 0] += 1 } }
        let review = d.sentences.filter { $0.attempt != nil && ($0.attempt!.grade == .C || $0.attempt!.grade == .D) }
        let remaining = d.sentences.filter { $0.attempt == nil }.count
        let score = ArticleDetail.score(of: d.sentences)
        // 새 총평을 쓰는 동안엔 지난 총평을 자리에 두지 않는다 (goni 2026-12-03 "지난 총평이 나와있어서 이미 총평이 나왔나 착각했어", 웹 1a5e985): 지난 것은 "이전 총평 k개 보기"로 내려가고 실패하면 돌아온다
        let latest = m.reviewing ? nil : d.reviews.first
        let older = m.reviewing ? d.reviews : Array(d.reviews.dropFirst())

        return ScrollViewReader { proxy in ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                NotebookHead(tab: "마지막 장") {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(d.title).lineLimit(2)
                        SourceLink(source: d.source ?? "") { await m.setSource($0) }
                    }
                }
                Paper {
                    Entry {
                        HStack(alignment: .firstTextBaseline, spacing: 18) {
                            if let score {
                                Text("\(score)점")
                                    .font(Theme.hand(56)).foregroundStyle(Theme.red)
                                    .padding(.horizontal, 14).padding(.vertical, 2)
                                    .overlay(Ellipse().strokeBorder(Theme.red, lineWidth: 3))
                                    .rotationEffect(.degrees(-6))
                            } else {
                                Text("채점된 문장 없음").font(Theme.hand(22)).foregroundStyle(Theme.pencil)
                            }
                            FlowLayout(spacing: 14) {
                                ForEach(Grade.allCases, id: \.self) { g in
                                    if let n = counts[g], n > 0 {
                                        HStack(spacing: 4) { Stamp(kind: .grade(g), small: true); Text("×\(n)").font(Theme.hand(22)).foregroundStyle(Theme.pencil) }
                                    }
                                }
                            }
                        }
                        .frame(minHeight: Theme.lh * 2)
                        if remaining > 0 {
                            Tiny(title: "남은 \(remaining)문장 이어서 →\u{FE0E}") { router.shelfPath = [.notebook(id: d.id)] }.frame(height: Theme.lh)
                        }
                    }

                    BlankLine()
                    Entry {
                        // 들고 온 한 줄이나 또 나온 것이 있으면 "총평 — 지난 공책에서 이어서" (설계 16장)
                        Text(latest?.isContinued == true ? "총평 — 지난 공책에서 이어서" : "총평").font(Theme.print(16)).italic().foregroundStyle(Theme.pencil).modifier(RuledText(uiFont: Theme.printUI(16), lh: Theme.lh)).id("done-review")
                        if let latest { reviewBlock(latest, live: true) }
                        else if m.reviewing { Text(d.reviews.isEmpty ? "선생님이 총평 쓰는 중… ✎\u{FE0E}" : "선생님이 \(d.reviews.count + 1)회차 총평 쓰는 중… ✎\u{FE0E}").pencil() }
                        else { Text(remaining > 0 ? "다 끝나면 총평이 나온다" : "총평 없음").pencil() }
                        if let e = m.reviewErr {
                            HStack(spacing: 10) {
                                Text(e).redpen()
                                Tiny(title: "다시 시도") { Task { await m.requestReview() } }
                            }
                        }
                        // "총평 다시 받기 ↻"는 뺐다 (goni 2026-12-01 "이거는 왜 있는거야?" — 회차를 총평 개수로 세서 누르면 한 문장도 안 쓰고 회차가 올라갔다, 웹 6b1a5a4).
                        // 총평은 회차가 끝날 때만: 처음 다 끝냈을 때 자동 한 번, 처음부터 다시 쓰기를 끝냈을 때 그 회차 총평. 실패하면 위 빨간 이유 + "다시 시도"(총평이 없을 때만 나온다)
                        FlowLayout(spacing: 14) {
                            if remaining == 0, !m.reviewing {
                                if let p = m.progress {
                                    Tiny(title: "처음부터 다시 쓰기 이어서 (\(p.done.count) / \(p.ids.count)) →\u{FE0E}", color: Theme.red) { router.shelfPath = [.notebook(id: d.id)] }
                                } else {
                                    Tiny(title: "처음부터 다시 쓰기 ↻\u{FE0E}") { router.shelfPath = [.notebook(id: d.id, restartAfter: 0)] }
                                    if let n = m.estimated {
                                        Tiny(title: "오늘 다시 쓴 \(n)문장 다음부터 이어서 →\u{FE0E}") { router.shelfPath = [.notebook(id: d.id, restartAfter: n)] }
                                    }
                                }
                            }
                            if !older.isEmpty {
                                Tiny(title: "이전 총평 \(older.count)개 \(m.showOld ? "접기" : "보기")") { m.showOld.toggle() }
                            }
                        }
                        .frame(minHeight: Theme.lh)
                        if m.showOld {
                            ForEach(older) { r in
                                VStack(alignment: .leading, spacing: 0) {
                                    HStack(spacing: 6) {
                                        Text(Date(ms: r.createdAt).fullLabel).font(Theme.hand(17)).padding(.horizontal, 6).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.pencil))
                                        if let s = r.score { Text("\(s)점").font(Theme.hand(22)) }
                                    }
                                    .foregroundStyle(Theme.pencil).frame(height: Theme.lh)
                                    reviewBlock(r)
                                }
                                .padding(.leading, 12)
                                .overlay(alignment: .leading) { Line().rotation(.degrees(90)).stroke(style: StrokeStyle(lineWidth: 2, dash: [5, 4])).foregroundStyle(Theme.pencil).frame(width: 2) }
                                .opacity(0.7)
                            }
                        }
                    }

                    if !review.isEmpty {
                        BlankLine()
                        Entry { Text("다시 볼 문장").font(Theme.print(16)).italic().foregroundStyle(Theme.pencil).modifier(RuledText(uiFont: Theme.printUI(16), lh: Theme.lh)) }
                        ForEach(review) { s in
                            EntryView(
                                s: s, expanded: m.open == s.id,
                                onToggle: { m.open = m.open == s.id ? nil : s.id },
                                showRef: m.refOpen[s.id] ?? true,
                                onToggleRef: { m.refOpen[s.id] = !(m.refOpen[s.id] ?? true) },
                                savedPhrases: d.phrases.filter { $0.sentenceId == s.id },
                                onTogglePhrase: { e in Task { await m.togglePhrase(s.id, e) } },
                                onUnpinPhrase: { p in Task { await m.unpinPhrase(p) } },
                                bookmarked: m.bookmark?.sentenceId == s.id,
                                reviewTimes: d.reviews.map(\.createdAt),
                                onBookmark: { Task { await m.toggleBookmark(s.id) } },
                                highlights: d.highlights.filter { $0.sentenceId == s.id },
                                onAsk: { st, en, sp in try await m.ask(s.id, start: st, end: en, span: sp) },
                                onDeleteHighlight: { h in await m.deleteHighlight(h) },
                                onMemo: { st, en, sp, n, ls in try await m.memo(s.id, start: st, end: en, span: sp, note: n, links: ls) },
                                onNote: { h, n in await m.setNote(h, n) },
                onHighlightQA: { h, q in try await m.askHighlight(h, q) }, onDeleteHighlightQA: { h, qid in try await m.deleteHighlightQA(h, qid) }, onHighlightQAUpdate: { h, qa in m.setHighlightQA(h, qa) },
                onExplainHighlight: { h in try await m.explainHighlight(h) },
                                onRelated: { sp, q, es, ex in await m.related(span: sp, q: q, excludeSentence: es, exclude: ex) },
                                onAddLink: { h, r in await m.addLink(h, r) },
                                onRemoveLink: { h, l in await m.removeLink(h, l) },
                                onPattern: { i, t, mg in try await m.savePattern(s.id, phrase: t, meaning: mg, issue: i) },
                                onAddPhraseLink: { p, r in await m.addPhraseLink(p, r) },
                                onRemovePhraseLink: { p, l in await m.removePhraseLink(p, l) },
                                onOpenSentence: { aid, sid in openSentence(aid, sid) },
                                onFree: { e, a, did in try await m.freeDrill(s.id, e, answer: a, drillId: did) },
                                onDrillFor: { e in try await m.drillFor(s.id, e) },
                                onAnswerDrill: { d, a in try await m.answerDrill(d, a) },
                                drillCounts: d.drillCounts,
                                onDrillGraded: { ph in m.bumpDrillCount(ph) },
                                weightOf: { e in (d.phrases.first { $0.sentenceId == s.id && $0.phrase == e.phrase } ?? d.phrases.first { $0.phrase == e.phrase })?.stars ?? 0 },
                                onWeight: { e, w in await m.setWeight(s.id, e, w) },
                                noteOf: { e in (d.phrases.first { $0.sentenceId == s.id && $0.phrase == e.phrase } ?? d.phrases.first { $0.phrase == e.phrase })?.note },
                                onPhraseNote: { e, t in await m.setPhraseNote(s.id, e, t) },
                                onOpenPhrases: { pid in phrasesSheet = pid },
                                onStructure: { f in try await SyncManager.shared.structure(sentenceId: s.id, force: f) },
                                onSubStructure: { i, f in try await SyncManager.shared.subStructure(sentenceId: s.id, chunk: i, force: f) },
                                onAskSentence: { q in try await SyncManager.shared.askSentence(sentenceId: s.id, question: q) },
                                onDeleteQA: { qid in try await SyncManager.shared.deleteSentenceQA(sentenceId: s.id, qid: qid) }
                            )
                        }
                    }

                    BlankLine()
                    Entry {
                        Text("붙여 둔 표현" + (d.phrases.isEmpty ? "" : " (\(d.phrases.count))")).font(Theme.print(16)).italic().foregroundStyle(Theme.pencil).modifier(RuledText(uiFont: Theme.printUI(16), lh: Theme.lh))
                        if d.phrases.isEmpty {
                            Text("없음").handLine(size: 21, color: Theme.pencil)
                        } else {
                            FlowLayout(spacing: 14) {
                                ForEach(Array(d.phrases.enumerated()), id: \.element.id) { i, p in
                                    Sticky(phrase: p.phrase, meaning: p.meaning, index: i, mastered: p.isMastered)
                                }
                            }
                            .padding(.vertical, 10)
                        }
                    }
                    HStack(spacing: 18) {
                        Tiny(title: "←\u{FE0E} 공책 목록") { router.shelfPath = [] }
                        Tiny(title: "공책 전체 열람 →\u{FE0E}") { router.shelfPath.append(.notebook(id: d.id, browse: true)) }
                        if let e = m.err { ErrorText(message: e) }
                    }
                    .frame(minHeight: Theme.lh).padding(.top, Theme.lh)
                    .padding(.leading, Theme.paperLeft).padding(.trailing, Theme.paperRight)
                }
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 40, trailing: 10))
                .readableWidth()
            Color.clear.frame(height: 1).id("done-bottom")
        }
        .task {
            #if DEBUG
            // 화면 확인용: LBN_AUTOSCROLL=bottom|done-review 이면 1.5초 뒤 맨 아래 / 총평 머리로 (총평 아랫부분 확인용)
            if let t = ProcessInfo.processInfo.environment["LBN_AUTOSCROLL"], t == "bottom" || t == "done-review" { try? await Task.sleep(for: .seconds(1.5)); withAnimation { proxy.scrollTo(t == "bottom" ? "done-bottom" : t, anchor: t == "bottom" ? .bottom : .top) } }
            #endif
        } }
    }

    /// 엮은 문장으로 이동: 그 공책의 열람 화면(같은 공책이면 그 문장이 펼쳐진 열람)
    private func openSentence(_ aid: String, _ sid: String) {
        router.shelfPath.append(.notebook(id: aid, focus: sid, browse: true))
    }

    /// 총평 "N번" → 문장(2026-12-09): 서버 refs만 쓴다(근사 없음 — goni "맞춰", 서버가 옛 총평에도 refs를 채웠고 앱은 한 번 전체로 다시 받는다). 아직 refs가 없으면 번호는 글자 그대로
    private func reviewRefs(_ r: Review) -> ReviewRefs? {
        guard let d = m.data, let refs = r.refs else { return nil }
        return ReviewRefs(refs: refs, valid: Set(d.sentences.map(\.id)))
    }
    /// "N번" 링크가 있으면 링크 글, 없으면 글자 그대로
    private func refText(_ t: String, _ refs: ReviewRefs?, color: Color = Theme.red) -> Text { refs.map { Text($0.attributed(t, color: color)) } ?? Text(t) }
    private func patternLine(_ p: ReviewPattern, _ refs: ReviewRefs?) -> some View {
        (refText(p.title, refs).underline(true, color: Theme.red) + Text("  ") + refText(p.detail, refs)).redpen().tint(Theme.red)
    }
    /// 이어지는 총평 (설계 16장, 웹 Done.tsx ReviewBlock): 요약 → 들고 온 한 줄(+결과 도장·근거) → 또 나온 것(지난 공책 줄 + "이 갈래 다시 쓰기 →") → 처음 보인 것 → 칭찬 → 견주어 → 들고 갈 한 줄(붙여 두기 체크는 최신 총평에만).
    /// 옛 총평(carried·before가 없는 것)은 제목 줄 없이 예전 모양 그대로
    @ViewBuilder
    private func reviewBlock(_ r: Review, live: Bool = false) -> some View {
        let refs = reviewRefs(r)
        let again = r.patterns.filter { $0.isAgain }
        let first = r.patterns.filter { !$0.isAgain }
        let cont = r.carried != nil || !again.isEmpty
        Group {
            refText(r.summary, refs).redpen(size: 24).tint(Theme.red)
            if let c = r.carried {
                HStack(alignment: .firstTextBaseline, spacing: 10) { ReviewSection(title: "들고 온 한 줄"); CarryStamp(text: c.resultLabel, color: CarryStamp.color(for: c.result)).padding(.top, Theme.lh) }
                CarryNote(line: c.line, from: "\(c.fromTitle)의 총평에서 · \(c.fromAt.kstMonthDay)")
                if !c.note.isEmpty { refText(c.note, refs).redpen().tint(Theme.red) }
            }
            if !again.isEmpty { ReviewSection(title: "또 나온 것") }
            ForEach(Array(again.enumerated()), id: \.offset) { _, p in
                patternLine(p, refs)
                FlowLayout(spacing: 12, rowSpacing: 0) {
                    (Text("지난 공책  ").foregroundColor(Theme.placeholder) + Text(p.before ?? "")).handLine(size: 20, color: Theme.pencil)
                    if let k = p.kind, k != .other { Tiny(title: "이 갈래 다시 쓰기 →\u{FE0E}", color: Theme.red, size: 19) { router.openWeak(k) }.frame(height: Theme.lh) }
                }
            }
            if cont, !first.isEmpty { ReviewSection(title: "처음 보인 것") }
            ForEach(Array(first.enumerated()), id: \.offset) { _, p in patternLine(p, refs) }
            if !r.praise.isEmpty { refText(r.praise, refs, color: Theme.grade(.A)).handLine(size: 22, color: Theme.grade(.A)).tint(Theme.grade(.A)) }
            ReviewCompareView(c: r.compare, size: 22, refs: refs)   // 지난 회차와 견주어 (2026-11-23)
            if let c = r.carry {
                ReviewSection(title: "다음 공책에 들고 갈 한 줄")
                CarryNote(line: c.line, off: !c.pinned)
                FlowLayout(spacing: 20, rowSpacing: 0) {
                    if live {
                        Tiny(title: "\(c.pinned ? "☑" : "☐")\u{FE0E} 다음 공책 첫 장에 붙여 두기", color: c.pinned ? Theme.ink : Theme.pencil, size: 19) { Task { await m.pinCarry(r, !c.pinned) } }.frame(height: Theme.lh)
                    }
                    if let k = c.kind, k != .other { Tiny(title: "지금 이 갈래 다시 쓰기 →\u{FE0E}", color: Theme.red, size: 19) { router.openWeak(k) }.frame(height: Theme.lh) }
                }
            }
        }
        // "N번" 링크 → 그 문장이 펼쳐진 열람 (웹 /a/:id?s=문장id)
        .environment(\.openURL, OpenURLAction { url in
            guard let sid = ReviewRefs.url(url) else { return .systemAction }
            openSentence(articleId, sid); return .handled
        })
    }
}
