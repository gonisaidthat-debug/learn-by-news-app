import SwiftUI

/// 표현장 카드 한 장 (goni 2026-12-24 "카드 한 개씩 보이고 넘기는 형태… 글씨가 작아서 잘 안 보이고"): 포스트잇 하나가 화면을 다 쓴다.
/// 위부터 #번호·★★★ / 🔊 ▶ ✎ × → 표현(42) → 뜻(30) → 내 메모 → 느낌 / 용법 n(틀 + 예문 영·한, 처음 보는 카드면 "설명 쓰는 중") → 원문(표현 자리 노랗게) → 기사 제목 + "공책에서 보기 →" → 엮은 것 → 습득 기록 → (도장 + 다시 보기 ↻).
/// 한 장에 다 담으려 줄이지 않는다: 글자를 크게 두고 아래로 스크롤해 읽고, 옆으로 넘겨 다음 표현(goni 2026-12-24 "문장 글자가 너무 작아져 좀 스크롤해서 내려도 되니 크게 해주고").
/// 용법은 `Phrase.visibleUsages`개까지만 보이고 나머지는 "암기 시험을 통과하면 열린다"(대표적인 것부터, 숙달하면 더 — 몇 개를 보여 줄지는 클라이언트가 단계로 자른다).
/// 습득 완료를 찍는 단추는 없다(goni 2026-12-24 "원클릭으로 습득 완료 찍는 로직은 이제 없애줘. 표현장에서 외워야"). 찍힌 것을 떼는 "다시 보기 ↻"만 남긴다.
struct PhraseCard: View {
    var p: Phrase
    var index: Int
    var highlight = false
    var seen = false                 // 이번 암기장에서 봤다
    var explaining = false           // 느낌·용법을 서버가 쓰는 중
    var explainErr: String? = nil
    var onExplain: () -> Void = {}   // 설명 다시 시도
    var onStars: (Int) -> Void
    var onNote: () -> Void
    var onRemove: () -> Void
    var onUnmaster: () -> Void
    var onOpenNotebook: () -> Void
    var onTape: () -> Void

    private static let inkDark = Color(hex: 0x2A2412)
    private static let inkMid = Color(hex: 0x3F3828)
    private static let inkSoft = Color(hex: 0x5B5440)
    private static let memo = Color(hex: 0x6B5D2A)
    private static let mark = Color(hex: 0xFFE082)

