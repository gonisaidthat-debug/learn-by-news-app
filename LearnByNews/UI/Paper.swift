import SwiftUI

/// 줄노트 종이. 내용은 왼쪽 여백 오른쪽부터 놓인다.
struct Paper<Content: View>: View {
    var minHeight: CGFloat = 480
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Theme.lh)
        .frame(minHeight: minHeight, alignment: .top)
        .background(PaperBackground())
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
        .shadow(color: .black.opacity(0.08), radius: 15, y: 10)
    }
}

struct PaperBackground: View {
    var lh: CGFloat = Theme.lh
    var marginW: CGFloat = Theme.marginW
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.paper))
            var y = lh
            while y <= size.height {
                ctx.fill(Path(CGRect(x: 0, y: y - 1, width: size.width, height: 1)), with: .color(Theme.rule))
                y += lh
            }
            ctx.fill(Path(CGRect(x: marginW, y: 0, width: 2, height: size.height)), with: .color(Theme.margin))
        }
    }
}

/// 종이 안 한 항목. 여백만큼 왼쪽 패딩을 주고, 왼쪽 여백에 도장 자리를 둔다.
struct Entry<Content: View>: View {
    var stamp: AnyView? = nil
    var highlight = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Theme.paperLeft)
            .padding(.trailing, Theme.paperRight)
            .background(highlight ? Theme.tab.opacity(0.28) : .clear)
            .overlay(alignment: .leading) {
                if highlight { Rectangle().fill(Theme.tab).frame(width: 4) }
            }
            .overlay(alignment: .topLeading) {
                if let stamp { stamp.offset(x: 2, y: Theme.lh * 0.25) }
            }
    }
}

struct BlankLine: View { var body: some View { Color.clear.frame(height: Theme.lh) } }

/// 등급 도장. 왼쪽 여백의 동그라미
struct Stamp: View {
    enum Kind { case grade(Grade), busy, error, redo, question, pin, session, marker, waiting, number(Int), ok, no }   // number/ok/no: 표현장 시험지 줄(번호 점선 → ○/✗)
    var kind: Kind
    var small = false

    private var label: String {
        switch kind {
        case .grade(let g): return g == .skip ? "—" : g.rawValue
        case .busy: return "✎\u{FE0E}"
        case .error: return "!"
        case .redo: return "↻\u{FE0E}"
        case .question: return "?"
        case .pin: return "📌\u{FE0E}"
        case .marker: return "🖍"
        case .session: return "✂\u{FE0E}"
        case .waiting: return "⏱\u{FE0E}"
        case .number(let n): return "\(n)"
        case .ok: return "○\u{FE0E}"
        case .no: return "✗\u{FE0E}"
        }
    }
    private var color: Color {
        switch kind {
        case .grade(let g): return Theme.grade(g)
        case .busy, .error, .session: return Theme.red
        case .redo, .question, .waiting, .number: return Theme.pencil
        case .pin, .marker: return Theme.ink
        case .ok: return Theme.grade(.A)
        case .no: return Theme.grade(.D)
        }
    }
    private var dash: [CGFloat]? {
        switch kind {
        case .redo, .session: return [5, 3]
        case .question, .waiting, .number: return [2, 3]
        default: return nil
        }
    }
    @State private var wiggle = false

