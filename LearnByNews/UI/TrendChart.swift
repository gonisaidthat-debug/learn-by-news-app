import SwiftUI

/// 하루치 통계: 기사 번역 점수·응용 점수(따로, 2026-12-07)와 등급별 채점 문장 수(합)
struct DayStat: Identifiable, Hashable {
    var at: Int64                 // 그날 첫 활동 시각 (정렬·라벨용)
    var artPts: [Int] = []        // 기사 번역 점수 목록
    var drillPts: [Int] = []      // 응용 점수 목록
    var counts: [Grade: Int]      // A~D 개수 (번역 + 응용)
    var id: Int64 { at }
    private static func mean(_ xs: [Int]) -> Int? { xs.isEmpty ? nil : Int((Double(xs.reduce(0, +)) / Double(xs.count)).rounded()) }
    var artAvg: Int? { Self.mean(artPts) }
    var drillAvg: Int? { Self.mean(drillPts) }
    /// 합친 평균 (머리줄·막대는 그대로 번역 + 응용 합)
    var avg: Int? { Self.mean(artPts + drillPts) }
    var total: Int { counts.values.reduce(0, +) }
    var label: String { Date(ms: at).monthDay }
    /// "11/13 · 기사 76점(12문장) · 응용 90점(6문장) · 합쳐서 81점 · 18문장 (A 5 · B 7 · C 4 · D 2)"
    var tooltip: String {
        let parts = [Grade.A, .B, .C, .D].compactMap { g in (counts[g] ?? 0) > 0 ? "\(g.rawValue) \(counts[g]!)" : nil }
        var s = label
        if let a = artAvg { s += " · 기사 \(a)점(\(artPts.count)문장)" }
        if let d = drillAvg { s += " · 응용 \(d)점(\(drillPts.count)문장)" }
        if artAvg != nil, drillAvg != nil, let m = avg { s += " · 합쳐서 \(m)점" }
        return s + " · \(total)문장" + (parts.isEmpty ? "" : " (\(parts.joined(separator: " · ")))")
    }
}

enum Trend {
    /// 등급 → 한 색(잉크)의 밝기 단계. A가 가장 진하다 (순서형이라 한 색 램프, 종이색 위에서 검증)
    static func color(_ g: Grade) -> Color {
        switch g {
        case .A: return Color(hex: 0x26221C)
        case .B: return Color(hex: 0x58514A)
        case .C: return Color(hex: 0x837B70)
        default: return Color(hex: 0xAAA294)
        }
    }

    /// 응용 선 색: 본문 파란 펜(#1f2f6b)은 잉크와 구분이 안 돼 밝은 파랑 (웹 #2b56c5). 색만으로 가르지 않게 점 모양(빈 점)도 다르다
    static let drillBlue = Color(hex: 0x2B56C5)

    /// 채점(번역)과 응용을 날짜별로 묶는다 (건너뜀 제외). 기사 번역과 응용은 따로 센다
    static func days(attempts: [LogAttempt], drills: [LogDrill]) -> [DayStat] {
        let cal = Calendar.current
        var map: [Date: DayStat] = [:]
        func add(_ at: Int64, _ g: Grade, drill: Bool) {
            guard g != .skip, let p = Grade.points[g] else { return }
            let day = cal.startOfDay(for: Date(ms: at))
            var d = map[day] ?? DayStat(at: at, counts: [:])
            d.at = min(d.at, at); if drill { d.drillPts.append(p) } else { d.artPts.append(p) }; d.counts[g, default: 0] += 1
            map[day] = d
        }
        for a in attempts { add(a.createdAt, a.grade, drill: false) }
        for d in drills { if let g = d.grade, let t = d.answeredAt { add(t, g, drill: true) } }
        return map.values.sorted { $0.at < $1.at }
    }
}

/// 평가 추이: 위 = 날짜별 평균 점수 선, 아래 = 등급별로 쌓은 채점 문장 수 막대. 활동이 있던 날만 등간격
struct TrendChart: View {
    var days: [DayStat]
    var compact = false            // 기사별 작은 그래프: 낮게, 범례 없음
    @State private var picked: Int?

