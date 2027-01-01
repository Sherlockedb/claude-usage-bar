// Claude 套餐用量菜单栏小工具
// 数据来源：Claude Code 登录后存进钥匙串的 OAuth token + /api/oauth/usage（非公开接口，字段可能变动）
// 安全约束：token 只在内存里用于请求头，绝不打印、不落盘；token 过期时不自行刷新（刷新会轮换 refresh token，可能把 Claude Code 挤下线）

import AppKit
import Foundation
import SwiftUI

// MARK: - 常量

enum Config {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!   // 只用来取席位类型，同样是非公开接口
    static let webUsageURL = URL(string: "https://claude.ai/settings/usage")!
    static let keychainService = "Claude Code-credentials"
    static let betaHeader = "oauth-2025-04-20"
    /// 版本号只在 build.sh 里维护，运行时从 Info.plist 读；直接运行裸二进制时没有 Info.plist
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static let commitKey = "GitCommit"            // 以下两项由 build.sh 写入 Info.plist
    static let repositoryURLKey = "RepositoryURL"
    static let userAgent = "claude-usage-bar/\(version)"
    static let refreshIntervalSeconds: TimeInterval = 300   // 5 分钟拉一次，避免频繁请求
    static let requestTimeoutSeconds: TimeInterval = 15
    static let fallbackWarningPercent = 75.0                // 接口没给 meter 阈值时的兜底
    static let fallbackCriticalPercent = 90.0
    static let popoverWidth: CGFloat = 320
    static let minSecondsBetweenOpenRefresh: TimeInterval = 60   // 打开面板时最多每分钟刷新一次
    static let profileRefreshIntervalSeconds: TimeInterval = 86_400   // 席位类型很少变，成功后一天刷新一次
    static let mockPathVariable = "CLAUDE_USAGE_MOCK"       // 开发用：指向 JSON 时不读钥匙串、不发请求、不碰缓存
    static let profileRetryAfterFailureSeconds: TimeInterval = 3_600  // 失败后一小时再试，避免每 5 分钟打一次
}

enum Palette {
    static let brand = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)   // Claude 橙
    static let warning = NSColor(srgbRed: 0xE5 / 255, green: 0xA1 / 255, blue: 0x00 / 255, alpha: 1)
    static let critical = NSColor.systemRed

    /// 双环仪表的卡片底色，深浅色各一套
    static let gaugeCard = dynamic(light: NSColor(white: 1, alpha: 0.92), dark: NSColor(white: 1, alpha: 0.08))

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}

// MARK: - 数据模型（只解析需要的字段，其余忽略）

struct Credentials: Decodable {
    struct OAuth: Decodable {
        let accessToken: String
        let expiresAt: Double?          // 访问 token 过期时间，毫秒时间戳
        let refreshTokenExpiresAt: Double?   // refresh token 过期时间，毫秒时间戳；过了就只能重新 /login
        let subscriptionType: String?
    }
    let claudeAiOauth: OAuth
}

/// /api/oauth/profile 还会返回邮箱、姓名、组织名等，这里刻意只声明 seat_tier，其余字段不解析、不保存
struct ProfileResponse: Decodable {
    struct Organization: Decodable {
        let seatTier: String?
        enum CodingKeys: String, CodingKey { case seatTier = "seat_tier" }
    }
    let organization: Organization?
}

struct UsageWindow: Codable {
    let utilization: Double?
    let resetsAt: String?
    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }
}

struct Meter: Codable {
    let warning: Double?
    let critical: Double?
}

struct BreakdownRow: Codable {
    let displayName: String
    let percentOfLimit: Double?
    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case percentOfLimit = "percent_of_limit"
    }
}

struct Breakdown: Codable {
    let rows: [BreakdownRow]?
}

struct ExtraUsage: Codable {
    let isEnabled: Bool?
    enum CodingKeys: String, CodingKey { case isEnabled = "is_enabled" }
}

struct UsageResponse: Codable {
    let fiveHour: UsageWindow?
    let sevenDay: UsageWindow?
    let sevenDayOpus: UsageWindow?
    let sevenDaySonnet: UsageWindow?
    let meter: Meter?
    let sevenDayBreakdown: Breakdown?
    let extraUsage: ExtraUsage?
    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDayOpus = "seven_day_opus"
        case sevenDaySonnet = "seven_day_sonnet"
        case meter
        case sevenDayBreakdown = "seven_day_breakdown"
        case extraUsage = "extra_usage"
    }
}

/// 错误只保存原因，文案在渲染时按当前语言生成，切换语言后已显示的错误也会跟着变
enum UsageError: Error {
    case keychainUnavailable(Int32)
    case credentialsMalformed
    case tokenExpired     // 访问 token 过期，跑一次 claude 会自动换新
    case loginExpired     // refresh token 也过期，必须重新登录
    case http(Int)
    case network(String?)   // nil 表示没有 HTTP 响应
    case decode(String)
}

// MARK: - 设置（界面语言、菜单栏样式）

/// 用户在面板里选的语言；存进 UserDefaults
enum LanguagePreference: String, CaseIterable, Identifiable {
    case system, zh, en
    var id: String { rawValue }
}

/// 实际用于渲染的语言
enum Lang {
    case zh, en

    /// 系统首选语言是中文（简/繁任意地区）就用中文，其余一律英文
    static func fromSystem() -> Lang {
        guard let first = Locale.preferredLanguages.first else { return .en }
        return first.lowercased().hasPrefix("zh") ? .zh : .en
    }
}

/// 菜单栏样式：用量环 + 两行小字数字 / 只有用量环（外环本周、中心饼图 5 小时）/ 两行“彩色 C + 周期 + 百分比”
enum BarDisplayMode: String, CaseIterable, Identifiable {
    case ringsAndNumbers, ringsOnly, coloredMarks
    var id: String { rawValue }
}

/// 面板用量区的样式：横条卡片 / 双环仪表，其余布局相同
enum PanelStyle: String, CaseIterable, Identifiable {
    case bars, gauges
    var id: String { rawValue }
}

final class AppSettings: ObservableObject {
    static let languageKey = "languagePreference"
    static let barModeKey = "barDisplayMode"
    static let panelStyleKey = "panelStyle"

    @Published var languagePreference: LanguagePreference {
        didSet {
            UserDefaults.standard.set(languagePreference.rawValue, forKey: Self.languageKey)
            onChange?()
        }
    }
    @Published var barMode: BarDisplayMode {
        didSet {
            UserDefaults.standard.set(barMode.rawValue, forKey: Self.barModeKey)
            onChange?()
        }
    }
    @Published var panelStyle: PanelStyle {
        didSet { UserDefaults.standard.set(panelStyle.rawValue, forKey: Self.panelStyleKey) }   // 面板靠 @Published 更新，菜单栏不受影响
    }
    var onChange: (() -> Void)?
    private var localeObserver: NSObjectProtocol?