    var body: some View {
        let size: CGFloat = small ? 26 : 30
        let fs: CGFloat = small ? 20 : 22
        ZStack {
            if case .pin = kind {
                RoundedRectangle(cornerRadius: 3).fill(Theme.stickyColors[0]).shadow(color: .black.opacity(0.15), radius: 2, x: 1, y: 2)
                Text(label).font(.system(size: 16))
            } else if case .marker = kind {
                RoundedRectangle(cornerRadius: 3).fill(Theme.marker).shadow(color: .black.opacity(0.15), radius: 2, x: 1, y: 2)
                Text(label).font(.system(size: 16))
            } else if case .waiting = kind {
                Circle().fill(Color.white.opacity(0.4))
                Circle().strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
                Image(systemName: "clock").font(.system(size: small ? 12 : 14, weight: .semibold))
            } else {
                if case .busy = kind {} else {
                    Circle().fill(Color.white.opacity(0.4))
                    Circle().strokeBorder(style: StrokeStyle(lineWidth: small ? 2 : 2.5, dash: dash ?? []))
                }
                Text(label).font(Theme.hand(fs)).fontWeight(.bold)
            }
        }
        .foregroundStyle(color)
        .frame(width: size, height: size)
        .rotationEffect(.degrees({ if case .busy = kind { return wiggle ? 6 : -12 } else { return -8 } }()))
        .onAppear { if case .busy = kind { withAnimation(.easeInOut(duration: 0.5).repeatForever()) { wiggle = true } } }
    }
}

/// 포스트잇
struct Sticky: View {
    var phrase: String
    var meaning: String
    var index: Int
    var pinned = true
    var big = false
    var mastered = false      // 습득 완료 도장: 흐려지고 오른쪽 아래 초록 테두리 "습득 완료"
    var note: String? = nil   // 표현 내 메모: 뜻 아래 "✎ 메모" (연필색, 작게)
    /// A안(goni 2026-11-20): 제목 오른쪽에 🔊 ★★★, 뜻 아래 메모 줄은 누르면 쓰고 고친다(없으면 흐린 "+ 메모"). 공책 포스트잇에서만 준다
    var speak = false
    var stars = 0
    var onStars: ((Int) -> Void)? = nil
    var onNote: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 8) {
                Text(phrase).font(Theme.hand(big ? 24 : 22)).foregroundStyle(Color(hex: 0x2A2412)).fontWeight(.bold)
                if speak || onStars != nil {
                    HStack(spacing: 2) {
                        if speak { SpeakIcon(text: phrase, size: 12) }
                        if let onStars { StarRow(stars: stars, size: 11, onSet: onStars) }
                    }
                    .padding(.top, 3)
                }
            }
            Text(meaning).font(Theme.hand(18)).foregroundStyle(Color(hex: 0x5B5440))
            if let n = note, !n.isEmpty {
                Button { onNote?() } label: { Text("✎\u{FE0E} \(n)").font(Theme.hand(16)).foregroundStyle(Color(hex: 0x6B5D2A)) }
                    .buttonStyle(.plain).disabled(onNote == nil).help("누르면 메모를 고친다")
            } else if let onNote {
                Button(action: onNote) { Text("+ 메모").font(Theme.hand(15)).foregroundStyle(Color(hex: 0x6B5D2A).opacity(0.5)) }
                    .buttonStyle(.plain).help("내 말로 한 줄 (예: 도약이라고 해석됨)")
            }
        }
        .multilineTextAlignment(.leading)
        .padding(EdgeInsets(top: 12, leading: 14, bottom: mastered ? 30 : 12, trailing: 14))
        .frame(minWidth: big ? 0 : 150, maxWidth: big ? .infinity : 260, minHeight: big ? 150 : 0, alignment: .topLeading)
        .background(Theme.stickyColors[index % 3])
        .opacity(pinned ? (mastered ? 0.62 : 1) : 0.85)
        .overlay {
            if !pinned { Rectangle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.black.opacity(0.15)) }
        }
        .overlay(alignment: .bottomTrailing) { if mastered { MasteredStamp().padding(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 10)) } }
        .overlay(alignment: .top) { if pinned { Pin().offset(y: -6) } }
        .shadow(color: pinned ? .black.opacity(0.15) : .clear, radius: 2, x: 1, y: 2)
        .rotationEffect(.degrees(-1.5))
    }
}

