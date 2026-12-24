import SwiftUI

/// 표현 암기 끝 시험 (설계 2장 "표현 암기", goni 2026-12-24 "고급까지는 표현 쓰기 다음 맞은 것만 내 문장 쓰기, 둘 다 통과하면 습득 완료").
/// 대상은 그 암기장에서 본 모든 표현. ① 표현 쓰기(뜻 → 영어, 맞음 규칙은 표현장 시험과 같고, "그래도 알았다"는 없다) → ② 맞힌 것만 내 문장 쓰기(자유 작문 채점).
/// 한 문제마다 결과를 서버에 적으므로 중간에 나갔다 와도 남은 것부터 이어진다. 통과 판정·도장 찍기·떼기·시험 기록은 전부 서버 몫(POST quiz/results를 따로 부르지 않는다).
/// 전부 온라인 전용: 실패하면 이유를 보이고 같은 요청만 다시 시도한다. 다 풀면 암기장을 끝내고 결과를 보인다.
@MainActor
final class MemoTestModel: ObservableObject {
    enum Step { case write, sentence }        // ① 표현 쓰기 / ② 내 문장 쓰기
    enum Reveal { case right, wrong }
    @Published var memo: Memo?
    @Published var loaded = false
    @Published var finished = false           // POST finish까지 됐다
    @Published var step: Step = .write
    @Published var current: Phrase?           // nil이고 loaded면 다 풀었다
    @Published var pos = 0
    @Published var total = 0
    @Published var answer = ""
    @Published var hint = false
    @Published var revealed: Reveal?
    @Published var drill: Drill?
    @Published var result: MemoVerdict?        // 이 문제의 서버 판정(적히기 전엔 nil)
    @Published var busy = false               // 채점 중(멈추기 가능)
    @Published var saving = false             // 결과 적는 중
    @Published var err: String?
    @Published var retry: (() -> Void)?       // 결과 저장·끝내기가 실패했을 때 같은 요청 다시
    @Published var revoked: Set<String> = []  // 이번 시험에서 도장이 떨어진 표현
    private var phrases: [String: Phrase] = [:]
    private var order: [String] = []          // 섞은 순서(본 순서 그대로면 외운 게 아니라 순서를 기억한다)
    private var gradingTask: Task<Void, Never>?
    private var drillId: String?
    private var sent: String?                 // 그 drillId로 보낸 문장(고치지 않고 다시 보내면 같은 id → 서버가 중복 채점하지 않는다)

    var items: [MemoItem] { (memo?.items ?? []).filter { phrases[$0.phraseId] != nil } }
    var passed: [Phrase] { items.filter(\.passed).compactMap { phrases[$0.phraseId] } }
    var left: [Phrase] { items.filter { !$0.passed }.compactMap { phrases[$0.phraseId] } }

