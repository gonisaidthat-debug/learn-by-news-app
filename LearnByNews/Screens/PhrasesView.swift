import SwiftUI

/// 표현장 (웹 Phrases.tsx). 기본은 카드 한 장씩 넘기기(goni 2026-12-24 "카드 한 개씩 보이고 넘기는 형태… 글씨가 작아서"), "벽"으로 바꾸면 전처럼 포스트잇 격자.
/// 습득 완료를 원클릭으로 찍는 단추는 없다(goni 2026-12-24 "표현장에서 외워야 습득 완료가 가능"). 찍힌 것을 떼는 "다시 보기 ↻"만 남는다.
/// 표현 암기: 카드 위 "표현 암기 시작 ▶" → 카드를 넘기면 봤다 ✓ → "끝내고 시험 →"(MemoTestView). 열린 암기장은 서버에 있어 기기 사이에 이어진다. 느낌·용법은 카드를 처음 볼 때 서버가 쓴다.
struct PhrasesView: View {
    /// 공책에서 "표현장 ↗"로 열 때: 이 표현으로 가서 2.4초 빨간 테두리로 비춘다(습득 완료로 숨겨져 있으면 보기 켬)
    var focusPhraseId: String? = nil
    var onClose: (() -> Void)? = nil        // 시트로 열렸을 때 "← 공책"
    @EnvironmentObject private var router: Router
    @State private var highlightId: String?
    @State private var q = ""
    @State private var list: [Phrase] = []
    @State private var flipped: String?
    @State private var err: String?
    @State private var searchTask: Task<Void, Never>?
    /// 습득 완료는 기본으로 숨긴다 (goni 2026-11-18). 보기로 바꾸면 기기에 기억
    @AppStorage("lbn_phrases_show_mastered") private var showMastered = false
    /// 카드 | 벽 (기본 카드, 기기에 기억)
    @AppStorage("lbn_phrases_layout") private var layout = "card"
    @State private var cardIndex = 0
    @State private var showTest = false     // 표현장 시험 (뜻 → 영어 표현)
    @State private var showTape = false     // 표현장 테이프 (읽어 주기)
    @State private var starredOnly = false  // "★ n": 별 붙은 것만
    @State private var notingId: String?    // 메모 입력 중인 표현
    @State private var noteText = ""
    // 표현 암기 (goni 2026-12-24)
    @State private var memo: Memo?                      // 열린 암기장
    @State private var memoLoaded = false               // 서버에서 읽기 전엔 "시작" 단추를 안 보인다
    @State private var memoBusy = false
    @State private var seenTask: Task<Void, Never>?     // 봤다 보내기는 한 줄로(본 순서가 그대로 남게)
    @State private var showMemoTest = false
    @State private var fresh = false                    // 목록이 서버 것인가(캐시엔 explain이 없어 그걸로 설명을 부르면 안 된다)
    @State private var explains: [String: PhraseExplain] = [:]
    @State private var explaining: Set<String> = []
    @State private var explainErrs: [String: String] = [:]

    private var isCard: Bool { layout != "wall" }
    private var mastered: [Phrase] { list.filter(\.isMastered) }
    /// 벽·카드 모두 번호(붙인 순서) 큰 것부터. 서버의 created_at 최신순은 같은 채점에서 함께 붙은 표현들의 순서가 임의라서
    private static func byNumber(_ xs: [Phrase]) -> [Phrase] { xs.sorted { ($0.seq ?? 0, $0.createdAt) > ($1.seq ?? 0, $1.createdAt) } }
    private var shown: [Phrase] { (showMastered || focusPhraseId != nil && list.first { $0.id == focusPhraseId }?.isMastered == true ? list : list.filter { !$0.isMastered }).filter { !starredOnly || $0.stars > 0 } }
    private var starredCount: Int { list.filter { $0.stars > 0 }.count }