    private var lineH: CGFloat { compact ? 70 : 120 }
    private var barH: CGFloat { compact ? 36 : 60 }
    private let leftPad: CGFloat = 30, gapY: CGFloat = 10
    private var rightPad: CGFloat { compact ? 10 : 46 }   // 선 끝 이름표("기사 76"·"응용 90") 자리

    var body: some View {
        if days.count < 2 {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { g in
                    let w = g.size.width - leftPad - rightPad
                    let step = w / CGFloat(max(days.count - 1, 1))
                    let x: (Int) -> CGFloat = { leftPad + step * CGFloat($0) }
                    let maxTotal = max(days.map(\.total).max() ?? 1, 1)
                    let barW = min(24, max(6, step * 0.6))
                    let top: CGFloat = 16                      // 맨 위 눈금 글자·점 라벨 여백
                    let barTop = top + lineH + gapY
                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, size in
                            // 눈금 20/50/80/100 (가는 회색)
                            for v in [20, 50, 80, 100] {
                                let y = top + lineH - lineH * CGFloat(v) / 100
                                ctx.stroke(Path { p in p.move(to: CGPoint(x: leftPad, y: y)); p.addLine(to: CGPoint(x: size.width - rightPad, y: y)) }, with: .color(Theme.ink.opacity(0.1)), lineWidth: 1)
                                ctx.draw(Text("\(v)").font(.system(size: 9)).foregroundColor(Theme.pencil), at: CGPoint(x: leftPad - 10, y: y), anchor: .center)
                            }
                            // 선 둘 (goni 2026-12-07 "응용과 기사를 분리해서 점수 그래프를"): 기사 번역(잉크, 찬 점) + 응용(파란 펜, 빈 점), 같은 0–100 축.
                            // 갈래마다 그 갈래를 한 날만 잇는다. 숫자는 갈래마다 처음(숫자만)·끝(이름 + 숫자, 선 오른쪽 여백)만
                            let yOf: (Int) -> CGFloat = { top + lineH - lineH * CGFloat($0) / 100 }
                            struct Series { var name: String; var color: Color; var hollow: Bool; var pts: [(i: Int, v: Int)] }
                            let series = [
                                Series(name: "기사", color: Theme.ink, hollow: false, pts: days.enumerated().compactMap { i, d in d.artAvg.map { (i, $0) } }),
                                Series(name: "응용", color: Trend.drillBlue, hollow: true, pts: days.enumerated().compactMap { i, d in d.drillAvg.map { (i, $0) } }),
                            ]
                            for s in series where s.pts.count >= 2 {
                                var path = Path(); path.move(to: CGPoint(x: x(s.pts[0].i), y: yOf(s.pts[0].v)))
                                for p in s.pts.dropFirst() { path.addLine(to: CGPoint(x: x(p.i), y: yOf(p.v))) }
                                ctx.stroke(path, with: .color(s.color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                            }
                            for s in series {
                                for p in s.pts {
                                    let c = CGPoint(x: x(p.i), y: yOf(p.v))
                                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13)), with: .color(Theme.paper))
                                    if s.hollow {
                                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)), with: .color(Theme.paper))
                                        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(s.color), lineWidth: 2)
                                    } else {
                                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)), with: .color(s.color))
                                    }
                                }
                            }
                            // 처음 숫자(점 위), 끝 이름표(점 오른쪽). 두 갈래 끝이 가까우면 위아래로 벌린다
                            let ends = series.compactMap { s in s.pts.last.map { (s: s, p: $0) } }
                            var endY = ends.map { yOf($0.p.v) }
                            if endY.count == 2, abs(endY[0] - endY[1]) < 13 {
                                let mid = (endY[0] + endY[1]) / 2
                                endY = endY[0] <= endY[1] ? [mid - 7, mid + 7] : [mid + 7, mid - 7]
                            }
                            for (k, e) in ends.enumerated() {
                                ctx.draw(Text("\(e.s.name) \(e.p.v)").font(.system(size: 10, weight: .semibold)).foregroundColor(e.s.color), at: CGPoint(x: x(e.p.i) + 9, y: endY[k]), anchor: .leading)
                            }
                            let starts = series.compactMap { s in s.pts.first.map { (s: s, p: $0) } }
                            for (k, st) in starts.enumerated() {
                                // 끝과 같은 점이면 끝 이름표만. 두 갈래가 같은 날 가까운 값이면 응용 숫자는 점 아래
                                if st.s.pts.count == 1 { continue }
                                var at = CGPoint(x: x(st.p.i), y: yOf(st.p.v) - 12)
                                if k == 1, let o = starts.first, o.p.i == st.p.i, abs(yOf(o.p.v) - yOf(st.p.v)) < 20 { at.y = yOf(st.p.v) + 13 }
                                ctx.draw(Text("\(st.p.v)").font(.system(size: 10, weight: .semibold)).foregroundColor(st.s.color), at: at, anchor: .center)
                            }
                            // 등급별 쌓은 막대 (아래부터 A→D), 조각 사이 2pt 종이색 틈, 조각 최소 높이 5
                            for (i, d) in days.enumerated() {
                                var y = barTop + barH
                                for g in [Grade.A, .B, .C, .D] {
                                    let n = d.counts[g] ?? 0
                                    guard n > 0 else { continue }
                                    let h = max(5, barH * CGFloat(n) / CGFloat(maxTotal))
                                    let rect = CGRect(x: x(i) - barW / 2, y: y - h, width: barW, height: h)
                                    ctx.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Trend.color(g)))
                                    y -= h + 2
                                }
                            }
                            // x 라벨: 겹치지 않을 만큼만
                            let every = max(1, Int(ceil(CGFloat(days.count) * 34 / max(w, 1))))
                            for (i, d) in days.enumerated() where i % every == 0 || i == days.count - 1 {
                                ctx.draw(Text(d.label).font(.system(size: 9)).foregroundColor(Theme.pencil), at: CGPoint(x: x(i), y: barTop + barH + 9), anchor: .center)
                            }
                        }
                        // 탭: 하루 열 고르기
                        HStack(spacing: 0) {
                            ForEach(Array(days.indices), id: \.self) { i in
                                Color.clear.contentShape(Rectangle())
                                    .onTapGesture { picked = picked == i ? nil : i }
                            }
                        }
                        .padding(.leading, leftPad - step / 2).padding(.trailing, rightPad - step / 2)
                        if let i = picked, days.indices.contains(i) {
                            Rectangle().fill(Theme.ink.opacity(0.08)).frame(width: max(barW, 10), height: barTop + barH).offset(x: x(i) - max(barW, 10) / 2)
                        }
                    }
                }
                .frame(height: 16 + lineH + gapY + barH + 16)
                if let i = picked, days.indices.contains(i) {
                    Text(days[i].tooltip).font(.system(size: 12)).foregroundStyle(Theme.ink)
                }
                if !compact {
                    HStack(spacing: 12) {
                        HStack(spacing: 4) { Capsule().fill(Theme.ink).frame(width: 14, height: 2); Circle().fill(Theme.ink).frame(width: 7, height: 7); Text("기사 번역") }
                        HStack(spacing: 4) { Capsule().fill(Trend.drillBlue).frame(width: 14, height: 2); Circle().strokeBorder(Trend.drillBlue, lineWidth: 1.5).frame(width: 7, height: 7); Text("응용") }
                        ForEach([Grade.A, .B, .C, .D], id: \.self) { g in
                            HStack(spacing: 3) { RoundedRectangle(cornerRadius: 1).fill(Trend.color(g)).frame(width: 9, height: 9); Text(g.rawValue) }
                        }
                    }
                    .font(.system(size: 10)).foregroundStyle(Theme.pencil)
                }
            }
        }
    }
}