    func load() async {
        err = nil
        do {
            async let m = API.shared.currentMemo()
            async let ps = API.shared.phrases()
            let (memo, list) = try await (m, ps)
            phrases = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            self.memo = memo
            order = items.map(\.phraseId).shuffled()
            loaded = true
            next()
        } catch { err = error.localizedDescription }
    }
    /// 다음 문제: ① 안 푼 것 → ② 맞혔는데 문장이 남은 것 → 없으면 끝내기
    func next() {
        answer = ""; hint = false; revealed = nil; drill = nil; result = nil; err = nil; retry = nil; drillId = nil; sent = nil
        let by = Dictionary(items.map { ($0.phraseId, $0) }, uniquingKeysWith: { a, _ in a })
        if let id = order.first(where: { by[$0]?.recall == nil }) {
            step = .write; current = phrases[id]
            total = items.count; pos = items.filter { $0.recall != nil }.count + 1
        } else if let id = order.first(where: { by[$0]?.recall == true && by[$0]?.advanced == nil }) {
            step = .sentence; current = phrases[id]
            total = items.filter { $0.recall == true }.count; pos = items.filter { $0.advanced != nil }.count + 1
        } else {
            current = nil
            if memo != nil, !items.isEmpty { Task { await finish() } }
        }
    }
    func check() {
        guard let p = current, revealed == nil, !busy, !saving else { return }
        let a = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return }
        switch step {
        case .write:
            let ok = PhraseTestModel.norm(a) == PhraseTestModel.norm(p.phrase)
            revealed = ok ? .right : .wrong
            save(p, recall: ok)
        case .sentence: grade(p, a)
        }
    }
    /// 답 보기: 못 쓴 것이라 떨어짐
    func giveUp() {
        guard let p = current, revealed == nil, !busy, !saving else { return }
        revealed = .wrong
        answer = ""; save(p, recall: false)
    }
    private func grade(_ p: Phrase, _ a: String) {
        let did = (sent == a ? drillId : nil) ?? UUID().uuidString.lowercased()
        drillId = did; sent = a; busy = true; err = nil
        let body = API.DrillFreeBody(phrase: p.phrase, meaning: p.meaning, phraseId: p.id, sentenceId: p.sentenceId, answer: a, drillId: did)
        gradingTask = Task {
            do {
                let d = try await API.shared.freeDrill(body)
                guard busy, drillId == did else { return }   // 멈춤
                busy = false; drill = d
                save(p, recall: true, drillId: d.id)
            } catch {
                guard busy, drillId == did else { return }
                busy = false; err = error.localizedDescription   // 쓴 문장은 그대로. Enter로 다시 보낸다
            }
        }
    }
    func stop() {
        guard busy, let did = drillId else { return }
        busy = false; drillId = nil; sent = nil; gradingTask?.cancel(); gradingTask = nil
        AppLog.shared.info("memo", "stop", ["id": did])
        Task { await SyncManager.shared.stopDrillGrading(id: did) }
    }
    private func save(_ p: Phrase, recall: Bool, drillId: String? = nil) {
        guard let mid = memo?.id else { return }
        saving = true; err = nil; retry = nil
        Task {
            do {
                let r = try await API.shared.memoResult(mid, phraseId: p.id, recall: recall, drillId: drillId)
                saving = false
                if let i = memo?.items.firstIndex(where: { $0.phraseId == p.id }) {
                    memo?.items[i].recall = r.recall; memo?.items[i].advanced = r.advanced; memo?.items[i].passed = r.passed
                }
                Cache.shared.setPhraseMastered(id: p.id, at: r.masteredAt)
                if r.revoked { revoked.insert(p.id) }
                AppLog.shared.info("memo", "result", ["id": p.id, "recall": "\(r.recall)", "passed": "\(r.passed)", "revoked": "\(r.revoked)"])
                result = r
                if step == .sentence { revealed = r.passed ? .right : .wrong }
            } catch {
                saving = false; err = error.localizedDescription
                retry = { [weak self] in self?.save(p, recall: recall, drillId: drillId) }
            }
        }
    }
    @discardableResult
    func finish() async -> Bool {
        guard let mid = memo?.id else { return false }
        saving = true; err = nil; retry = nil
        defer { saving = false }
        do { memo = try await API.shared.finishMemo(mid); finished = true; AppLog.shared.info("memo", "finish", ["id": mid]); return true }
        catch { err = error.localizedDescription; retry = { [weak self] in Task { await self?.finish() } }; return false }
    }
}