    var body: some View {
        NavigationStack {
            Group {
                if isCard { cardBody } else { wallBody }
            }
            .background(Theme.desk.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $showTest) { PhraseTestView() }
            .alert("내 메모", isPresented: Binding(get: { notingId != nil }, set: { if !$0 { notingId = nil } })) {
                TextField("예: 도약이라고 해석됨", text: $noteText)
                Button("저장") { if let id = notingId { Task { await note(id, noteText) } }; notingId = nil }
                Button("취소", role: .cancel) { notingId = nil }
            } message: { Text("비우고 저장하면 지운다") }
            .navigationDestination(isPresented: $showTape) { TapeView() }
            .navigationDestination(isPresented: $showMemoTest) { MemoTestView() }
            .onChange(of: showMemoTest) { _, on in if !on { Task { await load(); await loadMemo() } } }   // 시험에서 돌아오면 도장·암기장을 다시 읽는다
            .task {
                #if DEBUG
                if ProcessInfo.processInfo.environment["LBN_SHOWMASTERED"] == "1" { showMastered = true }   // 화면 확인용
                if ProcessInfo.processInfo.environment["LBN_PHRASETEST"] == "1" { showTest = true }         // 화면 확인용: 표현장 시험으로 바로
                if ProcessInfo.processInfo.environment["LBN_TAPE"] == "1" { showTape = true }               // 화면 확인용: 테이프로 바로
                if let f = ProcessInfo.processInfo.environment["LBN_FLIP"] { flipped = f; layout = "wall" }  // 화면 확인용: 벽에서 그 표현의 뒷면
                if let l = ProcessInfo.processInfo.environment["LBN_PHRASELAYOUT"] { layout = l }          // 화면 확인용: card | wall
                #endif
                await load()
                let first = !memoLoaded
                await loadMemo()
                // 이어 보기: 열린 암기장이 있으면 아직 안 본 첫 카드부터
                if first, focusPhraseId == nil, let m = memo, !m.items.isEmpty, let i = shown.firstIndex(where: { !isSeen($0.id) }) { cardIndex = i }
                #if DEBUG
                if ProcessInfo.processInfo.environment["LBN_MEMO"] == "1", first {      // 화면 확인용: 암기를 시작하고 두 장 넘긴다
                    await startMemo(); move(to: 1); move(to: 2)
                    if ProcessInfo.processInfo.environment["LBN_MEMOBACK"] == "1" { move(to: 0) }
                }
                if ProcessInfo.processInfo.environment["LBN_MEMOTEST"] == "1" { showMemoTest = true }      // 화면 확인용: 암기 끝 시험으로 바로
                if let id = ProcessInfo.processInfo.environment["LBN_CARDAT"], let i = shown.firstIndex(where: { $0.id == id }) { cardIndex = i }   // 화면 확인용: 그 표현 카드부터
                #endif
            }
            .refreshable { await load(); await loadMemo() }
            .onChange(of: q) { _, _ in
                searchTask?.cancel()
                searchTask = Task { try? await Task.sleep(for: .milliseconds(150)); if !Task.isCancelled { cardIndex = 0; await load() } }
            }
            // 공책에서 왔으면 그 카드로 가서(벽이면 스크롤) 2.4초 강조
            .onChange(of: list.isEmpty, initial: true) { _, empty in
                guard !empty, let f = focusPhraseId, highlightId == nil, list.contains(where: { $0.id == f }) else { return }
                highlightId = f
                if let i = shown.firstIndex(where: { $0.id == f }) { cardIndex = i }
                Task { try? await Task.sleep(for: .seconds(2.7)); withAnimation { highlightId = nil } }
            }
        }
    }