    init() {
        // 存储值不认识（手改、旧版本等）时回落到默认值
        let defaults = UserDefaults.standard
        languagePreference = defaults.string(forKey: Self.languageKey).flatMap(LanguagePreference.init(rawValue:)) ?? .system
        barMode = defaults.string(forKey: Self.barModeKey).flatMap(BarDisplayMode.init(rawValue:)) ?? .ringsAndNumbers
        panelStyle = defaults.string(forKey: Self.panelStyleKey).flatMap(PanelStyle.init(rawValue:)) ?? .bars
        // 系统语言/地区变化时，“跟随系统”模式需要重绘
        localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.languagePreference == .system else { return }
            self.objectWillChange.send()
            self.onChange?()
        }
    }

    deinit {
        if let observer = localeObserver { NotificationCenter.default.removeObserver(observer) }
    }

    var lang: Lang {
        switch languagePreference {
        case .system: return Lang.fromSystem()
        case .zh: return .zh
        case .en: return .en
        }
    }

    var strings: Strings { Strings(lang: lang) }
}

/// 全部界面文案。中英成对写在一起，新增文案时不容易漏翻
struct Strings {
    let lang: Lang

    private func t(_ zh: String, _ en: String) -> String { lang == .zh ? zh : en }

    var appTitle: String { t("Claude 用量", "Claude Usage") }
    var refreshHelp: String { t("立即刷新（⌘R）", "Refresh now (⌘R)") }
    var periodWeek: String { t("本周", "7 days") }
    var periodFiveHour: String { t("5 小时", "5 hours") }
    var weekAllModels: String { t("本周 · 全部模型", "7 days · All models") }
    var weekOpus: String { t("本周 · Opus", "7 days · Opus") }
    var weekSonnet: String { t("本周 · Sonnet", "7 days · Sonnet") }
    var weeklyBreakdown: String { t("本周额度去向", "Where this week's usage went") }
    var extraUsage: String { t("超额用量", "Extra usage") }
    var enabled: String { t("已开启", "On") }
    var disabled: String { t("未开启", "Off") }
    func updatedAt(_ time: String) -> String { t("更新于 \(time)", "Updated \(time)") }
    var webDetails: String { t("网页详情", "Details") }
    var quit: String { t("退出", "Quit") }
    var aboutMenuItem: String { t("关于 Claude Usage…", "About Claude Usage…") }
    var aboutDisclaimer: String { t("非官方应用，与 Anthropic 无关。", "Unofficial. Not affiliated with Anthropic.") }
    var settingsHelp: String { t("设置", "Settings") }
    var languageSection: String { t("语言", "Language") }
    var barModeSection: String { t("菜单栏", "Menu bar") }
    func barModeName(_ m: BarDisplayMode) -> String {
        switch m {
        case .ringsAndNumbers: return t("圆环 + 数字", "Rings + numbers")
        case .ringsOnly: return t("仅圆环", "Rings only")
        case .coloredMarks: return t("C 标记 + 数字", "C marks + numbers")
        }
    }
    var panelStyleSection: String { t("面板", "Panel") }
    func panelStyleName(_ p: PanelStyle) -> String {
        switch p {
        case .bars: return t("横条卡片", "Bar cards")
        case .gauges: return t("双环仪表", "Dual gauges")
        }
    }
    /// 菜单栏悬停提示：圆环样式下说明两个圆环分别代表什么，极简模式下靠它认读
    func barTooltip(fiveHour: String, week: String, mode: BarDisplayMode) -> String {
        if mode == .coloredMarks {
            return t("Claude 套餐用量\n本周 \(week)\n5 小时 \(fiveHour)",
                     "Claude plan usage\n7 days \(week)\n5 hours \(fiveHour)")
        }
        return t("Claude 套餐用量\n外环 · 本周 \(week)\n中心 · 5 小时 \(fiveHour)",
          "Claude plan usage\nOuter ring · 7 days \(week)\nCenter · 5 hours \(fiveHour)")
    }

    /// 语言选项名：具体语言始终用其本身的写法，方便看不懂当前语言的人找到自己的
    func optionName(_ p: LanguagePreference) -> String {
        switch p {
        case .system: return t("跟随系统", "System default")
        case .zh: return "中文"
        case .en: return "English"
        }
    }

    // 菜单栏的周期标签，各样式共用，保持简短；统一本周在上、5 小时在下
    var barWeekLabel: String { t("本周", "7d") }
    var barFiveHourLabel: String { t("5时", "5h") }

    // “双环仪表”面板
    func remaining(_ percent: String) -> String { t("剩余 \(percent)", "\(percent) left") }
    func resets(at: String) -> String { t("\(at) 重置", "Resets \(at)") }

    // 倒计时与重置时间
    var resetUnknown: String { t("重置时间未知", "Reset time unknown") }
    func countdown(days: Int, hours: Int, mins: Int) -> String {
        if days > 0 { return t("\(days) 天 \(hours) 小时", "\(days)d \(hours)h") }
        if hours > 0 { return t("\(hours) 小时 \(mins) 分", "\(hours)h \(mins)m") }
        return t("\(mins) 分钟", "\(mins)m")
    }
    func today(_ time: String) -> String { t("今天 \(time)", "today \(time)") }
    func resets(in countdown: String, at: String) -> String {
        t("\(countdown)后重置 · \(at)", "Resets in \(countdown) · \(at)")
    }
    var dateLocale: Locale { Locale(identifier: lang == .zh ? "zh_CN" : "en_US") }
    var dayAndTimeFormat: String { lang == .zh ? "M月d日 EEE HH:mm" : "EEE, MMM d HH:mm" }

    func describe(_ error: Error) -> String {
        guard let e = error as? UsageError else { return error.localizedDescription }
        switch e {
        case .keychainUnavailable(let code):
            return t("读不到 Claude Code 登录信息（security 退出码 \(code)），先在终端运行 claude 登录",
                     "Can't read Claude Code login (security exit code \(code)). Run claude in a terminal to sign in first.")
        case .credentialsMalformed:
            return t("钥匙串里的登录信息格式不认识", "Unrecognized login data format in Keychain.")
        case .tokenExpired:
            return t("token 已过期：在终端随便跑一次 claude 即可自动刷新",
                     "Token expired. Run claude once in a terminal to refresh it.")
        case .loginExpired:
            return t("登录已失效：在终端运行 claude 并执行 /login 重新登录",
                     "Login expired. Run claude in a terminal and use /login to sign in again.")
        case .http(403):
            return t("无权访问用量（403）：订阅可能已失效，或已不在该团队中",
                     "No access to usage (403). Your subscription may have ended or you may have left the team.")
        case .http(401):
            return t("认证失败（401）：在终端跑一次 claude 刷新登录",
                     "Authentication failed (401). Run claude in a terminal to refresh your login.")
        case .http(429):
            return t("请求太频繁（429），稍后自动重试", "Rate limited (429). Will retry automatically.")
        case .http(let code):
            return t("接口返回 HTTP \(code)", "Server returned HTTP \(code).")
        case .network(let msg?):
            return t("网络错误：\(msg)", "Network error: \(msg)")
        case .network(nil):
            return t("网络错误：没有 HTTP 响应", "Network error: no HTTP response.")
        case .decode(let msg):
            return t("返回格式变了，解析失败：\(msg)", "Response format changed, failed to parse: \(msg)")
        }
    }
}