    var body: some View {
        let done = p.isMastered
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    if let n = p.seq { Text("#\(n)").font(Theme.hand(17)).foregroundStyle(Theme.pencil) }
                    StarRow(stars: p.stars, size: 16, onSet: onStars)
                    if seen { Text("봤다 ✓\u{FE0E}").font(Theme.hand(17)).foregroundStyle(Theme.grade(.A)) }
                    Spacer(minLength: 0)
                    SpeakIcon(text: p.phrase, size: 17, padding: EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                    Button(action: onTape) { Text("▶\u{FE0E}").font(.system(size: 15)).foregroundStyle(Theme.red).padding(4) }
                        .buttonStyle(.plain).accessibilityLabel("테이프를 여기부터")
                    Button(action: onNote) { Text("✎\u{FE0E}").font(Theme.hand(22)).foregroundStyle(Theme.pencil).padding(4) }
                        .buttonStyle(.plain).accessibilityLabel("내 메모")
                    Button(action: onRemove) { Text("×").font(.system(size: 20)).foregroundStyle(Theme.pencil).padding(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 2)) }
                        .buttonStyle(.plain).accessibilityLabel("표현장에서 떼기")
                }
                Text(p.phrase).font(Theme.hand(42)).fontWeight(.bold).foregroundStyle(Self.inkDark).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                Text(p.meaning).font(Theme.hand(30)).foregroundStyle(Self.inkMid).fixedSize(horizontal: false, vertical: true)
                if let n = p.note, !n.isEmpty {
                    Button(action: onNote) { Text("✎\u{FE0E} \(n)").font(Theme.hand(24)).foregroundStyle(Self.memo).multilineTextAlignment(.leading) }.buttonStyle(.plain)
                }
                if let ex = p.explain { explainBlock(ex) }
                else if explaining { Text("느낌과 용법을 쓰는 중… ✎\u{FE0E}").font(Theme.hand(22)).foregroundStyle(Theme.pencil).padding(.top, 14) }
                else if let e = explainErr {
                    ErrorText(message: "느낌·용법을 못 받았다: \(e)").padding(.top, 14)
                    Tiny(title: "다시 시도 ↻\u{FE0E}", color: Theme.red, size: 21, action: onExplain)
                }
                Spacer(minLength: 22)
                if let t = p.sentenceText, !t.isEmpty {
                    Text(Self.marked(t, p.phrase)).font(Theme.print(21)).lineSpacing(4).foregroundStyle(Self.inkSoft).fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(p.articleTitle ?? "").font(Theme.hand(19)).foregroundStyle(Theme.pencil).lineLimit(1)
                    Spacer(minLength: 0)
                    // 그 문장으로 (goni 2026-11-24): 공책을 열람으로 열고 그 문장을 펼친다. 빨간 펜 색이라야 단추인 줄 안다(goni 2026-12-03)
                    Tiny(title: "공책에서 보기 →\u{FE0E}", color: Theme.red, size: 21, action: onOpenNotebook)
                }
                // 엮은 것 · 다시 본 곳 (읽기만, 2026-11-18)
                ForEach(p.links ?? []) { l in Text("↗\u{FE0E} \(l.text ?? "") · \(shorten(l.title ?? ""))").font(Theme.hand(20)).foregroundStyle(Theme.blueInk).lineLimit(2) }
                ForEach(p.backlinks ?? []) { b in Text("←\u{FE0E} \(b.text ?? "") · \(shorten(b.title ?? ""))").font(Theme.hand(20)).foregroundStyle(Theme.pencil).lineLimit(2) }
                // 습득 완료 기록 최근 3개: 찍음 / 도장 뗌 / 번역에서 틀려 자동 취소 (2026-11-18)
                ForEach((p.masteryLog ?? []).prefix(3)) { e in
                    Text(PhrasesView.logLine(e)).font(Theme.hand(18)).foregroundStyle(e.action == "revoked" ? Theme.red : Theme.pencil).lineLimit(1)
                }
                if done {
                    HStack(spacing: 14) {
                        MasteredStamp()
                        Tiny(title: "다시 보기 ↻\u{FE0E}", size: 18, action: onUnmaster).help("도장을 떼고 다시 본다")
                    }
                    .padding(.top, 6)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(EdgeInsets(top: 16, leading: 18, bottom: 18, trailing: 18))
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Rectangle().fill(Theme.stickyColors[index % 3]).shadow(color: .black.opacity(0.15), radius: 2, x: 1, y: 2))   // 그림자는 종이에만(글자에는 안 진다)
        .opacity(done ? 0.75 : 1)
        .overlay(alignment: .top) { Pin().offset(y: -6) }
        .overlay { if highlight { Rectangle().strokeBorder(Theme.red, lineWidth: 3) } }   // 공책에서 왔을 때 2.4초 강조
        .rotationEffect(.degrees(index % 2 == 0 ? -0.6 : 0.5))
    }

    /// 느낌(한국어 뜻이 같아 보이는 다른 표현과 무엇이 다른지) + 용법(틀 · 짧은 설명 · 예문 영/한). 대표적인 것부터 `visibleUsages`개
    @ViewBuilder private func explainBlock(_ ex: PhraseExplain) -> some View {
        if !ex.nuance.isEmpty {
            Text("느낌").font(Theme.hand(21)).foregroundStyle(Theme.red).padding(.top, 14)
            Text(ex.nuance).font(Theme.hand(27)).foregroundStyle(Self.inkDark).fixedSize(horizontal: false, vertical: true)
        }
        let shown = Array(ex.usages.prefix(p.visibleUsages))
        ForEach(Array(shown.enumerated()), id: \.offset) { i, u in
            Text("용법 \(i + 1)" + (u.note.isEmpty ? "" : " · \(u.note)")).font(Theme.hand(21)).foregroundStyle(Theme.red).padding(.top, 14)
            if !u.pattern.isEmpty { Text(u.pattern).font(Theme.hand(27)).fontWeight(.bold).foregroundStyle(Self.inkDark).fixedSize(horizontal: false, vertical: true) }
            if !u.example.isEmpty { Text(u.example).font(Theme.print(21)).lineSpacing(4).foregroundStyle(Self.inkDark).fixedSize(horizontal: false, vertical: true).padding(.leading, 10) }
            if !u.exampleKo.isEmpty { Text(u.exampleKo).font(Theme.hand(25)).foregroundStyle(Theme.blueInk).fixedSize(horizontal: false, vertical: true).padding(.leading, 10) }
        }
        if ex.usages.count > shown.count {
            Text("용법 \(ex.usages.count - shown.count)개 더 — 암기 시험을 통과하면 열린다").font(Theme.hand(20)).foregroundStyle(Theme.pencil).padding(.top, 6)
        }
    }

    /// 원문에서 표현 자리를 노랗게 (대소문자 무시, 첫 번째 자리만)
    static func marked(_ text: String, _ phrase: String) -> AttributedString {
        var a = AttributedString(text)
        let needle = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty, let r = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]), let ar = Range(r, in: a) {
            a[ar].backgroundColor = Self.mark
            a[ar].foregroundColor = Self.inkDark
        }
        return a
    }
}

/// 카드를 옆으로 넘기는 틀: 지금 장과 양옆 한 장씩만 그린다(표현이 수천 장이라 TabView(.page)는 안 쓴다).
/// 가로로 끌면 따라오고, 폭의 1/4 넘게 끌거나 빠르게 튕기면 다음/이전 장. 세로 끌기는 카드 안 스크롤에 양보한다.
struct CardPager<Content: View>: View {
    var count: Int
    @Binding var index: Int
    @ViewBuilder var content: (Int) -> Content
    @State private var drag: CGFloat = 0
    @State private var horizontal: Bool? = nil   // 이번 끌기가 가로인지 (처음 움직임으로 정한다)

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let gap: CGFloat = 18
            ZStack {
                if count > 0 {
                    ForEach(max(0, index - 1)...min(count - 1, index + 1), id: \.self) { i in
                        content(i)
                            .frame(width: w, height: geo.size.height)
                            .offset(x: CGFloat(i - index) * (w + gap) + drag)
                    }
                }
            }
            .frame(width: w, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .local)
                    .onChanged { v in
                        if horizontal == nil { horizontal = abs(v.translation.width) > abs(v.translation.height) }
                        guard horizontal == true else { return }
                        var d = v.translation.width
                        if (index == 0 && d > 0) || (index == count - 1 && d < 0) { d /= 3 }   // 끝에서는 조금만 따라온다
                        drag = d
                    }
                    .onEnded { v in
                        defer { horizontal = nil }
                        guard horizontal == true else { return }
                        let predicted = v.predictedEndTranslation.width
                        var next = index
                        if (v.translation.width < -w / 4 || predicted < -w / 2), index < count - 1 { next = index + 1 }
                        else if (v.translation.width > w / 4 || predicted > w / 2), index > 0 { next = index - 1 }
                        withAnimation(.spring(duration: 0.32, bounce: 0.1)) { drag = 0; index = next }
                    }
            )
        }
    }
}
