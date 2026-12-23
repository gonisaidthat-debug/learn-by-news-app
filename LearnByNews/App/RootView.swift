import SwiftUI
import LocalAuthentication

/// 로그인 상태. 웹 App.tsx의 authed + Face ID 잠금
@MainActor
final class AuthModel: ObservableObject {
    enum State { case unknown, loggedOut, locked, loggedIn }
    @Published var state: State = .unknown
    @Published var lockErr: String?
    private var backgroundedAt: Date?
    /// 백그라운드에 이보다 오래 있었으면 돌아올 때 다시 잠근다
    static let relockAfter: TimeInterval = 120

    static let biometricKey = "lbn_biometric_lock"
    /// Face ID로 잠그기 (기본 켬)
    var biometricEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.biometricKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.biometricKey); objectWillChange.send() }
    }
    static var biometricAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }
    static var biometricName: String {
        let c = LAContext(); _ = c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch c.biometryType { case .faceID: return "Face ID"; case .touchID: return "Touch ID"; case .opticID: return "Optic ID"; default: return "기기 암호" }
    }

    init() {
        NotificationCenter.default.addObserver(forName: .lbnUnauthorized, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.state = .loggedOut }
        }
    }

    func check() async {
        Keychain.selfTest()
        API.token = Keychain.get()
        guard API.token != nil else { state = .loggedOut; return }
        if biometricEnabled && Self.biometricAvailable {
            state = .locked
            // 맥: 프롬프트를 자동으로 띄우지 않고 잠금 화면만 둔다 (버튼을 누르면 Touch ID/암호). 아이폰: Face ID 자동
            if !Self.isMac { await unlock() }
            return
        }
        await enter()
    }

    #if targetEnvironment(macCatalyst)
    static let isMac = true
    #else
    static let isMac = false
    #endif

    /// 저장된 비밀번호가 있으면 바로 들어간다(캐시로 오프라인에서도 홈·공책이 열려야 한다).
    /// 서버 확인(GET /api/auth)은 들어간 뒤 뒤에서: 401이면 비밀번호를 지우고 로그인 화면으로, 네트워크 오류면 그대로.
    /// 예전엔 확인이 끝나야 들어갔는데, 연결은 있어도 인터넷이 안 되는 상태(와이파이만 붙음·전파 약함)에서는 요청이 120초까지 기다려 잠금 화면에 멈춰 있었다(2026-11-15)
    private func enter() async {
        state = .loggedIn
        guard Connectivity.shared.isOnline else { AppLog.shared.info("auth", "entered offline (no server check)"); return }
        do { try await API.shared.checkAuth() }
        catch APIError.unauthorized { state = .loggedOut }   // send()가 Keychain을 지우고 lbnUnauthorized도 보낸다
        catch { AppLog.shared.warn("auth", "server check failed, staying in: \(error.localizedDescription)") }
    }

    /// Face ID(안 되면 기기 암호)로 본인 확인
    func unlock() async {
        guard state == .locked else { return }
        lockErr = nil
        let ctx = LAContext()
        ctx.localizedCancelTitle = "비밀번호로 들어가기"
        do {
            let ok = try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "저장된 비밀번호로 들어갑니다")
            if ok { AppLog.shared.info("auth", "biometric ok"); await enter() }
        } catch let e as LAError where e.code == .userCancel || e.code == .userFallback {
            // 비밀번호 직접 입력으로
            state = .loggedOut
        } catch {
            AppLog.shared.warn("auth", "biometric failed: \(error.localizedDescription)")
            lockErr = error.localizedDescription
        }
    }

    /// 백그라운드 전환 추적. 오래 비웠으면 돌아올 때 다시 잠근다
    func didEnterBackground() { backgroundedAt = Date() }
    func willEnterForeground() {
        guard state == .loggedIn, biometricEnabled, Self.biometricAvailable, let t = backgroundedAt, Date().timeIntervalSince(t) > Self.relockAfter else { return }
        backgroundedAt = nil
        state = .locked
        // 맥은 화면이 켜질 때마다 프롬프트가 뜨면 성가시다 → 잠금 화면만 보여 주고 기다린다
        if !Self.isMac { Task { await unlock() } }
    }

    /// 비밀번호로 로그인. 앞뒤 공백·개행은 잘라낸다. 값은 로그에 남기지 않고 길이만 남긴다
    func login(_ raw: String) async -> String? {
        let pw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        API.token = pw
        let saved = Keychain.set(pw)
        AppLog.shared.info("auth", "login try", ["chars": "\(pw.count)", "utf8": "\(pw.utf8.count)", "trimmed": "\(pw.count != raw.count)", "keychainSaved": "\(saved)"])
        do { try await API.shared.checkAuth(); state = .loggedIn; AppLog.shared.info("auth", "login ok"); return nil }
        catch APIError.unauthorized { API.token = nil; return "비밀번호가 틀렸습니다" }
        catch let e as APIError where e.isNetwork { API.token = nil; Keychain.delete(); AppLog.shared.error("auth", "login network failure: \(e.localizedDescription)"); return "서버에 연결할 수 없다: \(e.localizedDescription)" }
        catch { API.token = nil; Keychain.delete(); AppLog.shared.error("auth", "login failed: \(error.localizedDescription)"); return "서버 오류: \(error.localizedDescription)" }
    }

    func logout() { API.token = nil; Keychain.delete(); state = .loggedOut }
}