// MARK: - 取数

enum UsageClient {
    /// 通过系统自带的 security 命令读钥匙串，避免未签名 App 直接访问钥匙串时反复弹授权框
    static func loadCredentials() throws -> Credentials.OAuth {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", Config.keychainService, "-w"]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()   // 丢弃 stderr，不输出任何内容
        do {
            try process.run()
        } catch {
            throw UsageError.keychainUnavailable(-1)
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UsageError.keychainUnavailable(process.terminationStatus)
        }
        guard let creds = try? JSONDecoder().decode(Credentials.self, from: data) else {
            throw UsageError.credentialsMalformed
        }
        // 只判断、不刷新：刷新会轮换 refresh token，可能把 Claude Code 挤下线
        if let refreshMs = creds.claudeAiOauth.refreshTokenExpiresAt,
           Date(timeIntervalSince1970: refreshMs / 1000) < Date() {
            throw UsageError.loginExpired
        }
        if let expiresMs = creds.claudeAiOauth.expiresAt,
           Date(timeIntervalSince1970: expiresMs / 1000) < Date() {
            throw UsageError.tokenExpired
        }
        return creds.claudeAiOauth
    }

    /// 在后台队列执行，completion 也在后台回调
    static func fetch(completion: @escaping (Result<(UsageResponse, String?), Error>) -> Void) {
        if let path = MockFixture.path {
            completion(Result { let mock = try MockFixture.load(path); return (try mock.response(), mock.plan) })
            return
        }
        get(Config.usageURL, as: UsageResponse.self) { result in
            completion(result.map { usage, oauth in (usage, oauth.subscriptionType) })
        }
    }

    /// 席位类型，如 team_standard / team_premium；接口没有该字段时为 nil
    static func fetchSeatTier(completion: @escaping (Result<String?, Error>) -> Void) {
        if let path = MockFixture.path {
            completion(Result { try MockFixture.load(path).seatTier })
            return
        }
        get(Config.profileURL, as: ProfileResponse.self) { result in
            completion(result.map { profile, _ in profile.organization?.seatTier })
        }
    }

    /// 读凭据 + 带 OAuth 头 GET + 解码；在后台队列执行，completion 也在后台回调
    private static func get<T: Decodable>(_ url: URL, as type: T.Type,
                                          completion: @escaping (Result<(T, Credentials.OAuth), Error>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let oauth: Credentials.OAuth
            do {
                oauth = try loadCredentials()
            } catch {
                completion(.failure(error))
                return
            }
            var request = URLRequest(url: url, timeoutInterval: Config.requestTimeoutSeconds)
            request.setValue("Bearer \(oauth.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(Config.betaHeader, forHTTPHeaderField: "anthropic-beta")
            request.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")

            URLSession.shared.dataTask(with: request) { data, response, error in
                if let error = error {
                    completion(.failure(UsageError.network(error.localizedDescription)))
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    completion(.failure(UsageError.network(nil)))
                    return
                }
                guard http.statusCode == 200, let data = data else {
                    completion(.failure(UsageError.http(http.statusCode)))
                    return
                }
                do {
                    let decoded = try JSONDecoder().decode(T.self, from: data)
                    completion(.success((decoded, oauth)))
                } catch {
                    completion(.failure(UsageError.decode(error.localizedDescription)))
                }
            }.resume()
        }
    }
}

// MARK: - 本地缓存与开发用模拟数据

/// 上次成功的用量，重启后先显示它。只含用量、套餐和席位，绝不包含 token
struct CacheEntry: Codable {
    let usage: UsageResponse
    let plan: String?
    let seatTier: String?
    let savedAt: Date
    let seatTierFetchedAt: Date?
}

enum UsageCache {
    private static let directoryPermissions = 0o700
    private static let filePermissions = 0o600

    private static func fileURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("ClaudeUsageBar", isDirectory: true)
            .appendingPathComponent("usage-cache.json")
    }

    /// 没有缓存或读取失败都返回 nil，照常走网络
    static func load() -> CacheEntry? {
        do {
            let url = try fileURL()
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try JSONDecoder().decode(CacheEntry.self, from: Data(contentsOf: url))
        } catch {
            FileHandle.standardError.write("用量缓存读取失败，忽略：\(error)\n".data(using: .utf8)!)
            return nil
        }
    }

    static func save(_ entry: CacheEntry) {
        do {
            let url = try fileURL()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: directoryPermissions])
            try JSONEncoder().encode(entry).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: filePermissions], ofItemAtPath: url.path)
        } catch {
            FileHandle.standardError.write("用量缓存写入失败：\(error)\n".data(using: .utf8)!)
        }
    }
}

/// 模拟数据文件。只有 usage：请求成功；只有 http_status：请求失败；两者都有：已有旧数据、但刷新失败
struct MockFixture: Decodable {
    let plan: String?
    let seatTier: String?
    let usage: UsageResponse?
    let httpStatus: Int?
    enum CodingKeys: String, CodingKey {
        case plan, usage
        case seatTier = "seat_tier"
        case httpStatus = "http_status"
    }

    static let path = ProcessInfo.processInfo.environment[Config.mockPathVariable]

    static func load(_ path: String) throws -> MockFixture {
        do {
            let raw = try String(contentsOfFile: path, encoding: .utf8)
            return try JSONDecoder().decode(MockFixture.self, from: Data(try resolvingRelativeTimes(raw).utf8))
        } catch {
            throw UsageError.decode("mock: \(error)")
        }
    }

    /// "+90m" 换成 90 分钟后的时刻，这样倒计时不会随日期过期
    private static func resolvingRelativeTimes(_ raw: String) throws -> String {
        let pattern = try NSRegularExpression(pattern: "\"\\+(\\d+)m\"")
        var result = raw
        for match in pattern.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).reversed() {
            guard let whole = Range(match.range, in: raw), let digits = Range(match.range(at: 1), in: raw),
                  let minutes = Double(raw[digits]) else { continue }
            let time = ISO8601DateFormatter().string(from: Date().addingTimeInterval(minutes * 60))
            result.replaceSubrange(whole, with: "\"\(time)\"")
        }
        return result
    }

    func response() throws -> UsageResponse {
        if let status = httpStatus { throw UsageError.http(status) }
        guard let usage = usage else { throw UsageError.decode("mock: usage missing") }
        return usage
    }
}

