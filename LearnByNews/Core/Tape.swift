import Foundation
import AVFoundation
import MediaPlayer

/// 표현장 테이프 (goni 2026-11-18 "읽어 주고 뜻 말해 주는 음악 테이프 같은 기능, 무심코 틀어 두고 듣게"):
/// 영어 표현(기본 두 번) → 한국어 뜻 → (옵션) 원문 문장 → 사이 → 다음. AVSpeechSynthesizer(en-US·ko-KR, 가능하면 고품질 목소리),
/// AVAudioSession playback + UIBackgroundModes audio로 화면이 꺼져도·다른 앱에 가도 계속, 잠금 화면/제어 센터(MPRemoteCommandCenter·MPNowPlayingInfo).
@MainActor
final class TapePlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = TapePlayer()
    enum Bucket: String, CaseIterable { case pending, mastered, all }
    enum Order: String, CaseIterable { case shuffle, recent, numeric }   // 섞음 / 최근 순(번호 큰 것부터) / 번호 순(작은 것부터)

    @Published private(set) var items: [Phrase] = []
    @Published private(set) var index = 0
    @Published private(set) var playing = false
    @Published private(set) var step = 0            // 지금 읽는 단계: 0..<repeats 표현, repeats 뜻, repeats+1 원문
    /// 한 번 읽기(🔊)로 지금 읽고 있는 글 (goni 2026-11-20 "바로 멈출 수도 있게": 버튼이 "멈춤 ■"로 바뀌고 누르면 즉시 멈춤). nil이면 안 읽는 중
    @Published private(set) var speakingOnce: String?
    @Published var err: String?
    // 설정 (기억)
    @Published var bucket: Bucket = Bucket(rawValue: UserDefaults.standard.string(forKey: "lbn_tape_bucket") ?? "") ?? .pending { didSet { UserDefaults.standard.set(bucket.rawValue, forKey: "lbn_tape_bucket") } }
    @Published var order: Order = Order(rawValue: UserDefaults.standard.string(forKey: "lbn_tape_order") ?? "") ?? .shuffle { didSet { UserDefaults.standard.set(order.rawValue, forKey: "lbn_tape_order") } }
    @Published var rate: Double = UserDefaults.standard.object(forKey: "lbn_tape_rate") as? Double ?? 1.0 { didSet { UserDefaults.standard.set(rate, forKey: "lbn_tape_rate") } }        // 0.8~1.25×
    @Published var gap: Double = UserDefaults.standard.object(forKey: "lbn_tape_gap") as? Double ?? 1.5 { didSet { UserDefaults.standard.set(gap, forKey: "lbn_tape_gap") } }          // 사이 0.6~3초
    @Published var repeats: Int = UserDefaults.standard.object(forKey: "lbn_tape_repeats") as? Int ?? 2 { didSet { UserDefaults.standard.set(repeats, forKey: "lbn_tape_repeats") } }   // 표현 반복 1~3
    @Published var sentence: Bool = UserDefaults.standard.object(forKey: "lbn_tape_sentence") as? Bool ?? false { didSet { UserDefaults.standard.set(sentence, forKey: "lbn_tape_sentence") } }
    /// 번호 범위(붙인 순서 seq, goni 2026-11-18): nil이면 전부. 범위 안은 번호 순이 기본, 섞음이면 그 안에서
    @Published var range: ClosedRange<Int>? = RangePick.load("lbn_tape_range") { didSet { RangePick.save(range, "lbn_tape_range") } }
    var maxSeq: Int { all.compactMap(\.seq).max() ?? 0 }
    /// 별 개수 필터(goni 2026-11-19): 0 = 전부, 1~3 = 그 개수 이상. 묶음·범위와 ∩. 기억
    @Published var minStars: Int = UserDefaults.standard.integer(forKey: "lbn_tape_stars") { didSet { UserDefaults.standard.set(minStars, forKey: "lbn_tape_stars") } }
    func starCount(_ n: Int) -> Int { basePool().filter { $0.stars >= n }.count }
    /// 기사 필터(goni 2026-12-01 "특정 기사에서 수집된 표현만 듣고 싶은거야", "기사 멀티 선택도"): 고른 기사 id들(비면 전부). 기사끼리 OR, 묶음·범위·별과 AND. 기억(목록)
    @Published private(set) var articles: [String] = TapePlayer.loadArticles()
    private static func loadArticles() -> [String] {
        if let a = UserDefaults.standard.stringArray(forKey: "lbn_tape_articles") { return a }
        if let one = UserDefaults.standard.string(forKey: "lbn_tape_article"), !one.isEmpty { return [one] }   // 하나만 고르던 때의 값은 한 개짜리로
        return []
    }
    private func saveArticles() { UserDefaults.standard.set(articles, forKey: "lbn_tape_articles") }
    struct ArticleOption: Identifiable { var id: String; var title: String; var count: Int; var maxSeq: Int }
    /// 고를 수 있는 기사: 표현을 가장 최근에 붙인 기사(가장 큰 seq)부터. 옆 숫자는 지금 묶음 기준 장수(phrase·meaning 둘 다 있는 것만). 지워져 제목이 없는 표현은 "전부"에서만
    func articleOptions() -> [ArticleOption] {
        var m: [String: ArticleOption] = [:]
        for p in all where !p.articleId.isEmpty && !(p.articleTitle ?? "").isEmpty {
            let inBucket = bucket == .all || (p.isMastered == (bucket == .mastered))
            let counts = inBucket && !p.phrase.isEmpty && !p.meaning.isEmpty ? 1 : 0
            if var o = m[p.articleId] { o.count += counts; o.maxSeq = max(o.maxSeq, p.seq ?? 0); m[p.articleId] = o }
            else { m[p.articleId] = ArticleOption(id: p.articleId, title: p.articleTitle ?? "", count: counts, maxSeq: p.seq ?? 0) }
        }
        return m.values.sorted { $0.maxSeq > $1.maxSeq }
    }
    /// 칸의 글: 고른 게 없으면 "전부", 있으면 첫 기사 제목(목록 순서 기준) + 둘 이상이면 " 외 n"
    func articleLabel() -> String {
        guard !articles.isEmpty else { return "전부" }
        let opts = articleOptions().filter { articles.contains($0.id) }
        guard let first = opts.first else { return "전부" }
        return first.title + (opts.count > 1 ? " 외 \(opts.count - 1)" : "")
    }
    func set(articles a: [String], save: Bool = true) { stop(); articles = a; if save { saveArticles() }; rebuild() }
    func toggleArticle(_ id: String) { set(articles: articles.contains(id) ? articles.filter { $0 != id } : articles + [id]) }
    private func basePool() -> [Phrase] {
        all.filter { bucket == .all || ($0.isMastered == (bucket == .mastered)) }
            .filter { p in range.map { r in p.seq.map(r.contains) ?? false } ?? true }
            .filter { articles.isEmpty || articles.contains($0.articleId) }
    }

    private let synth = AVSpeechSynthesizer()
    private var all: [Phrase] = []
    private var gapTask: Task<Void, Never>?
    private var remoteSetUp = false
    private lazy var enVoice = Self.bestVoice(lang: "en-US", prefer: ["Samantha", "Ava", "Zoe", "Allison"])
    private lazy var koVoice = Self.bestVoice(lang: "ko-KR", prefer: ["Yuna", "Suhyun", "Sora"])

    private override init() { super.init(); synth.delegate = self }

    var current: Phrase? { index < items.count ? items[index] : nil }
    var pendingCount: Int { all.filter { !$0.isMastered }.count }
    var masteredCount: Int { all.filter(\.isMastered).count }

    /// 표현장 전체를 받아(오프라인이면 캐시) 묶음·순서대로 목록을 만든다. 재생 중이면 멈춘다
    func load() async {
        stop()
        if all.isEmpty, let c = Cache.shared.phrases(q: "") { all = c }
        do { all = try await API.shared.phrases(); err = nil }
        catch let e as APIError where e.isNetwork { if all.isEmpty { err = e.localizedDescription } }
        catch { err = error.localizedDescription }
        // 지워진 기사는 고른 목록에서 뺀다
        let known = Set(articleOptions().map(\.id))
        if articles.contains(where: { !known.contains($0) }) { articles = articles.filter(known.contains); saveArticles() }
        rebuild()
    }
    func rebuild() {
        let pool = basePool().filter { $0.stars >= minStars }
        // 번호(seq)가 붙인 순서의 진실. 서버의 created_at 최신순은 같은 채점에서 함께 붙은 표현들의 시각이 같아 그 안에서 뒤집힌다(goni 2026-11-18 "#124 #125 #122 #123").
        // "최근 순"은 범위가 있어도 번호 큰 것부터(goni "500–720이면 720부터 나와야"), 작은 것부터 듣고 싶으면 "번호 순 ↑"
        let desc = pool.sorted { ($0.seq ?? 0, $0.createdAt) > ($1.seq ?? 0, $1.createdAt) }
        switch order {
        case .shuffle: items = desc.shuffled()
        case .recent: items = desc
        case .numeric: items = desc.reversed()
        }
        index = 0; step = 0
    }
    func set(bucket b: Bucket) { stop(); bucket = b; rebuild() }
    func set(order o: Order) { stop(); order = o; rebuild() }
    func set(range r: ClosedRange<Int>?) { stop(); range = r; rebuild() }
    func set(minStars n: Int) { stop(); minStars = n; rebuild() }

    /// 듣다가 중요도 별
    func setWeight(_ p: Phrase, _ w: Int) async {
        do {
            let saved = try await SyncManager.shared.setWeight(p.id, weight: w)
            if let i = items.firstIndex(where: { $0.id == p.id }) { items[i].weight = saved }
            if let i = all.firstIndex(where: { $0.id == p.id }) { all[i].weight = saved }
        } catch { err = error.localizedDescription }
    }
    /// 듣다가 습득 완료 찍기/떼기 (goni 2026-11-18): 재생 목록(id 순서)은 그대로 두고 표시만 바꾼다. 다음에 목록을 다시 만들 때 '아직' 묶음에서 빠진다.
    /// 오프라인이면 SyncManager가 큐 phrase_mastered로
    func toggleMastered(_ p: Phrase) async {
        let on = !p.isMastered
        do {
            let at = try await SyncManager.shared.setMastered(p.id, on: on)
            if let i = items.firstIndex(where: { $0.id == p.id }) { items[i].masteredAt = at }
            if let i = all.firstIndex(where: { $0.id == p.id }) { all[i].masteredAt = at }
            AppLog.shared.info("tape", on ? "mastered" : "unmastered", ["id": p.id])
        } catch { err = error.localizedDescription }
    }

    /// 한 번 읽기 (goni 2026-11-19 "갑자기 소리 듣고 싶을 때" → 정정 "소리는 영어만"): 영어 표현만 한 번(en-US). 읽는 중 다시 누르면 끊고 새로. 테이프 재생 중이면 테이프를 멈춘다
    func speakOnce(phrase: String) {
        if playing { pause() }
        gapTask?.cancel(); gapTask = nil
        synth.stopSpeaking(at: .immediate)
        activateSession()
        let u = AVSpeechUtterance(string: phrase); u.voice = enVoice; u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
        speakingOnce = phrase
        synth.speak(u)
        AppLog.shared.info("tape", "speak once", ["phrase": phrase])
    }
    /// 한 번 읽기 즉시 멈춤 ("멈춤 ■")
    func stopOnce() {
        guard speakingOnce != nil else { return }
        synth.stopSpeaking(at: .immediate)
        speakingOnce = nil
    }
    /// 🔊 토글: 그 글을 읽는 중이면 멈추고, 아니면(다른 걸 읽는 중이어도) 끊고 그것을 읽는다
    func toggleOnce(_ text: String) { speakingOnce == text ? stopOnce() : speakOnce(phrase: text) }
    /// 표현장 포스트잇 ▶: 묶음 전체·범위 없음·최근 순으로 두고 그 표현부터 바로 재생 (goni 2026-11-19)
    func startFrom(_ p: Phrase) {
        stop(); bucket = .all; range = nil; order = .recent; minStars = 0; articles = []   // 기사 필터도 푼다(저장 안 함)
        if all.isEmpty, let c = Cache.shared.phrases(q: "") { all = c }
        if !all.contains(where: { $0.id == p.id }) { all.insert(p, at: 0) }
        rebuild()
        if let i = items.firstIndex(where: { $0.id == p.id }) { index = i }
        play()
    }

    // MARK: 재생
    func play() {
        guard !items.isEmpty else { return }
        if index >= items.count { index = 0; step = 0 }
        activateSession(); setUpRemote()
        playing = true
        speakStep()
    }
    func pause() {
        playing = false
        gapTask?.cancel(); gapTask = nil
        synth.stopSpeaking(at: .immediate)
        speakingOnce = nil
        updateNowPlaying()
    }
    func toggle() { playing ? pause() : play() }
    /// 완전히 멈춤 (목록이 바뀔 때)
    func stop() { pause(); step = 0 }
    func next() { guard !items.isEmpty else { return }; jump(to: (index + 1) % items.count) }
    func prev() { guard !items.isEmpty else { return }; jump(to: (index - 1 + items.count) % items.count) }
    func jump(to i: Int) {
        gapTask?.cancel(); gapTask = nil
        synth.stopSpeaking(at: .immediate)
        index = i; step = 0
        if playing { speakStep() } else { updateNowPlaying() }
    }

    /// 지금 단계를 읽는다. 끝나면 delegate가 다음 단계로
    private func speakStep() {
        guard playing, let p = current else { playing = false; return }
        let hasSentence = sentence && !(p.sentenceText ?? "").isEmpty
        let steps = repeats + 1 + (hasSentence ? 1 : 0)
        if step >= steps { afterGap { self.index = (self.index + 1) % self.items.count; self.step = 0; self.speakStep() }; return }
        let u: AVSpeechUtterance
        if step < repeats { u = AVSpeechUtterance(string: p.phrase); u.voice = enVoice }
        else if step == repeats { u = AVSpeechUtterance(string: p.meaning.isEmpty ? "뜻 없음" : p.meaning); u.voice = koVoice }
        else { u = AVSpeechUtterance(string: p.sentenceText ?? ""); u.voice = enVoice }
        u.rate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
        u.postUtteranceDelay = 0
        updateNowPlaying()
        synth.speak(u)
    }
    private func afterGap(_ then: @escaping @MainActor () -> Void) {
        gapTask?.cancel()
        gapTask = Task { [gap] in
            try? await Task.sleep(for: .seconds(gap))
            guard !Task.isCancelled else { return }
            then()
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.speakingOnce == utterance.speechString { self.speakingOnce = nil } }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.speakingOnce == utterance.speechString { self.speakingOnce = nil }
            guard self.playing else { return }
            self.step += 1
            // 표현 반복 사이는 짧게, 뜻·원문 뒤는 설정한 사이
            let short = self.step < self.repeats
            self.gapTask?.cancel()
            self.gapTask = Task { [gap = short ? 0.35 : self.gap] in
                try? await Task.sleep(for: .seconds(gap))
                guard !Task.isCancelled else { return }
                self.speakStep()
            }
        }
    }

    // MARK: 오디오 세션·잠금 화면
    private func activateSession() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .spokenAudio, options: [])
            try s.setActive(true)
        } catch { AppLog.shared.warn("tape", "audio session: \(error.localizedDescription)") }
    }
    private func setUpRemote() {
        guard !remoteSetUp else { return }
        remoteSetUp = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.play() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.prev() }; return .success }
    }
    private func updateNowPlaying() {
        guard let p = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: (p.seq.map { "#\($0) · " } ?? "") + p.phrase,
            MPMediaItemPropertyArtist: p.meaning,
            MPMediaItemPropertyAlbumTitle: "표현장 테이프 · \(index + 1)/\(items.count)",
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        #if targetEnvironment(macCatalyst)
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
        #endif
    }
    /// 가능하면 고품질(premium > enhanced) 목소리, 이름이 맞으면 그것부터
    private static func bestVoice(lang: String, prefer: [String]) -> AVSpeechSynthesisVoice? {
        let vs = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang }
        func q(_ v: AVSpeechSynthesisVoice) -> Int { v.quality == .premium ? 2 : v.quality == .enhanced ? 1 : 0 }
        let sorted = vs.sorted { a, b in
            let (pa, pb) = (prefer.firstIndex { a.name.contains($0) } ?? 99, prefer.firstIndex { b.name.contains($0) } ?? 99)
            return q(a) != q(b) ? q(a) > q(b) : pa < pb
        }
        return sorted.first ?? AVSpeechSynthesisVoice(language: lang)
    }
}