enum Route: Hashable {
    /// restartAfter: 처음부터 다시 쓰기 순회로 연다. 0이면 첫 문장부터, n이면 앞 n문장은 끝난 것으로 두고 n+1번째부터
    /// browse: 열람 모드(전체 문장 + 최신 번역·첨삭·이전 시도, 입력 없음). focus가 있으면 그 문장으로 스크롤
    /// round: 회차 열람(n번째 총평 시각까지의 마지막 시도로 보여준다). browse와 함께 쓴다
    case notebook(id: String, focus: String? = nil, restartAfter: Int? = nil, browse: Bool = false, round: Int? = nil)
    /// newReview: 기존 총평이 있어도 새 총평을 자동 요청한다 (처음부터 다시 쓰기가 끝났을 때)
    case done(id: String, newReview: Bool = false)
}

/// 탭·화면 이동. 시험지·기록에서 "공책에서 보기"처럼 탭을 건너 이동할 때 쓴다
@MainActor
final class Router: ObservableObject {
    /// 탭 다섯: 기사 · 표현(표현장 | 시험지) · 약점 · 응용 · 기록 (goni 2026-12-23 D안 "D로 해줘" — 약점을 웹처럼 1층에 두려고 표현장·시험지를 한 탭으로 묶었다)
    enum Tab: Hashable { case shelf, phrases, weak, drills, log }
    /// 설정은 탭이 아니라 기사 탭 오른쪽 위 톱니 → 시트 (탭이 6개면 iPhone에서 "More"로 밀린다)
    @Published var showSettings = false
    /// 표현 탭이 시험지를 보이는지(기기에 기억). 시험지로 가려면 `openQuiz()`
    @Published var phrasesQuiz = UserDefaults.standard.bool(forKey: "lbn_phrases_quiz") { didSet { UserDefaults.standard.set(phrasesQuiz, forKey: "lbn_phrases_quiz") } }
    @Published var tab: Tab = .shelf
    @Published var shelfPath: [Route] = []
    /// ⌘N: 공책 목록의 붙여넣기 칸으로 포커스
    @Published var newNotebookRequest = 0
    /// 약점 탭(설계 16장 다시 쓰기). 총평의 "이 갈래 다시 쓰기 →"가 갈래를 들고 여기로 온다
    @Published var weakKind: WeakKind?
    @Published var weakRequest = 0

    func newNotebook() { tab = .shelf; shelfPath = []; newNotebookRequest += 1 }
    func openWeak(_ kind: WeakKind?) { weakKind = kind; tab = .weak; weakRequest += 1 }
    func openQuiz() { phrasesQuiz = true; tab = .phrases }