// MARK: - 状态

enum Severity {
    case normal, warning, critical

    var nsColor: NSColor {
        switch self {
        case .normal: return Palette.brand
        case .warning: return Palette.warning
        case .critical: return Palette.critical
        }
    }
    var color: Color { Color(nsColor: nsColor) }
}

final class UsageStore: ObservableObject {
    @Published private(set) var usage: UsageResponse?
    @Published private(set) var plan: String?
    @Published private(set) var seatTier: String?
    private var nextProfileFetch = Date.distantPast
    private var seatTierFetchedAt: Date?
    private var isLoadingProfile = false
    @Published private(set) var lastError: Error?   // 原始错误；文案在渲染时按当前语言生成
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isLoading = false

    var onChange: (() -> Void)?

    /// 启动：先恢复上次的数据；数据还在一个刷新周期内就不再请求，避免反复重启触发限流
    func start() {
        if let path = MockFixture.path {
            if let mock = try? MockFixture.load(path), mock.httpStatus != nil, let usage = mock.usage {   // 文件有问题时由 refresh 报错
                usageRestored(from: CacheEntry(usage: usage, plan: mock.plan, seatTier: mock.seatTier, savedAt: Date(), seatTierFetchedAt: nil))
            }
            refresh()
            return
        }
        guard let entry = UsageCache.load() else { return refresh() }
        usageRestored(from: entry)
        let age = Date().timeIntervalSince(entry.savedAt)
        if age < 0 || age >= Config.refreshIntervalSeconds { refresh() }   // age < 0：系统时间被调过，缓存时间不可信
        onChange?()
    }

    private func usageRestored(from entry: CacheEntry) {
        usage = entry.usage
        plan = entry.plan
        seatTier = entry.seatTier
        lastUpdated = entry.savedAt
        seatTierFetchedAt = entry.seatTierFetchedAt
        if let fetched = entry.seatTierFetchedAt, fetched <= Date() {
            nextProfileFetch = fetched.addingTimeInterval(Config.profileRefreshIntervalSeconds)
        }
    }

    private func saveCache() {
        guard MockFixture.path == nil, let usage = usage, let savedAt = lastUpdated else { return }
        UsageCache.save(CacheEntry(usage: usage, plan: plan, seatTier: seatTier, savedAt: savedAt, seatTierFetchedAt: seatTierFetchedAt))
    }

    func refresh() {
        guard !isLoading else { return }   // 防止重复点击并发请求
        isLoading = true
        UsageClient.fetch { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let (usage, plan)):
                    self.usage = usage
                    self.plan = plan
                    self.lastError = nil
                    self.lastUpdated = Date()
                    self.saveCache()
                case .failure(let error):
                    // 保留上一次成功的数据，只显示错误
                    self.lastError = error
                }
                self.isLoading = false
                self.onChange?()
            }
        }
        refreshSeatTierIfDue()
    }

    /// 席位类型只是锦上添花：失败时保留上次的值（或不显示），不进错误横幅，也不影响用量
    private func refreshSeatTierIfDue() {
        guard !isLoadingProfile, Date() >= nextProfileFetch else { return }
        isLoadingProfile = true
        UsageClient.fetchSeatTier { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let tier):
                    self.seatTier = tier
                    self.seatTierFetchedAt = Date()
                    self.saveCache()
                    self.nextProfileFetch = Date().addingTimeInterval(Config.profileRefreshIntervalSeconds)
                case .failure(let error):
                    // 只记录错误类别（UsageError 的 case 不含 token 等敏感信息），稍后重试
                    FileHandle.standardError.write("seat tier fetch failed: \(error)\n".data(using: .utf8)!)
                    self.nextProfileFetch = Date().addingTimeInterval(Config.profileRetryAfterFailureSeconds)
                }
                self.isLoadingProfile = false
            }
        }
    }

    func severity(_ value: Double?) -> Severity {
        guard let v = value else { return .normal }
        let warning = usage?.meter?.warning ?? Config.fallbackWarningPercent
        let critical = usage?.meter?.critical ?? Config.fallbackCriticalPercent
        if v >= critical { return .critical }
        if v >= warning { return .warning }
        return .normal
    }
}

// MARK: - 格式化

enum Fmt {
    private static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso = ISO8601DateFormatter()
    private static let timeOnly: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    /// 两种语言各缓存一个，避免每次渲染都新建 DateFormatter
    private static var dayAndTimeCache: [Lang: DateFormatter] = [:]
    private static func dayAndTime(_ s: Strings) -> DateFormatter {
        if let cached = dayAndTimeCache[s.lang] { return cached }
        let f = DateFormatter()
        f.locale = s.dateLocale
        f.dateFormat = s.dayAndTimeFormat
        dayAndTimeCache[s.lang] = f
        return f
    }

    static func parse(_ s: String?) -> Date? {
        guard let s = s else { return nil }
        return iso.date(from: s) ?? isoWithFraction.date(from: s)
    }

    static func percent(_ v: Double?) -> String {
        guard let v = v else { return "–" }
        return "\(Int(v.rounded()))%"
    }

    static func countdown(to date: Date, now: Date, _ s: Strings) -> String {
        let secs = max(0, Int(date.timeIntervalSince(now)))
        return s.countdown(days: secs / 86400, hours: (secs % 86400) / 3600, mins: (secs % 3600) / 60)
    }

    static func resetText(_ raw: String?, now: Date, _ s: Strings) -> String {
        guard let date = parse(raw) else { return s.resetUnknown }
        return s.resets(in: countdown(to: date, now: now, s), at: resetMoment(date, now: now, s))
    }

    /// 只有重置时刻、不带倒计时，给宽度有限的双环仪表用
    static func shortResetText(_ raw: String?, now: Date, _ s: Strings) -> String {
        guard let date = parse(raw) else { return s.resetUnknown }
        return s.resets(at: resetMoment(date, now: now, s))
    }

    private static func resetMoment(_ date: Date, now: Date, _ s: Strings) -> String {
        let sameDay = Calendar.current.isDate(date, inSameDayAs: now)
        return sameDay ? s.today(timeOnly.string(from: date)) : dayAndTime(s).string(from: date)
    }