/// 들고 온/들고 갈 한 줄 포스트잇 (설계 16장, 웹 .carry-note): 노란 바탕, 손글씨 24, 살짝 기울임. from = "…의 총평에서" 작은 줄. off = 붙여 두기를 끈 것(흐리게, 점선)
struct CarryNote: View {
    var line: String
    var from: String? = nil
    var off = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(line).font(Theme.hand(24)).foregroundStyle(Color(hex: 0x2A2412))
            if let from { Text(from).font(Theme.hand(18)).foregroundStyle(Color(hex: 0x5B5440)) }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16).padding(.vertical, 6)
        .background(Color(hex: 0xFFF3A8))
        .overlay { if off { Rectangle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3])).foregroundStyle(.black.opacity(0.25)) } }
        .opacity(off ? 0.55 : 1)
        .shadow(color: off ? .clear : .black.opacity(0.15), radius: 2, x: 1, y: 2)
        .rotationEffect(.degrees(-0.5))
        .padding(.vertical, 4)
    }
}

/// 결과 도장 (웹 .carry-stamp): 잡았다(초록) · 반쯤(B 노랑) · 또 걸렸다(빨강) · 나올 일이 없었다(연필). 다시 쓰기에서는 잡았다 / 또 걸렸다 / 졸업
struct CarryStamp: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text).font(Theme.hand(19)).fontWeight(.bold).foregroundStyle(color)
            .padding(.horizontal, 8).frame(height: 24)
            .background(Color.white.opacity(0.4))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color, lineWidth: 2))
            .rotationEffect(.degrees(-4))
    }
    static func color(for result: String) -> Color {
        switch result { case "caught": return Theme.grade(.A); case "partly": return Theme.grade(.B); case "missed": return Theme.red; default: return Theme.pencil }
    }
}

/// 총평 안 작은 제목 줄 ("들고 온 한 줄" · "또 나온 것" · "처음 보인 것" · "다음 공책에 들고 갈 한 줄", 웹 .review-sec): 잉크색 손글씨, 위에 한 줄 띈다
struct ReviewSection: View {
    var title: String
    var body: some View { Text(title).handLine(size: 20, color: Theme.ink).padding(.top, Theme.lh) }
}

/// "습득 완료" 도장: 초록 테두리, 살짝 기울임 (웹 .sticky.mastered::after)
struct MasteredStamp: View {
    var body: some View {
        Text("습득 완료").font(Theme.hand(18)).foregroundStyle(Theme.grade(.A))
            .padding(.horizontal, 6).frame(height: 22)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.grade(.A), lineWidth: 2))
            .opacity(0.9)
            .rotationEffect(.degrees(-12))
    }
}

/// 한 줄 메모 입력 (형광펜 내 메모와 같은 모양): 저장·취소, Enter로 저장, 비우면 지움
struct NoteEditor: View {
    var initial: String
    var onSave: (String) -> Void
    var onCancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 10) {
            TextField("내 메모", text: $text).font(Theme.hand(20)).foregroundStyle(Theme.blueInk).tint(Theme.blueInk)
                .focused($focused).submitLabel(.done).autocorrectionDisabled()
                .onSubmit { onSave(text) }
            Tiny(title: "저장", size: 18) { onSave(text) }
            Tiny(title: "취소", size: 18, action: onCancel).keyboardShortcut(.escape, modifiers: [])
        }
        .onAppear { text = initial; focused = true }
    }
}

