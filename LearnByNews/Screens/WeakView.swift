import SwiftUI

/// 약점 · 다시 쓰기 (설계 16장, goni 2026-12-23 "추천대로 해줘", 웹 Weak.tsx). 탭 바의 "약점" 탭(goni 2026-12-23 D안 "D로 해줘": 웹처럼 1층에. 표현장·시험지를 "표현" 탭 하나로 묶어 자리를 냈다).
/// 틀렸던 내 문장이 갈래별로 다시 온다. 한 번에 한 갈래, 그 갈래만 채점한다. 졸업 = 간격을 두고 두 번 잡고, 같은 함정이 든 새 문장에서도 잡는 것.
/// 점수·연속 기록은 없다. 온라인에서만(채점·새 문장이 Claude 호출, 목록도 서버 상태).
@MainActor
final class WeakModel: ObservableObject {
    /// 한 번에 보이는 문장 수 (웹 REWRITE_BATCH, 시안 값 — goni가 정한다)
    static let batch = 5
    @Published var list: RewriteList?
    @Published var err: String?
    @Published var loading = false
    @Published var shown = WeakModel.batch

    /// kind가 nil이면 서버가 고른다(들고 있는 한 줄의 갈래 → 차례가 가장 많은 갈래)
    func load(kind: WeakKind?) async {
        guard Connectivity.shared.isOnline else { err = onlineOnlyMessage; return }
        loading = true; err = nil
        do { list = try await API.shared.rewrites(kind: kind); shown = Self.batch }
        catch { err = error.localizedDescription }
        loading = false
    }
    /// 채점·새 문장이 끝나면 그 문장만 제자리에서 바꾸고(순서가 흔들리지 않게), 갈래별 개수만 다시 받는다
    func put(_ item: RewriteItem) {
        guard var l = list else { return }
        if let i = l.items.firstIndex(where: { $0.id == item.id }) { l.items[i] = item }
        list = l
        let k = l.kind
        Task {
            if let n = try? await API.shared.rewrites(kind: k), n.kind == k, var cur = list, cur.kind == k { cur.kinds = n.kinds; cur.nextAt = n.nextAt; list = cur }
        }
    }
    func answer(_ it: RewriteItem, _ translation: String) async throws {
        let r = try await API.shared.answerRewrite(sentenceId: it.sentenceId, kind: it.kind, translation: translation, freshId: it.fresh?.id)
        AppLog.shared.info("weak", "rewrite", ["sentence": it.sentenceId, "kind": it.kind.rawValue, "caught": "\(r.caught)", "counted": "\(r.counted)", "fresh": "\(it.fresh != nil)"])
        put(r.item)
    }
    func fresh(_ it: RewriteItem) async throws {
        let f = try await API.shared.freshRewrite(sentenceId: it.sentenceId, kind: it.kind)
        AppLog.shared.info("weak", "fresh", ["sentence": it.sentenceId, "kind": it.kind.rawValue])
        var n = it; n.fresh = f; put(n)
    }
    static func isToday(_ ms: Int64) -> Bool { ms.kstDay == Date().ms.kstDay }
    func triedToday(_ it: RewriteItem) -> Bool { it.tries.contains { Self.isToday($0.answeredAt) } }
    /// 지금 보이는 문장들과 그중 오늘 한 것 (머리줄 "오늘 n / m")
    var shownItems: [RewriteItem] { Array((list?.items ?? []).prefix(shown)) }
    var doneToday: Int { shownItems.filter { triedToday($0) }.count }
}

/// 약점 탭 화면: 머리("약점" + 한 줄 설명 + 오늘 n / m) + 공책 종이. 총평의 "이 갈래 다시 쓰기 →"가 갈래를 들고 오면(`Router.weakRequest`) 그 갈래로 다시 받는다
struct WeakView: View {
    @StateObject private var m = WeakModel()
    @EnvironmentObject private var router: Router

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    NotebookHead(tab: m.shownItems.isEmpty ? "다시 쓰기" : "오늘 \(m.doneToday) / \(m.shownItems.count)") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("약점")
                            Text("틀렸던 내 문장을 갈래별로 다시 쓴다").font(Theme.hand(17)).foregroundStyle(Theme.pencil)
                        }
                    }
                    Paper { WeakSection(m: m) }
                }
                .padding(EdgeInsets(top: 14, leading: 10, bottom: 40, trailing: 10))
                .readableWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.desk.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: router.weakRequest) { _, _ in Task { await m.load(kind: router.weakKind) } }
            .task { await m.load(kind: router.weakKind) }
            .refreshable { await m.load(kind: m.list?.kind ?? router.weakKind) }
        }
    }
}