    /// 当天只显示时间；更早的（如重启后恢复的缓存）带上日期
    static func updatedTime(_ d: Date, now: Date, _ s: Strings) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? timeOnly.string(from: d) : dayAndTime(s).string(from: d)
    }

    /// "team" + "team_standard" → "Team · Standard"；没有席位信息时只显示套餐
    static func planName(_ raw: String?, seatTier: String? = nil) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let plan = titleCase(raw)
        guard let tier = seatTier.map({ seatName($0, plan: raw) }), !tier.isEmpty, tier != plan else { return plan }
        return "\(plan) · \(tier)"
    }

    /// 去掉与套餐重复的前缀（team_standard → standard），其余下划线分词后首字母大写；未知值也能原样可读地显示
    private static func seatName(_ raw: String, plan: String) -> String {
        let prefix = plan.lowercased() + "_"
        let core = raw.lowercased().hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
        return titleCase(core)
    }

    private static func titleCase(_ raw: String) -> String {
        raw.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

// MARK: - Claude 风格光芒标志（自绘，非官方 logo）

enum Starburst {
    static let rayCount = 10
    static let innerRatio: CGFloat = 0.18
    /// 长短交替的射线，看起来更像手绘
    static func rays(center: CGPoint, radius: CGFloat) -> [(CGPoint, CGPoint)] {
        (0..<rayCount).map { i in
            let angle = CGFloat(i) / CGFloat(rayCount) * 2 * .pi - .pi / 2
            let outer = radius * (i % 2 == 0 ? 1.0 : 0.78)
            let inner = radius * innerRatio
            return (CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner),
                    CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
        }
    }
}

struct StarburstShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        var p = Path()
        for (a, b) in Starburst.rays(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius * 0.85) {
            p.move(to: a)
            p.addLine(to: b)
        }
        return p
    }
}

// MARK: - 弹出面板（SwiftUI）

struct UsageBar: View {
    let value: Double
    let color: Color
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if value > 0 {   // 0% 时不画填充，避免残留小圆点
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.75), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(height, geo.size.width * CGFloat(min(value, 100)) / 100))
                }
            }
        }
        .frame(height: height)
    }
}

struct LimitCard: View {
    let title: String
    let icon: String
    let window: UsageWindow
    let severity: Severity
    let now: Date
    let strings: Strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Fmt.percent(window.utilization))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(severity == .normal ? Color.primary : severity.color)
            }
            UsageBar(value: window.utilization ?? 0, color: severity.color)
            Text(Fmt.resetText(window.resetsAt, now: now, strings))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }
}

struct FooterButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: 双环仪表样式的组件

enum GaugeStyle {
    static let cardRadius: CGFloat = 12
    static let cardPadding: CGFloat = 14
    static let diameter: CGFloat = 88
    static let stroke: CGFloat = 9
    static let percentMinScale: CGFloat = 0.65   // 环内放不下（如 100%）时最多缩到这个比例
    static let percentMaxWidth: CGFloat = 54
    static let trackOpacity = 0.1
}

/// 一个大圆环：环内百分比与剩余量，环下周期名与重置时间
struct GaugeView: View {
    let title: String
    let window: UsageWindow?
    let severity: Severity
    let now: Date
    let strings: Strings