/// 내 메모 한 줄 (구조 분석·공부 기록, goni 2026-11-24 "메모도 할 수 있게"): 있으면 "메모" 라벨 + 남색 글씨 한 줄(누르면 고친다), 고치는 중엔 NoteEditor(Enter 저장·Esc 취소·비우면 지움).
/// 없고 고치는 중도 아니면 아무것도 안 그린다 — "+ 메모" 버튼은 부모가 자기 자리에 둔다(`MemoButton`)
struct MemoLine: View {
    var memo: String?
    var editing: Bool
    var size: CGFloat = 19
    var onEdit: () -> Void
    var onDone: () -> Void
    var onSave: (String) async throws -> Void
    @State private var err: String?
    var body: some View {
        if editing {
            NoteEditor(initial: memo ?? "", onSave: { t in Task { do { try await onSave(t); err = nil; onDone() } catch { err = error.localizedDescription } } }, onCancel: { err = nil; onDone() })
            if let err { Text(err).font(Theme.hand(17)).foregroundStyle(Theme.red) }
        } else if let memo, !memo.isEmpty {
            Button(action: onEdit) {
                (Text("메모 ").font(Theme.hand(size - 3)).foregroundColor(Theme.pencil) + Text(memo).font(Theme.hand(size)).foregroundColor(Theme.blueInk))
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("누르면 고친다")
        }
    }
}
/// "+ 메모" 작은 버튼: 메모가 없고 고치는 중이 아닐 때만
struct MemoButton: View {
    var memo: String?
    var editing: Bool
    var size: CGFloat = 17
    var onEdit: () -> Void
    var body: some View {
        if (memo ?? "").isEmpty, !editing { Tiny(title: "+ 메모", size: size, action: onEdit).frame(height: Theme.lh) }
    }
}

/// 중요도 별 ★★★ (goni 2026-11-19 "여러 번 틀릴 때 내가 직접 가중치"): 회색, 누르면 그 수까지 노랑, 같은 수를 다시 누르면 0
struct StarRow: View {
    var stars: Int
    var size: CGFloat = 15
    var onSet: ((Int) -> Void)? = nil
    static let yellow = Color(hex: 0xE0A800)
    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...3, id: \.self) { i in
                Button { onSet?(i == stars ? 0 : i) } label: {
                    Text("★").font(.system(size: size)).foregroundStyle(i <= stars ? Self.yellow : Theme.pencil.opacity(0.35))
                        .frame(width: size + 6, height: size + 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(onSet == nil)
                .accessibilityLabel("중요도 \(i)")
            }
        }
    }
}

struct Pin: View {
    var body: some View {
        Circle()
            .fill(RadialGradient(colors: [Color(hex: 0xFF7B7B), Theme.red], center: UnitPoint(x: 0.35, y: 0.35), startRadius: 0, endRadius: 7))
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 2)
    }
}

/// 손글씨 작은 버튼 (.tiny)
struct Tiny: View {
    var title: String
    var color: Color = Theme.pencil
    var size: CGFloat = 20
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.hand(size)).foregroundStyle(color)
        }
        .buttonStyle(.plain)
    }
}

/// 공책 등급 분포 막대. grades는 등급별 개수, total은 전체 문장 수(나머지는 빈 칸)
struct GradeBar: View {
    var grades: [String: Int]
    var total: Int
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                ForEach(Grade.allCases, id: \.self) { gr in
                    let n = grades[gr.rawValue] ?? 0
                    if n > 0 { Rectangle().fill(Theme.grade(gr)).frame(width: g.size.width * CGFloat(n) / CGFloat(max(total, 1))) }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(width: 90, height: 6)
        .background(Color(hex: 0xE7E1D4))
        .clipShape(Capsule())
    }
}