/// 공책 종이 안 내용: 갈래 고르기 → 카드들 → "다음 n문장 →" → 갈래 집계
struct WeakSection: View {
    @ObservedObject var m: WeakModel
    @EnvironmentObject var router: Router

    var body: some View {
        if let e = m.err, m.list == nil {
            Entry {
                Text(e).redpen()
                Tiny(title: "다시 시도") { Task { await m.load(kind: router.weakKind) } }.frame(height: Theme.lh)
            }
        } else if let l = m.list {
            content(l)
        } else {
            Entry { Text("불러오는 중…").pencil() }
        }
    }

    @ViewBuilder
    private func content(_ l: RewriteList) -> some View {
        let kinds = l.kinds.filter { $0.total > 0 }
        let items = m.shownItems
        if kinds.isEmpty {
            Entry {
                Text("아직 다시 쓸 문장이 없다.").pencil()
                Text("지금부터 채점받는 문장의 빨간 펜에 갈래가 붙고, 걸린 문장이 며칠 뒤 여기로 다시 온다.").pencil()
            }
        } else {
            Entry {
                // 갈래 고르기: 문장이 있는 갈래만, 옆에 지금 차례인 문장 수(빨강). 한 번에 한 갈래
                FlowLayout(spacing: 18, rowSpacing: 0) {
                    ForEach(kinds) { k in
                        let on = k.kind == l.kind
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Tiny(title: k.label, color: on ? Theme.ink : Theme.pencil, size: 20) { Task { await m.load(kind: k.kind) } }
                            if k.due > 0 { Text("\(k.due)").font(Theme.hand(16)).foregroundStyle(Theme.red) }
                        }
                        .overlay(alignment: .bottom) { if on { Rectangle().fill(Theme.red).frame(height: 2) } }
                        .frame(height: Theme.lh)
                        .help("아직 \(k.todo) · 잡는 중 \(k.going) · 졸업 \(k.done)")
                    }
                }
                Text("틀렸던 내 문장이 며칠 뒤에 다시 온다. 이번엔 이 갈래 하나만 본다. 다른 데가 어긋나도 감점하지 않는다.").pencil(size: 20)
            }
            if items.isEmpty {
                BlankLine()
                Entry { Text("지금 차례인 문장이 없다." + (l.nextAt.map { " 다음 차례는 \($0.kstMonthDay)." } ?? "")).pencil() }
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, it in
                BlankLine()
                WeakCard(m: m, item: it, n: i + 1, gap: l.gapDays)
            }
            if l.items.count > m.shown, m.doneToday >= items.count {
                BlankLine()
                Entry { Tiny(title: "다음 \(min(WeakModel.batch, l.items.count - m.shown))문장 →\u{FE0E}", color: Theme.red) { m.shown += WeakModel.batch }.frame(height: Theme.lh) }
            }
            if let cur = l.kinds.first(where: { $0.kind == l.kind }) {
                BlankLine()
                Entry {
                    Text("이 갈래의 내 문장 \(cur.total)개 · 졸업 \(cur.done) · 잡는 중 \(cur.going) · 아직 \(cur.todo)").pencil(size: 19)
                    Text("졸업 = \(l.gapDays)일 간격으로 두 번 잡고, 같은 함정이 든 새 문장에서도 잡는 것.").pencil(size: 19)
                }
            }
            if let e = m.err { Entry { Text(e).redpen() } }
        }
    }
}

/// 카드 하나 = (문장, 갈래). 웹 Weak.tsx Card와 같은 상태 흐름:
/// 내 문장 차례(stage 0·1) → 입력 "다시 써 보기" + "채점 →" + "그때 내 번역 보기" + "어디서 걸렸더라?" → 결과("그때" 줄 그음 / "오늘" + 도장 + 빨간 펜 한 줄, 잡았을 때만 "모범") → 걸렸으면 "한 번 더 써 보기 →".
/// 새 문장 차례(stage 2 또는 받아 둔 새 문장) → "새 문장 받기 →"(Claude 호출) → 새 문장 + 입력 → 결과(졸업이면 도장 "졸업"), 걸리면 "다른 새 문장 받기 →"
struct WeakCard: View {
    @ObservedObject var m: WeakModel
    var item: RewriteItem
    var n: Int
    var gap: Int
    @EnvironmentObject var router: Router
    @State private var draft = ""
    @State private var busy: String? = nil      // "grade" | "fresh"
    @State private var err: String?
    @State private var retry = false
    @State private var peekThen = false
    @State private var peekTrap = false
    @FocusState private var focused: Bool