struct MemoTestView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m = MemoTestModel()
    @ObservedObject private var session = SessionModel.shared   // 내 문장 쓰기는 세션에 세므로 공부 시작 전엔 StartGate
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                NotebookHead(tab: m.current == nil ? "암기 끝" : "\(m.pos) / \(m.total)") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.current == nil ? "표현 암기" : m.step == .write ? "① 표현 쓰기" : "② 내 문장 쓰기")
                        HStack(spacing: 14) {
                            Tiny(title: "←\u{FE0E} 표현장", size: 18) { m.stop(); dismiss() }
                            if m.current != nil, !m.busy, !m.saving {
                                Tiny(title: "시험 없이 끝내기", size: 18) { Task { if await m.finish() { dismiss() } } }.help("남은 표현은 그대로 남는다")
                            }
                        }
                    }
                }
                Paper { paper }
            }
            .padding(EdgeInsets(top: 14, leading: 10, bottom: 40, trailing: 10))
            .readableWidth()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.desk.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if !m.loaded { await m.load() }
            focused = true
            #if DEBUG
            // 화면 확인용: LBN_MEMOANSWER=right|wrong 이면 첫 문제에 답을 넣고 확인한다
            if let v = ProcessInfo.processInfo.environment["LBN_MEMOANSWER"], let p = m.current {
                m.answer = m.step == .write ? (v == "right" ? p.phrase : "keep the rate") : (v == "right" ? "The central bank decided to \(p.phrase) this quarter." : "The bank kept everything as it was.")
                m.check()
            }
            #endif
        }
        .onChange(of: m.current?.id) { _, _ in focused = true }
    }

    @ViewBuilder private var paper: some View {
        if !m.loaded {
            Entry {
                if let e = m.err { ErrorText(message: e); Tiny(title: "다시 시도 ↻\u{FE0E}") { Task { await m.load() } } } else { Text("…").pencil() }
            }
        } else if m.memo == nil {
            Entry { Text("열려 있는 암기장이 없다. 다른 기기에서 끝냈을 수 있다.").pencil() }
        } else if m.items.isEmpty {
            Entry { Text("아직 본 표현이 없다. 카드를 넘기면 본 것이 된다.").pencil() }
        } else if let p = m.current {
            question(p)
        } else {
            summary
        }
    }

    @ViewBuilder private func question(_ p: Phrase) -> some View {
        Entry(stamp: m.drill?.feedback.map { AnyView(Stamp(kind: .grade($0.grade))) } ?? AnyView(Stamp(kind: .pin))) {
            if p.isMastered { Text("습득 완료 도장이 있는 표현. 틀리면 뗀다").font(Theme.hand(18)).foregroundStyle(Theme.pencil) }
            Text(p.meaning.isEmpty ? "(뜻 없음)" : p.meaning).handLine(size: 27, color: Theme.ink)
            Text(m.step == .write ? "이 뜻의 영어 표현은?" : "이 뜻의 표현으로 내 문장 하나 (영어)").pencil()
            if m.step == .write, let t = p.sentenceText, !t.isEmpty, m.hint || m.revealed != nil {
                (m.revealed != nil ? Text(markSource(t, p.phrase)) : blankText(t, p.phrase)).enLine()
            }
            if m.revealed == nil, m.drill == nil {
                if m.step == .sentence, !session.inSession {
                    StartGate { focused = true }
                } else {
                    TextField(m.busy ? "채점 중…" : "영어로 쓰고 Enter", text: $m.answer, axis: .vertical)
                        .font(Theme.hand(22)).foregroundStyle(Theme.blueInk).tint(Theme.blueInk)
                        .modifier(RuledText(uiFont: Theme.handUI(22), lh: Theme.lh))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused).disabled(m.busy).opacity(m.busy ? 0.55 : 1)
                        .onChange(of: m.answer) { _, v in
                            if v.contains("\n") { m.answer = v.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces); m.check() }
                        }
                    if m.busy { HStack(spacing: 14) { Text("선생님이 보는 중… ✎\u{FE0E}").pencil(); Tiny(title: "멈추기 ↩\u{FE0E}") { m.stop(); focused = true } } }
                }
            } else {
                if let d = m.drill {
                    FreeDrillResult(d: d, phrase: p.phrase)
                } else if !m.answer.isEmpty {
                    if m.revealed == .right { Text("○\u{FE0E} \(m.answer)").handLine(size: 22, color: Theme.grade(.A)) }
                    else { (Text("✗\u{FE0E} ") + Text(m.answer).strikethrough(true, color: Theme.red)).handLine(size: 22, color: Theme.red) }
                }
                if let r = m.result, m.step == .sentence || !r.recall {
                    Text(r.passed ? "○\u{FE0E} 통과 · 습득 완료" : r.revoked ? "✗\u{FE0E} 떨어짐 · 습득 완료 도장을 뗐다" : "✗\u{FE0E} 떨어짐 · 표현장에 남는다").handLine(size: 22, color: r.passed ? Theme.grade(.A) : Theme.red)
                }
                Sticky(phrase: p.phrase, meaning: p.meaning, index: 0, mastered: m.result?.passed == true, note: p.note).padding(.vertical, 10)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 18) {
                if m.busy { EmptyView() }
                else if m.saving { Text("적는 중…").pencil() }
                else if let retry = m.retry { Tiny(title: "다시 시도 ↻\u{FE0E}", color: Theme.red, action: retry) }
                else if m.revealed == nil {
                    if m.step == .write, let t = p.sentenceText, !t.isEmpty, !m.hint { Tiny(title: "문장 힌트") { m.hint = true; focused = true } }
                    if m.step == .write || session.inSession { Tiny(title: "모르겠다 · 답 보기") { m.giveUp() } }
                } else if m.result != nil {
                    Tiny(title: "다음 ↵\u{FE0E}", color: m.revealed == .right ? Theme.grade(.A) : Theme.red) { m.next() }.keyboardShortcut(.return, modifiers: [])
                }
            }
            if let e = m.err { ErrorText(message: e) }
        }
        .frame(minHeight: Theme.lh).padding(.top, Theme.lh)
        .padding(.leading, Theme.paperLeft).padding(.trailing, Theme.paperRight)
    }

    private var summary: some View {
        Entry {
            ScoreLine(right: m.passed.count, total: m.items.count, sub: "습득 완료 \(m.passed.count) · 남은 것 \(m.left.count)")
            if !m.passed.isEmpty {
                Text("습득 완료").font(Theme.hand(21)).foregroundStyle(Theme.grade(.A)).padding(.top, 10)
                ForEach(m.passed) { p in line(p) }
            }
            if !m.left.isEmpty {
                Text("남은 것").font(Theme.hand(21)).foregroundStyle(Theme.red).padding(.top, 10)
                ForEach(m.left) { p in line(p, tail: m.revoked.contains(p.id) ? " · 도장 뗌" : "") }
            }
            HStack(spacing: 16) {
                if m.saving { Text("끝내는 중…").pencil() }
                else if let retry = m.retry { Tiny(title: "암기 끝 다시 시도 ↻\u{FE0E}", color: Theme.red, action: retry) }
                else if m.finished { Tiny(title: "표현장으로 →\u{FE0E}", color: Theme.red) { dismiss() } }
            }
            .padding(.top, 14)
            if let e = m.err { ErrorText(message: e) }
        }
    }
    private func line(_ p: Phrase, tail: String = "") -> some View {
        (Text(p.phrase).font(Theme.print(18)).foregroundColor(Theme.ink) + Text("  \(p.meaning)\(tail)").font(Theme.hand(20)).foregroundColor(Theme.pencil))
            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
    }
}

/// 자유 작문 채점 결과: 내 문장 → 표현 사용 여부 → 지적 → 참고 → 한마디 (표현장 시험 고급·암기 끝 시험 공용)
struct FreeDrillResult: View {
    var d: Drill
    var phrase: String
    var body: some View {
        if let fb = d.feedback {
            Text(d.answer ?? "").koLine()
            if fb.usedExpression { Text("✓\u{FE0E} \"\(phrase)\" 사용").handLine(size: 21, color: Theme.grade(.A)) }
            else { Text("✗\u{FE0E} \"\(phrase)\"를 쓰지 않았다").redpen(size: 21) }
            ForEach(Array(fb.issues.enumerated()), id: \.offset) { _, i in
                (Text(i.mine).strikethrough(true, color: Theme.red) + Text(" →\u{FE0E} \(i.better)") + Text(i.why.isEmpty ? "" : " (\(i.why))").font(Theme.hand(18)).foregroundColor(Color(hex: 0xC0565A))).redpen(size: 21)
            }
            if !fb.reference.isEmpty { (Text("참고 ").font(Theme.hand(17)) + Text(fb.referenceLine)).pencil(size: 21) }
            if !fb.note.isEmpty { Text(fb.note).pencil(size: 21) }
        }
    }
}