    var body: some View {
        let used = min(max(window?.utilization ?? 0, 0), 100)
        VStack(spacing: 5) {
            ZStack {
                Circle().inset(by: GaugeStyle.stroke / 2)
                    .stroke(Color.primary.opacity(GaugeStyle.trackOpacity), lineWidth: GaugeStyle.stroke)
                if used > 0 {   // 0% 时不画，避免圆头端点留下一个点
                    Circle().inset(by: GaugeStyle.stroke / 2)
                        .trim(from: 0, to: used / 100)
                        .stroke(severity.color, style: StrokeStyle(lineWidth: GaugeStyle.stroke, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                VStack(spacing: 1) {
                    Text(Fmt.percent(window?.utilization))
                        .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(GaugeStyle.percentMinScale)
                    if window?.utilization != nil {
                        Text(strings.remaining(Fmt.percent(100 - used.rounded())))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(GaugeStyle.percentMinScale)
                    }
                }
                .frame(maxWidth: GaugeStyle.percentMaxWidth)
            }
            .frame(width: GaugeStyle.diameter, height: GaugeStyle.diameter)
            .padding(.bottom, 5)
            Text(title).font(.system(size: 12, weight: .medium))
            if let window = window, window.utilization != nil {
                Text(Fmt.shortResetText(window.resetsAt, now: now, strings))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .help(Fmt.resetText(window.resetsAt, now: now, strings))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var settings: AppSettings
    let openWeb: () -> Void
    let showAbout: () -> Void
    let quit: () -> Void
    var isSnapshot = false   // ImageRenderer 画不了 Menu（会变成占位符），截图时只画齿轮图标

    var body: some View {
        let s = settings.strings
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 12) {
                header(s)
                if let err = store.lastError { errorBanner(s.describe(err)) }
                if let usage = store.usage {
                    content(usage, now: context.date, s)
                } else if store.lastError == nil {
                    HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.padding(.vertical, 30)
                }
                Divider()
                footer(s)
            }
            .padding(14)
            .frame(width: Config.popoverWidth)
        }
    }

    private func header(_ s: Strings) -> some View {
        HStack(spacing: 8) {
            StarburstShape()
                .stroke(Color(nsColor: Palette.brand), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                .frame(width: 20, height: 20)
            Text(s.appTitle).font(.system(size: 14, weight: .semibold))
            if let plan = Fmt.planName(store.plan, seatTier: store.seatTier) {
                Text(plan)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .foregroundStyle(Color(nsColor: Palette.brand))
                    .background(Capsule().fill(Color(nsColor: Palette.brand).opacity(0.15)))
            }
            Spacer()
            Button(action: store.refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .rotationEffect(.degrees(store.isLoading ? 360 : 0))
                    .animation(store.isLoading ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: store.isLoading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .keyboardShortcut("r")
            .help(s.refreshHelp)
        }
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: Palette.warning))
            Text(text).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Palette.warning).opacity(0.12)))
    }

    /// 没有这项额度时不显示
    @ViewBuilder
    private func limitCard(_ title: String, icon: String, _ window: UsageWindow?, now: Date, _ s: Strings) -> some View {
        if let w = window, w.utilization != nil {
            LimitCard(title: title, icon: icon, window: w, severity: store.severity(w.utilization), now: now, strings: s)
        }
    }

    private func gaugeCard(_ usage: UsageResponse, now: Date, _ s: Strings) -> some View {
        HStack(spacing: 0) {
            GaugeView(title: s.periodWeek, window: usage.sevenDay,
                      severity: store.severity(usage.sevenDay?.utilization), now: now, strings: s)
            Divider().padding(.vertical, 6)
            GaugeView(title: s.periodFiveHour, window: usage.fiveHour,
                      severity: store.severity(usage.fiveHour?.utilization), now: now, strings: s)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, GaugeStyle.cardPadding)
        .background(RoundedRectangle(cornerRadius: GaugeStyle.cardRadius, style: .continuous)
            .fill(Color(nsColor: Palette.gaugeCard)))
    }

    @ViewBuilder
    private func content(_ usage: UsageResponse, now: Date, _ s: Strings) -> some View {
        if settings.panelStyle == .gauges {
            gaugeCard(usage, now: now, s)
        } else {
            limitCard(s.weekAllModels, icon: "calendar", usage.sevenDay, now: now, s)
            limitCard(s.periodFiveHour, icon: "clock", usage.fiveHour, now: now, s)
        }
        limitCard(s.weekOpus, icon: "sparkles", usage.sevenDayOpus, now: now, s)
        limitCard(s.weekSonnet, icon: "sparkle", usage.sevenDaySonnet, now: now, s)
        if let rows = usage.sevenDayBreakdown?.rows, !rows.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(s.weeklyBreakdown)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach(rows, id: \.displayName) { row in
                    HStack(spacing: 8) {
                        Text(row.displayName).font(.system(size: 12)).frame(width: 90, alignment: .leading)
                        UsageBar(value: row.percentOfLimit ?? 0, color: Color(nsColor: Palette.brand).opacity(0.8), height: 5)
                        Text(Fmt.percent(row.percentOfLimit))
                            .font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        if let extra = usage.extraUsage?.isEnabled {
            HStack {
                Text(s.extraUsage).font(.system(size: 12))
                Spacer()
                Text(extra ? s.enabled : s.disabled)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(extra ? Color(nsColor: Palette.brand) : .secondary)
            }
            .padding(.horizontal, 2)
        }
    }

    private func footer(_ s: Strings) -> some View {
        HStack(spacing: 2) {
            if let t = store.lastUpdated {
                Text(s.updatedAt(Fmt.updatedTime(t, now: Date(), s)))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if isSnapshot {
                Image(systemName: "gearshape").font(.system(size: 12)).padding(.horizontal, 6)
            } else {
                settingsMenu(s)
            }
            FooterButton(title: s.webDetails, icon: "safari", action: openWeb)
            FooterButton(title: s.quit, icon: "power", action: quit)
        }
    }

    /// 设置菜单：语言、菜单栏样式、面板样式；选择即时生效并持久化
    private func settingsMenu(_ s: Strings) -> some View {
        Menu {
            Section(s.languageSection) {
                Picker(selection: $settings.languagePreference) {
                    ForEach(LanguagePreference.allCases) { option in
                        Text(s.optionName(option)).tag(option)
                    }
                } label: { EmptyView() }
                .pickerStyle(.inline)
            }
            Section(s.barModeSection) {
                Picker(selection: $settings.barMode) {
                    ForEach(BarDisplayMode.allCases) { mode in
                        Text(s.barModeName(mode)).tag(mode)
                    }
                } label: { EmptyView() }
                .pickerStyle(.inline)
            }
            Section(s.panelStyleSection) {
                Picker(selection: $settings.panelStyle) {
                    ForEach(PanelStyle.allCases) { style in
                        Text(s.panelStyleName(style)).tag(style)
                    }
                } label: { EmptyView() }
                .pickerStyle(.inline)
            }
            Divider()
            Button(s.aboutMenuItem, action: showAbout)
        } label: {
            Image(systemName: "gearshape").font(.system(size: 12))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6)
        .help(s.settingsHelp)
    }
}

// MARK: - 菜单栏图标：用量环（外环本周、中心实心饼图 5 小时）+ 可选的两列“百分比 / 标签”

enum BarStyle {
    static let height: CGFloat = 22
    static let ringBoxSize: CGFloat = 20          // 用量环占的方形区域
    static let outerRingRadius: CGFloat = 8.6
    static let outerRingWidth: CGFloat = 1.8
    static let innerPieRadius: CGFloat = 5.4      // 中心用实心饼图而不是细环：缩小后面积比线条显眼得多
    static let ringTrackAlpha: CGFloat = 0.22
    static let ringGap: CGFloat = 4               // 圆环与数字之间
    static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    static let labelFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
    static let labelAlpha: CGFloat = 0.8   // 标签与数字同色、稍淡；不用 secondaryLabelColor，它在透明菜单栏上对比度太低
    static let columnGap: CGFloat = 7
    static let sidePadding: CGFloat = 1
    static let valueBaselineY: CGFloat = 8
    static let labelBaselineY: CGFloat = 0
    static let centeredValueBaselineY: CGFloat = 4   // 没有标签的列（如 ⚠︎）垂直居中
    // 紧凑模式：两行“标签 数值”，标签左对齐、数值右对齐
    static let compactFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    static let compactRingGap: CGFloat = 2.5      // 圆环与文字之间，收紧让图形和文字读成一个整体
    static let compactLabelValueGap: CGFloat = 3
    static let compactTopBaselineY: CGFloat = 10.5
    static let compactBottomBaselineY: CGFloat = 0.5
    // C 标记模式：两行“彩色 C + 周期 + 百分比”
    static let markText = "C"
    static let markFont = NSFont.systemFont(ofSize: 10.5, weight: .bold)
    static let markValueFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
    static let markLabelFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
    static let markValueSample = "88%"            // 百分比列的最小宽度，避免位数变化时图标抖动
    static let markValueGap: CGFloat = 4
    static let markLabelGap: CGFloat = 3
    static let markBadgeGap: CGFloat = 4
    static let markTopBaselineY: CGFloat = 10.5
    static let markBottomBaselineY: CGFloat = 0
}

enum MenuBarImage {
    struct Column {
        let value: String
        let label: String   // 空字符串表示只显示数值、垂直居中
        let severity: Severity?
    }

    /// 紧凑模式的一行，最多两行（上、下）
    struct CompactLine {
        let label: String
        let value: String
        let severity: Severity
    }

    /// 百分比 0...100；nil 表示暂无数据，只画底轨
    struct Rings {
        let week: Double?
        let weekSeverity: Severity
        let fiveHour: Double?
        let fiveHourSeverity: Severity
    }

    static func make(rings: Rings, compactLines: [CompactLine] = [], columns: [Column]) -> NSImage {
        precondition(compactLines.count <= 2, "菜单栏高度只放得下两行")
        // 先用固定字体量宽度；颜色在绘制时用动态系统色，深浅色菜单栏都能自动适配
        let widths = columns.map { col -> CGFloat in
            let v = (col.value as NSString).size(withAttributes: [.font: BarStyle.valueFont]).width
            let l = (col.label as NSString).size(withAttributes: [.font: BarStyle.labelFont]).width
            return ceil(max(v, l))
        }
        let columnsWidth = columns.isEmpty ? 0
            : BarStyle.ringGap + widths.reduce(0, +) + BarStyle.columnGap * CGFloat(columns.count - 1)
        let compactAttrs: [NSAttributedString.Key: Any] = [.font: BarStyle.compactFont]
        let compactLabelWidth = ceil(compactLines.map { ($0.label as NSString).size(withAttributes: compactAttrs).width }.max() ?? 0)
        let compactValueWidth = ceil(compactLines.map { ($0.value as NSString).size(withAttributes: compactAttrs).width }.max() ?? 0)
        let compactWidth = compactLines.isEmpty ? 0
            : BarStyle.compactRingGap + compactLabelWidth + BarStyle.compactLabelValueGap + compactValueWidth
        let total = BarStyle.sidePadding * 2 + BarStyle.ringBoxSize + compactWidth + columnsWidth

        let image = NSImage(size: NSSize(width: total, height: BarStyle.height), flipped: false) { _ in
            let center = CGPoint(x: BarStyle.sidePadding + BarStyle.ringBoxSize / 2, y: BarStyle.height / 2)
            drawRing(center: center, radius: BarStyle.outerRingRadius, width: BarStyle.outerRingWidth,
                     percent: rings.week, color: rings.weekSeverity.nsColor)
            drawPie(center: center, radius: BarStyle.innerPieRadius,
                    percent: rings.fiveHour, color: rings.fiveHourSeverity.nsColor)

            if !compactLines.isEmpty {
                let labelX = BarStyle.sidePadding + BarStyle.ringBoxSize + BarStyle.compactRingGap
                let valueRight = labelX + compactLabelWidth + BarStyle.compactLabelValueGap + compactValueWidth
                for (line, y) in zip(compactLines, [BarStyle.compactTopBaselineY, BarStyle.compactBottomBaselineY]) {
                    let label = NSAttributedString(string: line.label, attributes: [
                        .font: BarStyle.compactFont, .foregroundColor: NSColor.labelColor.withAlphaComponent(BarStyle.labelAlpha)])
                    let valueColor = line.severity == .normal ? NSColor.labelColor : line.severity.nsColor
                    let value = NSAttributedString(string: line.value, attributes: [.font: BarStyle.compactFont, .foregroundColor: valueColor])
                    label.draw(at: NSPoint(x: labelX, y: y))
                    value.draw(at: NSPoint(x: valueRight - value.size().width, y: y))
                }
            }

            var x = BarStyle.sidePadding + BarStyle.ringBoxSize + compactWidth + BarStyle.ringGap
            for (col, width) in zip(columns, widths) {
                let valueColor: NSColor
                switch col.severity {
                case .warning?: valueColor = Palette.warning
                case .critical?: valueColor = Palette.critical
                default: valueColor = .labelColor
                }
                let value = NSAttributedString(string: col.value, attributes: [.font: BarStyle.valueFont, .foregroundColor: valueColor])
                let valueY = col.label.isEmpty ? BarStyle.centeredValueBaselineY : BarStyle.valueBaselineY
                value.draw(at: NSPoint(x: x + (width - value.size().width) / 2, y: valueY))
                if !col.label.isEmpty {
                    let label = NSAttributedString(string: col.label, attributes: [
                        .font: BarStyle.labelFont, .foregroundColor: NSColor.labelColor.withAlphaComponent(BarStyle.labelAlpha), .kern: 0.3])
                    label.draw(at: NSPoint(x: x + (width - label.size().width) / 2, y: BarStyle.labelBaselineY))
                }
                x += width + BarStyle.columnGap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// C 标记模式的一行；severity 为 nil 表示暂无数据，C 画成灰色
    struct MarkLine {
        let value: String
        let label: String
        let severity: Severity?
    }

    /// 两行“彩色 C + 周期 + 百分比”，颜色只用在 C 上；badge 是数据过期时的警示符号
    static func makeMarks(top: MarkLine, bottom: MarkLine, badge: String?) -> NSImage {
        func text(_ string: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        }
        func width(_ strings: [String], _ font: NSFont) -> CGFloat {
            ceil(strings.map { text($0, font, .labelColor).size().width }.max() ?? 0)
        }
        let labelX = BarStyle.sidePadding + width([BarStyle.markText], BarStyle.markFont) + BarStyle.markLabelGap
        let valueX = labelX + width([top.label, bottom.label], BarStyle.markLabelFont) + BarStyle.markValueGap
        let valueRight = valueX + width([BarStyle.markValueSample, top.value, bottom.value], BarStyle.markValueFont)
        let badgeX = valueRight + BarStyle.markBadgeGap
        let contentRight = badge.map { badgeX + width([$0], BarStyle.valueFont) } ?? valueRight
        // C 比数字大一号，按下行高度差平移，让两者基线对齐
        let markOffsetY = BarStyle.markFont.descender - BarStyle.markValueFont.descender

        let image = NSImage(size: NSSize(width: contentRight + BarStyle.sidePadding, height: BarStyle.height), flipped: false) { _ in
            for (line, y) in [(top, BarStyle.markTopBaselineY), (bottom, BarStyle.markBottomBaselineY)] {
                let labelColor = NSColor.labelColor.withAlphaComponent(BarStyle.labelAlpha)
                text(BarStyle.markText, BarStyle.markFont, line.severity?.nsColor ?? labelColor)
                    .draw(at: NSPoint(x: BarStyle.sidePadding, y: y + markOffsetY))
                let value = text(line.value, BarStyle.markValueFont, .labelColor)
                value.draw(at: NSPoint(x: valueRight - value.size().width, y: y))
                text(line.label, BarStyle.markLabelFont, labelColor).draw(at: NSPoint(x: labelX, y: y))
            }
            if let badge = badge {
                text(badge, BarStyle.valueFont, Palette.warning).draw(at: NSPoint(x: badgeX, y: BarStyle.centeredValueBaselineY))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// 底盘整圆 + 从 12 点方向顺时针的扇形
    private static func drawPie(center: CGPoint, radius: CGFloat, percent: Double?, color: NSColor) {
        let disc = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        NSColor.labelColor.withAlphaComponent(BarStyle.ringTrackAlpha).setFill()
        NSBezierPath(ovalIn: disc).fill()

        guard let percent = percent, percent > 0 else { return }
        let fraction = CGFloat(min(percent, 100)) / 100
        let wedge = NSBezierPath()
        wedge.move(to: center)
        wedge.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
        wedge.close()
        color.setFill()
        wedge.fill()
    }

    /// 底轨整圈 + 从 12 点方向顺时针的进度弧
    private static func drawRing(center: CGPoint, radius: CGFloat, width: CGFloat, percent: Double?, color: NSColor) {
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        track.lineWidth = width
        NSColor.labelColor.withAlphaComponent(BarStyle.ringTrackAlpha).setStroke()
        track.stroke()

        guard let percent = percent, percent > 0 else { return }   // 0% 不画，避免圆头端点留下一个点
        let fraction = CGFloat(min(percent, 100)) / 100
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * fraction, clockwise: true)
        arc.lineWidth = width
        arc.lineCapStyle = .round
        color.setStroke()
        arc.stroke()
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    /// 面板打开期间监听其他 App 里的鼠标点击。本 App 是无 Dock 图标的 accessory 应用，打开面板时不会被激活，
    /// .transient 依赖“App 失去激活”来关面板，所以点别处不会自动关闭，需要自己处理
    private var outsideClickMonitor: Any?
    private let store = UsageStore()
    private let settings = AppSettings()
    private var timer: Timer?
    private var appearanceObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePopover)
        }

        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true
        let hosting = NSHostingController(rootView: PopoverView(
            store: store,
            settings: settings,
            openWeb: { [weak self] in
                self?.popover.performClose(nil)
                NSWorkspace.shared.open(Config.webUsageURL)
            },
            showAbout: { [weak self] in
                self?.popover.performClose(nil)
                self?.showAboutPanel()
            },
            quit: { NSApp.terminate(nil) }
        ))
        // 让面板尺寸跟随 SwiftUI 内容变化；否则面板停留在启动时（还没数据）的高度，内容从顶部被裁掉
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting

        store.onChange = { [weak self] in
            self?.updateStatusItem()
            self?.writeSnapshotIfRequested()
        }
        settings.onChange = { [weak self] in self?.updateStatusItem() }
        updateStatusItem()
        store.start()
        timer = Timer.scheduledTimer(withTimeInterval: Config.refreshIntervalSeconds, repeats: true) { [weak self] _ in
            self?.store.refresh()
        }
        // 切换深浅色时重绘
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateStatusItem() }
        }
    }

    /// 系统标准关于窗口；图标、名称和版权由系统从 Info.plist 读取
    private func showAboutPanel() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
        let credits = NSMutableAttributedString(string: settings.strings.aboutDisclaimer, attributes: attributes)
        // 构建时没填仓库地址就不显示链接
        if let address = Bundle.main.object(forInfoDictionaryKey: Config.repositoryURLKey) as? String,
           let url = URL(string: address), url.scheme == "https" {
            credits.append(NSAttributedString(string: "\n", attributes: attributes))
            credits.append(NSAttributedString(string: address, attributes: attributes.merging([.link: url]) { $1 }))
        }
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.credits: credits, .applicationVersion: Config.version]
        options[.version] = Bundle.main.object(forInfoDictionaryKey: Config.commitKey) as? String ?? ""
        NSApp.activate(ignoringOtherApps: true)   // accessory 应用不会自动激活，否则窗口会被其他 App 挡住
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let s = settings.strings
        let fiveHour = store.usage?.fiveHour?.utilization
        let week = store.usage?.sevenDay?.utilization
        let stale = store.lastError != nil
        var tooltip = s.barTooltip(fiveHour: Fmt.percent(fiveHour), week: Fmt.percent(week), mode: settings.barMode)
        if let err = store.lastError { tooltip += "\n⚠︎ " + s.describe(err) }
        button.toolTip = tooltip

        if settings.barMode == .coloredMarks {
            button.image = MenuBarImage.makeMarks(
                top: .init(value: Fmt.percent(week), label: s.barWeekLabel, severity: week.map { store.severity($0) }),
                bottom: .init(value: Fmt.percent(fiveHour), label: s.barFiveHourLabel, severity: fiveHour.map { store.severity($0) }),
                badge: stale ? "⚠︎" : nil)
            return
        }

        let rings = MenuBarImage.Rings(week: week, weekSeverity: store.severity(week),
                                       fiveHour: fiveHour, fiveHourSeverity: store.severity(fiveHour))
        let columns: [MenuBarImage.Column]
        var compactLines: [MenuBarImage.CompactLine] = []
        // 数据过期（最近一次刷新失败）时的提示列
        let staleBadge: [MenuBarImage.Column] = stale ? [.init(value: "⚠︎", label: "", severity: .warning)] : []
        if store.usage == nil {
            // 还没有任何数据：两种圆环模式都显示状态，保证出错时能看见
            columns = [.init(value: stale ? "⚠︎" : "…", label: "CLAUDE", severity: nil)]
        } else {
            switch settings.barMode {
            case .ringsAndNumbers:
                compactLines = [
                    .init(label: s.barWeekLabel, value: Fmt.percent(week), severity: store.severity(week)),
                    .init(label: s.barFiveHourLabel, value: Fmt.percent(fiveHour), severity: store.severity(fiveHour)),
                ]
                columns = staleBadge
            case .ringsOnly, .coloredMarks:   // coloredMarks 已在上面返回
                columns = staleBadge
            }
        }
        button.image = MenuBarImage.make(rings: rings, compactLines: compactLines, columns: columns)
    }

    /// 调试用：设置环境变量 CLAUDE_USAGE_SNAPSHOT=<png 路径> 启动时，把面板和菜单栏图标渲染成图片后退出
    private func writeSnapshotIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["CLAUDE_USAGE_SNAPSHOT"] else { return }
        for (suffix, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
            let view = PopoverView(store: store, settings: settings, openWeb: {}, showAbout: {}, quit: {}, isSnapshot: true)
                .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let cg = renderer.cgImage,
               let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                do { try png.write(to: URL(fileURLWithPath: "\(path)-\(suffix).png")) }
                catch { FileHandle.standardError.write("snapshot 写入失败：\(error)\n".data(using: .utf8)!) }
            }
            writeBarSnapshot(to: "\(path)-bar-\(suffix).png", dark: scheme == .dark)
        }
        NSApp.terminate(nil)
    }

    /// 把当前菜单栏图标按指定深浅色画到纯色底上，放大导出，方便检查细节
    private func writeBarSnapshot(to path: String, dark: Bool) {
        guard let image = statusItem.button?.image else { return }
        let scale: CGFloat = 4
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
            NSRect(origin: .zero, size: size).fill()
            image.draw(in: NSRect(origin: .zero, size: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        do { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
        catch { FileHandle.standardError.write("snapshot 写入失败：\(error)\n".data(using: .utf8)!) }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // 打开时数据超过 1 分钟才顺便刷新，避免频繁开关面板触发限流
            if let t = store.lastUpdated, Date().timeIntervalSince(t) < Config.minSecondsBetweenOpenRefresh {
            } else {
                store.refresh()
            }
            if let view = popover.contentViewController?.view {
                view.layoutSubtreeIfNeeded()
                popover.contentSize = view.fittingSize   // 显示前按当前内容重算一次尺寸
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            startOutsideClickMonitor()
        }
    }

    /// 全局监听只收到发往其他 App 的事件：点本 App 的状态栏按钮仍走 togglePopover，点面板内部不受影响
    private func startOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            DispatchQueue.main.async { self?.popover.performClose(nil) }
        }
    }

    private func stopOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// 无论面板因何关闭（点外面、Esc、再点图标、点“网页详情”），都摘掉监听，避免泄漏和误关下一次打开的面板
    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated { stopOutsideClickMonitor() }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // 不显示 Dock 图标
    app.run()
}