    var body: some View {
        let it = item
        let today = it.tries.filter { WeakModel.isToday($0.answeredAt) }
        let mine = today.last { $0.freshText == nil }          // 오늘 내 문장에 쓴 마지막 것
        let fresh = today.last { $0.freshText != nil }         // 오늘 새 문장에 쓴 마지막 것
        let freshTurn = it.stage == 2 || it.fresh != nil
        let askMine = !freshTurn && it.stage < 3 && (mine == nil || retry)
        let ago = Date().ms.kstDay - it.missedAt.kstDay
        let traps = it.then.issues.filter { $0.kind == it.kind }
        Entry {
            // 머리: n · 공책 제목(누르면 그 문장이 펼쳐진 열람) · 걸린 날 · n일 만에 다시
            FlowLayout(spacing: 0, rowSpacing: 0) {
                Text("\(n) · ").pencil(size: 19)
                Tiny(title: it.articleTitle, color: Theme.pencil, size: 19) { router.open(.notebook(id: it.articleId, focus: it.sentenceId, browse: true)) }.frame(height: Theme.lh)
                Text(" · \(it.missedAt.kstMonthDay)에 걸림" + (ago > 0 ? " · \(ago)일 만에 다시" : "")).pencil(size: 19)
            }
            Text(it.text).font(Theme.print(16)).foregroundStyle(freshTurn || fresh != nil ? Theme.pencil : Theme.ink).modifier(RuledText(uiFont: Theme.printUI(16), lh: Theme.lh))
            if let mine, !askMine {
                thenLine(it.then.translation)
                result(mine, reference: it.then.reference, it)
                if !mine.caught, it.stage == 0 { Tiny(title: "한 번 더 써 보기 →\u{FE0E}", color: Theme.red) { retry = true; focused = true }.frame(height: Theme.lh) }
                if mine.caught, !mine.counted { Text("간격(\(gap)일) 전이라 연습으로만 남는다.").pencil(size: 19) }
            }
            if askMine { input(it, traps: traps, freshTurn: false) }
            if freshTurn || fresh != nil {
                Text("두 번 잡았다. 같은 함정이 든 새 문장에서도 잡으면 졸업.").pencil()
                if let f = it.fresh {
                    Text(f.text).enLine()
                    input(it, traps: traps, freshTurn: true)
                } else {
                    if let fresh {
                        Text(fresh.freshText ?? "").enLine()
                        result(fresh, reference: fresh.freshReference, it)
                    }
                    if it.stage == 2 {
                        if busy == "fresh" { Text("새 문장 만드는 중… ✎\u{FE0E}").pencil() }
                        else { Tiny(title: fresh != nil ? "다른 새 문장 받기 →\u{FE0E}" : "새 문장 받기 →\u{FE0E}", color: Theme.red) { Task { await getFresh(it) } }.frame(height: Theme.lh) }
                    }
                }
            }
            if let ca = it.caughtAt, it.stage == 1, !it.tries.contains(where: { $0.caught && $0.counted }), today.isEmpty {
                Text("\(ca.kstMonthDay)에 공책에서 다시 써서 맞혔다. 한 번 잡은 것으로 친다.").pencil(size: 19)
            }
            if !today.isEmpty { steps(it) }
            if let err { Text(err).redpen() }
        }
        .task {
            #if DEBUG
            // 화면 확인용: LBN_AUTOREWRITE=ok|miss[:<n>] 이면 n번째(기본 1) 카드에 그때의 모범(ok)/그때 번역(miss)을 넣고 바로 채점한다. LBN_AUTOFRESH=1 이면 새 문장 차례인 첫 카드의 "새 문장 받기"를 누른다
            if let v = ProcessInfo.processInfo.environment["LBN_AUTOREWRITE"] {
                let p = v.split(separator: ":").map(String.init)
                if (p.count > 1 ? Int(p[1]) : 1) == n, askMine || it.fresh != nil { draft = p[0] == "ok" ? it.then.reference : it.then.translation; await submit(it) }
            }
            if ProcessInfo.processInfo.environment["LBN_AUTOFRESH"] != nil, it.stage == 2, it.fresh == nil, n == 1 { await getFresh(it) }
            #endif
        }
    }