    init() {
        #if DEBUG
        // 화면 확인용: LBN_ROUTE=notebook:a1 | notebook:a1:s2 | done:a2 | restart:a2 | phrases | quiz | drills | weak[:<갈래>] | log | structures | settings
        if ProcessInfo.processInfo.environment["LBN_SESSION"] == "1" { SessionStore.start = Date().ms - 600_000; SessionModel.shared.start = SessionStore.start }
        if let r = ProcessInfo.processInfo.environment["LBN_ROUTE"] {
            let p = r.split(separator: ":").map(String.init)
            switch p[0] {
            case "notebook": shelfPath = [.notebook(id: p[1], focus: p.count > 2 ? p[2] : nil)]
            case "done": shelfPath = [.done(id: p[1])]
            case "browse": shelfPath = [.notebook(id: p[1], browse: true, round: p.count > 2 ? Int(p[2]) : nil)]
            case "restart": shelfPath = [.notebook(id: p[1], restartAfter: Int(p.count > 2 ? p[2] : "0") ?? 0)]
            case "phrases": tab = .phrases; phrasesQuiz = false
            case "quiz": tab = .phrases; phrasesQuiz = true
            case "drills": tab = .drills
            case "weak": tab = .weak; weakKind = p.count > 1 ? WeakKind(rawValue: p[1]) : nil
            case "log":   // 날짜 보기로. LBN_LOGMODE=article 이면 기사 보기로
                tab = .log; UserDefaults.standard.set(false, forKey: "lbn_log_structures")
                UserDefaults.standard.set(ProcessInfo.processInfo.environment["LBN_LOGMODE"] == "article", forKey: "lbn_log_mode")
            case "structures": tab = .log; UserDefaults.standard.set(true, forKey: "lbn_log_structures")
            case "settings": showSettings = true
            default: break
            }
        }
        #endif
    }

    func open(_ r: Route) {
        tab = .shelf
        shelfPath = [r]
    }
}

struct RootView: View {
    @EnvironmentObject var auth: AuthModel
    @EnvironmentObject var router: Router

    var body: some View {
        Group {
            switch auth.state {
            case .unknown: Theme.desk.ignoresSafeArea()
            case .loggedOut: LoginView()
            // 잠금은 탭 위에 덮는다(바꿔치기하지 않는다): 바꿔치기하면 공책 등 화면 트리가 통째로 새로 만들어져 보던 자리·펼친 상태가 사라졌다
            // (goni 2026-11-24 "백그라운드 전환하고 다시 보면 그 위치가 기억되지 않는" — 2분 넘게 비우면 Face ID 재잠금이 걸리는 경우)
            case .locked, .loggedIn: MainTabs().overlay { if auth.state == .locked { LockView() } }
            }
        }
        .task { await auth.check() }
        .onAppear { Self.applyMacWindowSize() }
        .onChange(of: auth.state) { _, st in if st == .loggedIn { Task { await SyncManager.shared.autoSync() } } }
    }

    /// 맥(Catalyst): 창 최소 크기 720×600
    static func applyMacWindowSize() {
        #if targetEnvironment(macCatalyst)
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.sizeRestrictions?.minimumSize = CGSize(width: 720, height: 600)
            scene.titlebar?.titleVisibility = .hidden
        }
        #endif
    }
}

/// Face ID 확인 중 화면. 실패하면 다시 시도하거나 비밀번호로.
struct LockView: View {
    @EnvironmentObject var auth: AuthModel
    var body: some View {
        ZStack {
            Theme.desk.ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Learn by News").font(Theme.hand(34)).foregroundStyle(Theme.ink)
                Image(systemName: "faceid").font(.system(size: 44)).foregroundStyle(Theme.pencil)
                if let e = auth.lockErr { ErrorText(message: e) }
                Tiny(title: "\(AuthModel.biometricName)로 열기", color: Theme.red, size: 24) { Task { await auth.unlock() } }
                    .keyboardShortcut(.defaultAction)   // 맥: Enter로도 연다
                Tiny(title: "비밀번호로 들어가기", size: 20) { auth.state = .loggedOut }
            }
        }
    }
}