    // MARK: 머리 (검색 · 카드|벽 · 시험·테이프·별 · 개수)

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let onClose { Tiny(title: "←\u{FE0E} 공책", size: 19, action: onClose).padding(.top, 4) }
            TextField("검색", text: $q)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search).onSubmit { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }   // 검색 키로도 키보드를 내린다 (goni 2026-11-24)
                .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: 0xD6CFC0)))
            if let err { ErrorText(message: err) }
            FlowLayout(spacing: 14) {
                // 카드 | 벽
                Tiny(title: "카드", color: isCard ? Theme.ink : Theme.pencil, size: 19) { withAnimation(.easeInOut(duration: 0.15)) { layout = "card" } }
                    .overlay(alignment: .bottom) { if isCard { Rectangle().fill(Theme.red).frame(height: 2) } }
                Tiny(title: "벽", color: isCard ? Theme.pencil : Theme.ink, size: 19) { withAnimation(.easeInOut(duration: 0.15)) { layout = "wall" } }
                    .overlay(alignment: .bottom) { if !isCard { Rectangle().fill(Theme.red).frame(height: 2) } }
                // 표현장 시험: 뜻을 보고 영어 표현을 떠올려 쓴다 (goni 2026-11-18 "표현장 시험 기능도 만들어줘")
                if !list.isEmpty || !mastered.isEmpty {
                    Tiny(title: "시험 보기 ✎\u{FE0E}", color: Theme.red, size: 19) { showTest = true }
                    Tiny(title: "테이프 ▶\u{FE0E}", color: Theme.red, size: 19) { showTape = true }
                    if starredCount > 0 || starredOnly {
                        Tiny(title: "★ \(starredCount)", color: starredOnly ? StarRow.yellow : Theme.pencil, size: 19) { withAnimation(.easeInOut(duration: 0.15)) { starredOnly.toggle(); cardIndex = 0 } }
                            .help("별 붙은 표현만 보기")
                    }
                }
                if !mastered.isEmpty {
                    Text("\(list.count - mastered.count)개 · 습득 완료 \(mastered.count)개").font(Theme.hand(19)).foregroundStyle(Theme.pencil)
                    Tiny(title: showMastered ? "습득 완료 숨기기" : "습득 완료도 보기", size: 19) { withAnimation(.easeInOut(duration: 0.15)) { showMastered.toggle(); cardIndex = 0 } }
                }
            }
            .padding(.top, -4)
        }
    }

    private var emptyText: String { !q.isEmpty ? "없음" : !mastered.isEmpty ? "남은 표현이 없다. 모두 습득 완료." : "아직 붙인 표현이 없다. 첨삭에서 포스트잇을 누르면 여기 붙는다." }

    // MARK: 카드 한 장씩

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            let xs = shown
            if xs.isEmpty {
                MutedText(text: emptyText)
                Spacer()
            } else {
                let i = min(cardIndex, xs.count - 1)
                memoBar(xs, i)
                CardPager(count: xs.count, index: Binding(get: { cardIndex }, set: { move(to: $0) })) { j in
                    let p = withExplain(xs[j])
                    PhraseCard(p: p, index: j, highlight: highlightId == p.id, seen: isSeen(p.id),
                               explaining: explaining.contains(p.id), explainErr: explainErrs[p.id],
                               onExplain: { explain(p) },
                               onStars: { w in Task { await weight(p, w) } },
                               onNote: { noteText = p.note ?? ""; notingId = p.id },
                               onRemove: { Task { await remove(p) } },
                               onUnmaster: { Task { await unmaster(p) } },
                               onOpenNotebook: { onClose?(); router.open(.notebook(id: p.articleId, focus: p.sentenceId, browse: true)) },
                               onTape: { TapePlayer.shared.startFrom(p); showTape = true })
                        .padding(EdgeInsets(top: 12, leading: 6, bottom: 6, trailing: 6))   // 핀·기울기·그림자가 넘기는 틀에 잘리지 않게 안쪽에 여백
                }
                // 카드에 잠깐 머물면 설명을 부른다(휙휙 넘기는 카드마다 Claude를 부르지 않게)
                .task(id: "\(xs[i].id) \(fresh)") {
                    try? await Task.sleep(for: .milliseconds(600))
                    if !Task.isCancelled, explainErrs[xs[i].id] == nil { explain(xs[i]) }
                }
                // 아래 줄: n / N · ‹ › · 순서. 오른쪽 아래는 "○ 공부 시작" 점이 있어 왼쪽에 모은다
                HStack(spacing: 18) {
                    Text("\(i + 1) / \(xs.count)").font(Theme.hand(20)).foregroundStyle(Theme.ink)
                    Tiny(title: "‹", color: i > 0 ? Theme.ink : Theme.placeholder, size: 30) { if i > 0 { withAnimation(.spring(duration: 0.32, bounce: 0.1)) { move(to: i - 1) } } }.disabled(i == 0)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Tiny(title: "›", color: i < xs.count - 1 ? Theme.ink : Theme.placeholder, size: 30) { if i < xs.count - 1 { withAnimation(.spring(duration: 0.32, bounce: 0.1)) { move(to: i + 1) } } }.disabled(i >= xs.count - 1)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    Text("최근 순").font(Theme.hand(17)).foregroundStyle(Theme.pencil)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 10, bottom: 14, trailing: 10))
        .readableWidth()
        .onChange(of: shown.count) { _, n in if cardIndex >= n { cardIndex = max(0, n - 1) } }
    }

    // MARK: 표현 암기

    private func isSeen(_ id: String) -> Bool { memo?.items.contains { $0.phraseId == id } == true }
    private func withExplain(_ p: Phrase) -> Phrase { var p = p; if p.explain == nil { p.explain = explains[p.id] }; return p }

    /// 카드 위 한 줄: 시작 전 "표현 암기 시작 ▶" / 암기 중 "본 것 n" + "끝내고 시험 →"
    @ViewBuilder private func memoBar(_ xs: [Phrase], _ i: Int) -> some View {
        if memoLoaded {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                if let m = memo {
                    Text("암기 중 · 본 것 \(m.items.count)").font(Theme.hand(22)).foregroundStyle(Theme.ink)
                    if m.items.isEmpty, xs.count > 1 { Tiny(title: "그만두기", size: 20) { Task { await endMemo() } } }
                    else { Tiny(title: "끝내고 시험 →\u{FE0E}", color: Theme.red, size: 22) { Task { await goTest(xs, i) } } }
                } else {
                    Tiny(title: "표현 암기 시작 ▶\u{FE0E}", color: Theme.red, size: 22) { Task { await startMemo() } }
                }
                Spacer(minLength: 0)
            }
            .disabled(memoBusy).opacity(memoBusy ? 0.5 : 1)
            .padding(.horizontal, 10)
        }
    }
    /// 카드 넘기기(밀기·‹ ›·방향키). 암기 중이면 떠난 카드가 "봤다"(goni "넘기면 봤다"). 검색·필터로 자리가 바뀌는 것은 넘긴 게 아니다
    private func move(to n: Int) {
        let xs = shown
        let i = min(cardIndex, xs.count - 1)   // 목록이 줄어 자리가 넘쳤으면 화면엔 맨 끝 카드가 있다
        if n != i, i >= 0 { markSeen(xs[i]) }
        cardIndex = n
    }
    private func markSeen(_ p: Phrase) {
        guard let m = memo, !isSeen(p.id), !SyncManager.isTemp(p.id) else { return }
        memo?.items.append(MemoItem(phraseId: p.id, seenAt: Date().ms, passed: false))
        let before = seenTask
        seenTask = Task {
            await before?.value
            do { try await API.shared.memoSeen(m.id, phraseId: p.id) }
            catch {
                memo?.items.removeAll { $0.phraseId == p.id }
                err = "\"\(p.phrase)\" 봤다 표시를 못 적었다: \(error.localizedDescription)"
                if (error as? APIError)?.isNetwork != true { await loadMemo() }   // 다른 기기에서 끝낸 암기장 등
            }
        }
    }
    private func loadMemo() async {
        do { memo = try await API.shared.currentMemo(); memoLoaded = true }
        catch let e as APIError where e.isNetwork { memoLoaded = false }   // 암기는 온라인 전용: 연결이 없으면 줄을 감춘다
        catch { err = error.localizedDescription }
    }
    private func startMemo() async {
        memoBusy = true; defer { memoBusy = false }
        do { let m = try await API.shared.startMemo(); memo = m; err = nil; AppLog.shared.info("memo", "start", ["id": m.id, "resumed": "\(m.resumed == true)"]) }
        catch { err = error.localizedDescription }
    }
    private func endMemo() async {
        guard let m = memo else { return }
        memoBusy = true; defer { memoBusy = false }
        do { _ = try await API.shared.finishMemo(m.id); memo = nil; err = nil } catch { err = error.localizedDescription }
    }
    /// 끝 시험으로. 맨 끝 카드는 더 넘길 수 없으니 지금 보고 있으면 본 것으로 친다. 보내던 "봤다"가 다 적힌 뒤에 연다
    private func goTest(_ xs: [Phrase], _ i: Int) async {
        memoBusy = true; defer { memoBusy = false }
        if i == xs.count - 1 { markSeen(xs[i]) }
        await seenTask?.value
        if memo?.items.isEmpty == false { showMemoTest = true }
    }
    /// 느낌·용법 받기. 카드를 떠나도 요청은 끝까지 간다(서버가 저장하므로 다음에 바로 보인다)
    private func explain(_ p: Phrase) {
        guard fresh, p.explain == nil, explains[p.id] == nil, !explaining.contains(p.id), !SyncManager.isTemp(p.id), Connectivity.shared.isOnline else { return }
        explaining.insert(p.id); explainErrs[p.id] = nil
        Task {
            do { explains[p.id] = try await API.shared.explainPhrase(p.id) }
            catch { explainErrs[p.id] = error.localizedDescription }
            explaining.remove(p.id)
        }
    }

    // MARK: 포스트잇 벽

    private var wallBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if shown.isEmpty {
                        MutedText(text: emptyText)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 18)], alignment: .leading, spacing: 22) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { i, p in
                                wallSticky(p, i).id("wall-\(p.id)")
                            }
                        }
                        .padding(.horizontal, 4).padding(.vertical, 10)
                    }
                }
                .padding(EdgeInsets(top: 14, leading: 10, bottom: 40, trailing: 10))
                .readableWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: highlightId, initial: true) { _, h in
                guard let h else { return }
                Task { try? await Task.sleep(for: .milliseconds(300)); withAnimation { proxy.scrollTo("wall-\(h)", anchor: .center) } }
            }
        }
    }

    private func wallSticky(_ p: Phrase, _ i: Int) -> some View {
        let back = flipped == p.id
        let done = p.isMastered
        return Button { withAnimation(.easeInOut(duration: 0.15)) { flipped = back ? nil : p.id } } label: {
            VStack(alignment: .leading, spacing: 4) {
                if back {
                    Text(p.sentenceText ?? "").font(Theme.hand(17)).foregroundStyle(Color(hex: 0x3B3627)).lineSpacing(-2)
                    // 엮은 것 · 다시 본 곳 (읽기만, 2026-11-18)
                    ForEach(p.links ?? []) { l in Text("↗\u{FE0E} \(l.text ?? "") · \(shorten(l.title ?? ""))").font(Theme.hand(15)).foregroundStyle(Theme.blueInk).lineLimit(1) }
                    ForEach(p.backlinks ?? []) { b in Text("←\u{FE0E} \(b.text ?? "") · \(shorten(b.title ?? ""))").font(Theme.hand(15)).foregroundStyle(Theme.pencil).lineLimit(1) }
                    // 습득 완료 기록 최근 4개: 찍음 / 도장 뗌 / 번역에서 틀려 자동 취소 (2026-11-18)
                    ForEach((p.masteryLog ?? []).prefix(4)) { e in
                        Text(Self.logLine(e)).font(Theme.hand(14)).foregroundStyle(e.action == "revoked" ? Theme.red : Theme.pencil).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(p.articleTitle ?? "").font(Theme.hand(15)).foregroundStyle(Theme.pencil)
                    // 그 문장으로 (goni 2026-11-24 "그 위치로 이동하는 버튼도 있음 좋겠어"): 공책을 열람으로 열고 그 문장을 펼친다
                    // 연필색 15로 두니 기사 제목에 묻혀 버튼인 줄 몰랐다(goni 2026-12-03 "있긴한데 잘 안보이네") → 빨간 펜 색·18 (웹 1ec8544)
                    Tiny(title: "공책에서 보기 →\u{FE0E}", color: Theme.red, size: 18) { onClose?(); router.open(.notebook(id: p.articleId, focus: p.sentenceId, browse: true)) }
                } else {
                    Text(p.phrase).font(Theme.hand(24)).fontWeight(.bold).foregroundStyle(Color(hex: 0x2A2412))
                    Text(p.meaning).font(Theme.hand(18)).foregroundStyle(Color(hex: 0x5B5440))
                    if let n = p.note, !n.isEmpty { Text("✎\u{FE0E} \(n)").font(Theme.hand(16)).foregroundStyle(Color(hex: 0x6B5D2A)) }   // 표현 내 메모
                    Spacer(minLength: 0)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(EdgeInsets(top: 30, leading: 16, bottom: 34, trailing: 16))   // 위쪽은 "#n·★★★·×" 줄, 아래쪽은 "다시 보기 ↻"·🔊 ▶ ✎ 자리
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background(back ? Theme.stickyBack : Theme.stickyColors[i % 3])
            .opacity(done ? 0.62 : 1)
            .overlay(alignment: .top) { Pin().offset(y: -6) }
            .overlay(alignment: .topLeading) { if let n = p.seq { Text("#\(n)").font(Theme.hand(14)).foregroundStyle(Theme.pencil).padding(EdgeInsets(top: 5, leading: 8, bottom: 0, trailing: 0)) } }   // 붙인 순서 번호
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 0) {
                    StarRow(stars: p.stars, size: 14) { w in Task { await weight(p, w) } }
                    Button { Task { await remove(p) } } label: { Text("×").font(.system(size: 18)).foregroundStyle(Theme.pencil).padding(8) }
                        .buttonStyle(.plain)
                }
            }
            // 아래 왼쪽: 찍힌 것만 "다시 보기 ↻"(도장 떼기). 찍는 단추는 없다(goni 2026-12-24). 아래 오른쪽: 도장
            .overlay(alignment: .bottomLeading) {
                if done {
                    Tiny(title: "다시 보기 ↻\u{FE0E}", size: 16) { Task { await unmaster(p) } }
                        .padding(EdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 0))
                }
            }
            .overlay(alignment: .bottomTrailing) { if done { MasteredStamp().padding(EdgeInsets(top: 0, leading: 0, bottom: 30, trailing: 10)) } }
            // 오른쪽 아래: 🔊 한 번 읽기 · ▶ 테이프를 여기부터 · ✎ 내 메모
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 2) {
                    SpeakIcon(text: p.phrase, size: 14, padding: EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 4))
                    Button { TapePlayer.shared.startFrom(p); showTape = true } label: { Text("▶\u{FE0E}").font(.system(size: 13)).foregroundStyle(Theme.red).padding(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)) }
                        .buttonStyle(.plain).accessibilityLabel("테이프를 여기부터")
                    Button { noteText = p.note ?? ""; notingId = p.id } label: { Text("✎\u{FE0E}").font(Theme.hand(18)).foregroundStyle(Theme.pencil).padding(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 10)) }
                        .buttonStyle(.plain).accessibilityLabel("내 메모")
                }
            }
            .overlay { if highlightId == p.id { Rectangle().strokeBorder(Theme.red, lineWidth: 3) } }   // 공책에서 왔을 때 2.4초 강조
            .shadow(color: .black.opacity(0.15), radius: 2, x: 1, y: 2)
            .rotationEffect(.degrees(Double((i * 7) % 5) - 2))
        }
        .buttonStyle(.plain)
    }

    // MARK: 동작

    private func load() async {
        if list.isEmpty || !q.isEmpty, let c = Cache.shared.phrases(q: q) { list = Self.byNumber(c); fresh = false }
        do { list = Self.byNumber(try await API.shared.phrases(q: q)); fresh = true; err = nil }
        catch let e as APIError where e.isNetwork { err = Cache.shared.isEmpty ? e.localizedDescription : nil }
        catch { err = error.localizedDescription }
    }
    static func logLine(_ e: MasteryLogEntry) -> String {
        let d = Date(ms: e.createdAt).monthDay
        switch e.action {
        case "mastered": return "✓\u{FE0E} 습득 완료 · \(d)"
        case "unmastered": return "↻\u{FE0E} 도장 뗌 · \(d)"
        default: return "⟲\u{FE0E} 취소 · \((e.note ?? "").isEmpty ? "" : (e.note! + " · "))\(d)"
        }
    }
    /// 표현 내 메모 (빈 값 = 지움)
    private func note(_ id: String, _ text: String) async {
        do {
            let saved = try await SyncManager.shared.setPhraseNote(id, note: text)
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].note = saved }
        } catch { err = error.localizedDescription }
    }
    /// 중요도 별 0~3
    private func weight(_ p: Phrase, _ w: Int) async {
        do {
            let saved = try await SyncManager.shared.setWeight(p.id, weight: w)
            if let i = list.firstIndex(where: { $0.id == p.id }) { list[i].weight = saved }
            AppLog.shared.info("phrases", "weight", ["id": p.id, "weight": "\(saved)"])
        } catch { err = error.localizedDescription }
    }
    /// 습득 완료 도장 떼기("다시 보기 ↻"). 찍는 쪽은 표현 암기 끝 시험으로만 — 원클릭 없음(goni 2026-12-24)
    private func unmaster(_ p: Phrase) async {
        do {
            let at = try await SyncManager.shared.setMastered(p.id, on: false)
            if let i = list.firstIndex(where: { $0.id == p.id }) { withAnimation(.easeInOut(duration: 0.15)) { list[i].masteredAt = at } }
            AppLog.shared.info("phrases", "unmastered", ["id": p.id])
        } catch { err = error.localizedDescription }
    }
    private func remove(_ p: Phrase) async {
        do { try await SyncManager.shared.deletePhrase(id: p.id); list.removeAll { $0.id == p.id }; AppLog.shared.info("phrases", "removed", ["id": p.id]) }
        catch { err = error.localizedDescription }
    }
}
