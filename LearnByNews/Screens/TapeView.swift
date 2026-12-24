import SwiftUI

/// 표현장 테이프 화면 (웹 /phrases/tape): 목록(지금 읽는 줄 빨갛게) + ⏮ ▶/⏸ ⏭ + 묶음·순서·속도·사이·반복·원문 설정. 재생은 TapePlayer.shared(화면을 떠나도 계속)
struct TapeView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var t = TapePlayer.shared
    @State private var articlePickOpen = false   // 기사 고르는 목록 열림

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    NotebookHead(tab: t.items.isEmpty ? "0" : "\(t.index + 1) / \(t.items.count)") {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text("표현장 테이프")
                                Tiny(title: "←\u{FE0E} 표현장", size: 17) { dismiss() }
                            }
                            HStack(spacing: 10) {
                                ForEach(TapePlayer.Bucket.allCases, id: \.self) { b in
                                    let label = b == .pending ? "아직 \(t.pendingCount)" : b == .mastered ? "습득 완료 \(t.masteredCount)" : "전체"
                                    Tiny(title: label, color: t.bucket == b ? Theme.ink : Theme.pencil, size: 19) { t.set(bucket: b) }
                                        .overlay(alignment: .bottom) { if t.bucket == b { Rectangle().fill(Theme.red).frame(height: 2) } }
                                }
                            }
                        }
                    }
                    RangePick(range: Binding(get: { t.range }, set: { t.set(range: $0) }), max: t.maxSeq).padding(.horizontal, 4).padding(.bottom, 6)
                    HStack(spacing: 10) {   // 별 개수 이상 필터
                        ForEach(0...3, id: \.self) { n in
                            let label = n == 0 ? "별 전부" : String(repeating: "★", count: n) + (n < 3 ? "+" : "") + " \(t.starCount(n))"
                            Tiny(title: label, color: t.minStars == n ? (n > 0 ? StarRow.yellow : Theme.ink) : Theme.pencil, size: 18) { t.set(minStars: n) }
                                .overlay(alignment: .bottom) { if t.minStars == n { Rectangle().fill(Theme.red).frame(height: 2) } }
                        }
                    }
                    .padding(.horizontal, 4).padding(.bottom, 8)
                    articlePick.padding(.horizontal, 4).padding(.bottom, 8)
                    controls.padding(.bottom, 6)
                    if let p = t.current {
                        // 듣다가 도장 떼기만(목록 순서는 그대로, 표시만 바뀐다). 찍는 단추는 없다 — 표현장에서 외워야(goni 2026-12-24)
                        HStack(spacing: 14) {
                            if p.isMastered {
                                Tiny(title: "다시 보기 ↻\u{FE0E}", color: Theme.pencil, size: 18) { Task { await t.toggleMastered(p) } }
                                    .keyboardShortcut("m", modifiers: [])
                                MasteredStamp().scaleEffect(0.85)
                            }
                            Spacer(minLength: 0)
                            StarRow(stars: p.stars, size: 16) { w in Task { await t.setWeight(p, w) } }   // 중요도 별
                        }
                        .padding(.horizontal, 4).padding(.bottom, 4)
                        // 카드의 기사 제목 + "이 기사만"(그 기사 하나로 좁힌다; 이미 그 기사 하나만 골라져 있으면 숨김)
                        if let title = p.articleTitle, !title.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(title).font(Theme.hand(16)).foregroundStyle(Theme.pencil).lineLimit(1)
                                if t.articles != [p.articleId] { Tiny(title: "이 기사만", size: 16) { t.set(articles: [p.articleId]) } }
                            }
                            .padding(.horizontal, 4).padding(.bottom, 10)
                        } else { Spacer().frame(height: 6) }
                    }
                    settings.padding(.bottom, 14)
                    if let e = t.err { ErrorText(message: e).padding(.bottom, 8) }
                    list
                }
                .frame(maxWidth: .infinity, alignment: .leading)   // 긴 표현·뜻이 폭을 늘리지 못하게: 글은 줄바꿈, 폭은 화면
                .padding(EdgeInsets(top: 14, leading: 10, bottom: 40, trailing: 10))
                .readableWidth()
            }
            .onChange(of: t.index) { _, i in withAnimation { proxy.scrollTo("tape-\(i)", anchor: .center) } }
        }
        .background(Theme.desk.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task {
            if t.items.isEmpty { await t.load() }
            #if DEBUG
            if let r = ProcessInfo.processInfo.environment["LBN_RANGE"] { let p = r.split(separator: "-").compactMap { Int($0) }; if p.count == 2 { t.set(range: p[0]...p[1]) } }
            if ProcessInfo.processInfo.environment["LBN_TAPEPLAY"] == "1" { t.play() }   // 화면 확인용
            if let a = ProcessInfo.processInfo.environment["LBN_TAPEARTICLE"] { t.set(articles: a.split(separator: ",").map(String.init), save: false) }   // 화면 확인용: 기사 필터
            if ProcessInfo.processInfo.environment["LBN_TAPEPICK"] == "1" { articlePickOpen = true }   // 화면 확인용: 기사 목록 열림
            if ProcessInfo.processInfo.environment["LBN_TAPEMASTER"] == "1", let p = t.current { await t.toggleMastered(p) }   // 화면 확인용: 첫 카드에 도장
            #endif
        }
    }

    /// 기사 필터 줄 "기사 [전부 ▾] ×" + 열린 목록(✓ 제목 · 장수). 기사가 하나뿐이면 없음 (goni 2026-12-01)
    @ViewBuilder private var articlePick: some View {
        let opts = t.articleOptions()
        if opts.count >= 2 {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("기사").font(Theme.hand(18)).foregroundStyle(Theme.pencil)
                    Button { withAnimation(.easeInOut(duration: 0.15)) { articlePickOpen.toggle() } } label: {
                        Text(t.articleLabel() + " ▾").font(Theme.hand(18)).foregroundStyle(t.articles.isEmpty ? Theme.ink : Theme.red).lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    if !t.articles.isEmpty { Tiny(title: "×", size: 18) { t.set(articles: []) }.accessibilityLabel("기사 필터 해제") }
                }
                if articlePickOpen {
                    VStack(alignment: .leading, spacing: 2) {
                        Tiny(title: "전부", color: t.articles.isEmpty ? Theme.ink : Theme.pencil, size: 18) { t.set(articles: []); articlePickOpen = false }.frame(height: Theme.lh)
                        ForEach(opts) { o in
                            let on = t.articles.contains(o.id)
                            Button { t.toggleArticle(o.id) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(on ? "✓" : " ").font(Theme.hand(17)).foregroundStyle(Theme.red).frame(width: 14)
                                    Text(o.title).font(Theme.hand(18)).foregroundStyle(on ? Theme.ink : Theme.pencil).lineLimit(1)
                                    Text("\(o.count)").font(Theme.hand(16)).foregroundStyle(Theme.pencil)
                                }
                                .frame(height: Theme.lh).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Theme.paper.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    /// ⏮ ▶/⏸ ⏭ + 지금 읽는 표현
    private var controls: some View {
        HStack(spacing: 22) {
            Button { t.prev() } label: { Text("⏮\u{FE0E}").font(.system(size: 22)).foregroundStyle(Theme.ink) }.buttonStyle(.plain).disabled(t.items.isEmpty)
            Button { t.toggle() } label: {
                Text(t.playing ? "⏸\u{FE0E}" : "▶\u{FE0E}").font(.system(size: 26)).foregroundStyle(Theme.paper)
                    .frame(width: 52, height: 52).background(Circle().fill(Theme.red))
            }.buttonStyle(.plain).disabled(t.items.isEmpty)
            Button { t.next() } label: { Text("⏭\u{FE0E}").font(.system(size: 22)).foregroundStyle(Theme.ink) }.buttonStyle(.plain).disabled(t.items.isEmpty)
            VStack(alignment: .leading, spacing: 0) {
                if let p = t.current {
                    (Text(p.phrase).fontWeight(.bold).foregroundColor(t.playing ? Theme.red : Theme.ink) + Text(p.seq.map { "  #\($0)" } ?? "").font(Theme.hand(15)).foregroundColor(Theme.pencil))
                        .font(Theme.hand(22)).lineLimit(3).multilineTextAlignment(.leading)
                        .opacity(p.isMastered ? 0.62 : 1)   // 습득 완료면 흐리게
                    Text(p.meaning).font(Theme.hand(18)).foregroundStyle(Theme.pencil).lineLimit(3).multilineTextAlignment(.leading)
                        .opacity(p.isMastered ? 0.62 : 1)
                    if let n = p.note, !n.isEmpty { Text("✎\u{FE0E} \(n)").font(Theme.hand(16)).foregroundStyle(Color(hex: 0x6B5D2A)).lineLimit(2) }   // 표현 내 메모
                } else { MutedText(text: t.minStars > 0 ? "이 별 개수 이상인 표현이 이 묶음·범위에 없다" : t.range != nil ? "이 번호 범위에 들을 표현이 없다" : "읽을 표현이 없다") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
    }

    /// 순서 · 속도 · 사이 · 반복 · 원문
    private var settings: some View {
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(spacing: 14) {
                MutedText(text: "순서")
                Tiny(title: "섞음", color: t.order == .shuffle ? Theme.ink : Theme.pencil, size: 18) { t.set(order: .shuffle) }
                Tiny(title: "최근 순 ↓\u{FE0E}", color: t.order == .recent ? Theme.ink : Theme.pencil, size: 18) { t.set(order: .recent) }
                Tiny(title: "번호 순 ↑\u{FE0E}", color: t.order == .numeric ? Theme.ink : Theme.pencil, size: 18) { t.set(order: .numeric) }
                MutedText(text: "· 속도")
                ForEach([0.8, 1.0, 1.25], id: \.self) { r in Tiny(title: "\(r == 1.0 ? "1" : String(r))×", color: t.rate == r ? Theme.ink : Theme.pencil, size: 18) { t.rate = r } }
            }
            FlowLayout(spacing: 14) {
                MutedText(text: "사이")
                ForEach([0.6, 1.5, 3.0], id: \.self) { g in Tiny(title: "\(g == 3.0 ? "3" : String(g))초", color: t.gap == g ? Theme.ink : Theme.pencil, size: 18) { t.gap = g } }
                MutedText(text: "· 표현")
                ForEach([1, 2, 3], id: \.self) { n in Tiny(title: "\(n)번", color: t.repeats == n ? Theme.ink : Theme.pencil, size: 18) { t.repeats = n } }
                MutedText(text: "· 원문")
                Tiny(title: t.sentence ? "읽음" : "안 읽음", color: t.sentence ? Theme.ink : Theme.pencil, size: 18) { t.sentence.toggle() }
            }
        }
        .padding(.horizontal, 4)
    }

    /// 목록: 지금 읽는 줄 빨갛게, 탭하면 거기부터. 표현·뜻은 줄바꿈(긴 표현이 폭을 늘려 화면이 잘리던 일, goni 2026-11-18 아이폰 스크린샷)
    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(t.items.enumerated()), id: \.element.id) { i, p in
                let now = i == t.index
                Button { t.jump(to: i) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text(now ? (t.playing ? "▶\u{FE0E}" : "▸") : " ").font(.system(size: 13)).foregroundStyle(Theme.red).frame(width: 14).padding(.top, 6)
                        if let n = p.seq { Text("#\(n)").font(Theme.hand(14)).foregroundStyle(Theme.pencil).frame(width: 38, alignment: .trailing).padding(.top, 4) }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(p.phrase).font(Theme.hand(20)).fontWeight(now ? .bold : .regular).foregroundStyle(now ? Theme.red : Theme.ink).multilineTextAlignment(.leading)
                            Text(p.meaning).font(Theme.hand(17)).foregroundStyle(now ? Theme.red : Theme.pencil).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if p.isMastered { Text("습득 완료").font(Theme.hand(14)).foregroundStyle(Theme.grade(.A)).padding(.top, 4) }
                        else if now, !t.items.isEmpty { EmptyView() }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id("tape-\(i)")
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.rule).frame(height: 1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.paper)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.08), radius: 12, y: 8)
    }
}