struct MainTabs: View {
    @EnvironmentObject var router: Router
    var body: some View {
        TabView(selection: $router.tab) {
            ShelfView().studyDot().tabItem { Label("기사", systemImage: "book.closed") }.tag(Router.Tab.shelf)
            PhrasesTab().studyDot().tabItem { Label("표현", systemImage: "note.text") }.tag(Router.Tab.phrases)
            WeakView().studyDot().tabItem { Label("약점", systemImage: "arrow.uturn.backward") }.tag(Router.Tab.weak)
            DrillsView().studyDot().tabItem { Label("응용", systemImage: "pencil.and.outline") }.tag(Router.Tab.drills)
            ActivityLogView().studyDot().tabItem { Label("기록", systemImage: "calendar") }.tag(Router.Tab.log)
        }
        .tint(Theme.red)
        .keyboardDismissBar()    // goni 2026-11-24 "키보드가 안 내려가면 아래 네비를 누를 수 없는 경우들이" (표현장 검색란 등)
        .tabBarAlwaysVisible()   // goni 2026-11-20 "플로팅 메뉴가 상시 떠 있으면": iOS 26 탭 바가 스크롤로 작아지지 않게 못 박는다 (StudyDot·네비 바는 원래 고정)
        .sheet(isPresented: $router.showSettings) { SettingsView().keyboardDismissBar() }
        .task { await SessionModel.shared.loadStart() }   // 공부 상태(StudyDot)는 모든 탭에 보이므로 서버 시작점을 여기서 한 번 맞춘다 (기사 탭 load에만 맡기면 다른 탭으로 열었을 때 옛 캐시가 보인다)
    }
}

/// 표현 탭 = 표현장 | 시험지 (goni 2026-12-23 D안: 약점을 1층 탭으로 두려고 둘을 한 탭에). 맨 위 전환, 고른 쪽은 기기에 기억
struct PhrasesTab: View {
    @EnvironmentObject var router: Router
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Tiny(title: "표현장", color: router.phrasesQuiz ? Theme.pencil : Theme.ink, size: 22) { router.phrasesQuiz = false }
                    .overlay(alignment: .bottom) { if !router.phrasesQuiz { Rectangle().fill(Theme.red).frame(height: 2) } }
                Tiny(title: "시험지", color: router.phrasesQuiz ? Theme.ink : Theme.pencil, size: 22) { router.phrasesQuiz = true }
                    .overlay(alignment: .bottom) { if router.phrasesQuiz { Rectangle().fill(Theme.red).frame(height: 2) } }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24).padding(.top, 8)
            .readableWidth()
            if router.phrasesQuiz { QuizView() } else { PhrasesView() }
        }
        .background(Theme.desk.ignoresSafeArea())
    }
}

extension View {
    /// 키보드가 떠 있는 동안 그 바로 위 오른쪽에 "키보드 내리기 ⌄" 버튼 + 스크롤로 내리기 (goni 2026-11-24 "키보드 쓸 수 있는 곳에서 키보드가 안내려가면 아래 네비를 누를 수 없는 경우들이").
    /// 표현장 검색란처럼 내릴 수단이 없는 입력란에서 키보드가 탭 바·StudyDot을 가렸다. SwiftUI의 `.toolbar(placement: .keyboard)`는 TabView 루트에 붙이면 안 떠서
    /// 키보드 알림(높이)으로 직접 띄운다. 시트는 호스팅이 따로라 시트 본문에도 붙인다. 맥(하드웨어 키보드)에선 안 뜬다
    func keyboardDismissBar() -> some View {
        self.scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .bottomLeading) { KeyboardDismissButton() }   // 안전 영역이 키보드만큼 줄어 overlay 바닥이 곧 키보드 위. 오른쪽은 StudyDot이 있어 왼쪽에
    }
    /// 탭 바를 스크롤 방향과 상관없이 늘 그대로 (iOS 26 Liquid Glass 탭 바의 최소화 동작을 끈다. 그 아래 버전은 원래 고정)
    @ViewBuilder func tabBarAlwaysVisible() -> some View {
        if #available(iOS 26.0, *) { self.tabBarMinimizeBehavior(.never) } else { self }
    }
}

/// 키보드가 올라와 있을 때만 보이는 작은 "키보드 내리기 ⌄" 캡슐 (keyboardWillShow/Hide로 켜고 끈다)
struct KeyboardDismissButton: View {
    @State private var height: CGFloat = 0
    var body: some View {
        Group {
            if height > 0 {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                } label: {
                    Text("키보드 내리기 ⌄").font(Theme.hand(17)).foregroundStyle(Theme.red)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Capsule().fill(Theme.paper))
                        .overlay(Capsule().strokeBorder(Theme.red.opacity(0.6), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.leading, 12).padding(.bottom, 6)
                .transition(.opacity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { n in
            if let f = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue { withAnimation(.easeOut(duration: 0.2)) { height = f.height } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in withAnimation(.easeOut(duration: 0.2)) { height = 0 } }
    }
}