/// 노트 머리: 제목(손글씨) + 오른쪽 노란 탭
struct NotebookHead<Label: View>: View {
    var tab: String
    var onFind: (() -> Void)? = nil       // 회차 탭 왼쪽 "찾기" (공책 안에서 찾기, goni 2026-11-24)
    @ViewBuilder var label: () -> Label
    var body: some View {
        HStack(alignment: .bottom) {
            label().font(Theme.hand(26)).foregroundStyle(Theme.ink)
            Spacer(minLength: 8)
            if let onFind { Tiny(title: "찾기", size: 18, action: onFind).padding(.trailing, 6).padding(.bottom, 2) }
            Text(tab)
                .font(Theme.hand(20)).foregroundStyle(Theme.tabInk)
                .padding(.horizontal, 12).padding(.vertical, 2)
                .background(Theme.tab, in: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
        }
        .padding(.horizontal, 8).padding(.bottom, 6)
    }
}

struct ErrorText: View {
    var message: String
    var body: some View { Text(message).font(.system(size: 13)).foregroundStyle(Theme.red) }
}
struct MutedText: View {
    var text: String
    var body: some View { Text(text).font(.system(size: 13)).foregroundStyle(Theme.muted) }
}


/// 총평의 "지난 회차와 견주어" (goni 2026-11-23 "좋아진 점 나빠진 점과 같이 변화된 점도", 웹 ReviewCompareView와 같음):
/// 빨간 밑줄 제목 → ↑(초록) 좋아진 점 줄들 → ↓(빨강) 나빠진 점 줄들 → =(잉크색, 약간 흐리게) 달라진 점 한 줄. 둘째 줄부터는 화살표 뒤에 맞춘다. 비어 있으면 아무것도 안 그린다
/// 총평의 "N번"을 누르면 그 문장으로 (goni 2026-12-09 "잘못된 부분 언급한 거 누르면 해당 문장으로 이동할 수 있는 링크", 웹 801f19d).
/// 웹 정규식과 같다: "4번", "20, 21번", "44·39번", "32~34번"(양 끝만), 옛 총평의 "(3, 12, 42)" 안의 숫자마다. "3번째"·범위 밖·지금 공책에 없는 문장은 글자 그대로.
/// 링크는 `lbn://s/<문장 id>` — 보여 주는 쪽이 `.environment(\.openURL)`로 받는다. 글씨·색은 그대로, 점선 밑줄만
struct ReviewRefs {
    var refs: [String]          // "N번" = refs[N-1]
    var valid: Set<String>      // 지금 공책에 있는 문장 id
    static let pattern = try! NSRegularExpression(pattern: #"(\d+(?:\s*[,·~–-]\s*\d+)*번(?!째)|\(\d+번?(?:\s*[,·]\s*\d+번?)*\))"#)
    static let number = try! NSRegularExpression(pattern: #"\d+"#)
    func sentence(for n: Int) -> String? { n >= 1 && n <= refs.count && valid.contains(refs[n - 1]) ? refs[n - 1] : nil }
    func attributed(_ text: String, color: Color) -> AttributedString {
        var out = AttributedString(text)
        let ns = text as NSString
        for m in Self.pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            for d in Self.number.matches(in: text, range: m.range) {
                guard let n = Int(ns.substring(with: d.range)), let sid = sentence(for: n),
                      let r = Range(d.range, in: text), let ar = Range(r, in: out) else { continue }
                out[ar].link = URL(string: "lbn://s/\(sid)")
                out[ar].underlineStyle = Text.LineStyle(pattern: .dot, color: color)   // SwiftUI 쪽 속성(UIKit NSUnderlineStyle은 Text가 안 그린다)
                out[ar].foregroundColor = color
            }
        }
        return out
    }
    static func url(_ u: URL) -> String? { u.scheme == "lbn" && u.host == "s" ? String(u.path.dropFirst()) : nil }
}

struct ReviewCompareView: View {
    var c: ReviewCompare?
    var size: CGFloat = 20
    var refs: ReviewRefs? = nil     // 마지막 장: 번호를 링크로 (기록 탭·세션 총평은 nil)
    var body: some View {
        if let c, !c.isEmpty {
            Text("지난 회차와 견주어").font(Theme.hand(size)).foregroundStyle(Theme.red).underline(true, color: Theme.red).frame(height: Theme.lh)
            ForEach(Array(c.better.enumerated()), id: \.offset) { _, x in line("↑", Theme.grade(.A), x, Theme.red) }
            ForEach(Array(c.worse.enumerated()), id: \.offset) { _, x in line("↓", Theme.red, x, Theme.red) }
            if !c.changed.isEmpty { line("=", Theme.ink.opacity(0.7), c.changed, Theme.ink.opacity(0.7)) }
        }
    }
    private func line(_ mark: String, _ markColor: Color, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(mark).font(Theme.hand(size)).fontWeight(.bold).foregroundStyle(markColor).frame(width: 16, alignment: .center)
            if let refs { Text(refs.attributed(text, color: color)).handLine(size: size, color: color).tint(color) }   // 점선도 글자색
            else { Text(text).handLine(size: size, color: color) }
        }
    }
}