    @ViewBuilder
    private func input(_ it: RewriteItem, traps: [Issue], freshTurn: Bool) -> some View {
        TextField(busy == "grade" ? "이 갈래만 보는 중…" : "다시 써 보기", text: $draft, axis: .vertical)
            .font(Theme.hand(22)).foregroundStyle(Theme.blueInk).tint(Theme.blueInk)
            .modifier(RuledText(uiFont: Theme.handUI(22), lh: Theme.lh))
            .autocorrectionDisabled().focused($focused).disabled(busy != nil)
            .onChange(of: draft) { _, v in
                // 한글 조합 중 Return은 줄바꿈이 안 들어온다 → 줄바꿈이 들어온 뒤에만 제출 (응용과 같다)
                if v.contains("\n") { draft = v.replacingOccurrences(of: "\n", with: " "); Task { await submit(it) } }
            }
        FlowLayout(spacing: 20, rowSpacing: 0) {
            if busy == "grade" { Text("이 갈래만 보는 중… ✎\u{FE0E}").pencil() }
            else { Tiny(title: "채점 →\u{FE0E}", color: draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.placeholder : Theme.red) { Task { await submit(it) } }.frame(height: Theme.lh) }
            if !freshTurn { Tiny(title: "그때 내 번역 \(peekThen ? "덮기" : "보기")") { peekThen.toggle() }.frame(height: Theme.lh) }
            if !freshTurn, !traps.isEmpty { Tiny(title: "어디서 걸렸더라?") { peekTrap.toggle() }.frame(height: Theme.lh) }
        }
        if !freshTurn, peekThen { thenLine(it.then.translation) }
        if !freshTurn, peekTrap {
            // 걸린 구간만 알려 준다 (뜻은 안 보여 준다)
            ForEach(Array(traps.enumerated()), id: \.offset) { _, i in Text(i.source).underline(true, color: Theme.red).redpen() }
        }
    }

    private func thenLine(_ t: String) -> some View {
        (Text("그때  ").foregroundColor(Theme.placeholder) + Text(t).strikethrough(true, color: Theme.red)).handLine(size: 22, color: Theme.pencil)
    }

    @ViewBuilder
    private func result(_ t: RewriteTry, reference: String?, _ it: RewriteItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            (Text("오늘  ").foregroundColor(Theme.placeholder) + Text(t.translation)).koLine()
            CarryStamp(text: t.freshText != nil && t.caught && it.stage == 3 ? "졸업" : t.caught ? "잡았다" : "또 걸렸다", color: t.caught ? Theme.grade(.A) : Theme.red)
        }
        if !t.note.isEmpty { Text(t.note).redpen() }
        // 걸렸을 때는 모범을 보여 주지 않는다: 보고 베끼면 잡은 것이 아니다
        if t.caught, let reference, !reference.isEmpty { (Text("모범  ").foregroundColor(Theme.placeholder) + Text(reference)).pencil() }
    }

    /// 단계 줄: 한 번 잡음 → n일 뒤 한 번 더 (날짜부터) → 새 문장에서도 잡으면 졸업. 지난 단계는 초록
    private func steps(_ it: RewriteItem) -> some View {
        let c: (Bool) -> Color = { $0 ? Theme.grade(.A) : Theme.pencil }
        let due = it.stage == 1 ? (it.dueAt.map { " (\($0.kstMonthDay)부터)" } ?? "") : ""
        return (Text("한 번 잡음").foregroundColor(c(it.stage >= 1)) + Text(" →\u{FE0E} ") + Text("\(gap)일 뒤 한 번 더\(due)").foregroundColor(c(it.stage >= 2)) + Text(" →\u{FE0E} ") + Text("새 문장에서도 잡으면 졸업").foregroundColor(c(it.stage >= 3)))
            .handLine(size: 19, color: Theme.pencil)
    }

    private func submit(_ it: RewriteItem) async {
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, busy == nil else { return }
        guard Connectivity.shared.isOnline else { err = onlineOnlyMessage; return }
        busy = "grade"; err = nil
        do { try await m.answer(it, t); draft = ""; retry = false }
        catch { err = error.localizedDescription }
        busy = nil
    }
    private func getFresh(_ it: RewriteItem) async {
        guard busy == nil else { return }
        guard Connectivity.shared.isOnline else { err = onlineOnlyMessage; return }
        busy = "fresh"; err = nil
        do { try await m.fresh(it); focused = true }
        catch { err = error.localizedDescription }
        busy = nil
    }
}
