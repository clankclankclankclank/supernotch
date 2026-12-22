import SwiftUI

struct Limit: Codable {
  let percent: Double?
  // Nil when Claude reports a window without a reset time, such as one that has not started.
  let reset: Date?
  let observed: Date
  func live(_ now: Date) -> Bool {
    reset.map { $0 > now } ?? (now.timeIntervalSince(observed) < 18000)
  }
  var value: String {
    guard let percent else { return "Limit hit" }
    return percent.formatted(.number.precision(.fractionLength(0...1))) + "%"
  }
}
// Decode only the fields needed to attribute a local Claude usage snapshot.
private struct ClaudeSnapshot: Decodable {
  struct Account: Decodable { let accountUuid: String }
  struct Usage: Decodable {
    let accountUuid: String
    let fetchedAtMs: Double
    struct Windows: Decodable {
      let five_hour: Window?
      let seven_day: Window?
      init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        five_hour = try? c.decode(Window.self, forKey: .five_hour)
        seven_day = try? c.decode(Window.self, forKey: .seven_day)
      }
      enum Keys: String, CodingKey { case five_hour, seven_day }
    }
    let utilization: Windows
    struct Window: Decodable {
      let utilization_precise: Double?
      let utilization: Double?
      let resets_at: String?
    }
  }
  let oauthAccount: Account
  let cachedUsageUtilization: Usage
}

struct Quotas: Codable {
  var latestCodex: Date?
  var session: Limit?
  var week: Limit?
  static let maxAge: TimeInterval = 300
  var newest: Date? { [session, week].compactMap { $0?.observed }.max() }
  func fresh(_ now: Date) -> Bool {
    newest.map { now.timeIntervalSince($0) < Quotas.maxAge } ?? false
  }
  // Throttled on the last attempt so being offline does not respawn the CLI on every tick.
  static func shouldRefresh(_ q: Quotas, tried: Date?, now: Date) -> Bool {
    if let tried, now.timeIntervalSince(tried) < maxAge { return false }
    guard let a = q.session, let b = q.week, a.live(now), b.live(now) else { return true }
    return now.timeIntervalSince(min(a.observed, b.observed)) >= maxAge
  }
  mutating func add(_ limit: Limit, weekly: Bool, now: Date) {
    guard limit.live(now), limit.observed <= now.addingTimeInterval(60),
      limit.percent.map({ (0...100).contains($0) }) ?? true
    else { return }
    if weekly {
      if limit.observed > (week?.observed ?? .distantPast) { week = limit }
    } else if limit.observed > (session?.observed ?? .distantPast) {
      session = limit
    }
  }
  typealias Object = [String: Any]
  mutating func consume(_ data: Data, claude: Bool, now: Date) {
    guard let event = try? JSONSerialization.jsonObject(with: data) as? Object,
      let stamp = event["timestamp"] as? String,
      let date = (try? Date(stamp, strategy: .iso8601.time(includingFractionalSeconds: true)))
        ?? (try? Date(stamp, strategy: .iso8601))
    else { return }
    if claude {
      guard event["type"] as? String == "assistant", let q = event["quotaLimits"] as? Object,
        q["status"] as? String == "rejected", let reset = q["resetsAt"] as? Double,
        let kind = q["rateLimitType"] as? String, ["five_hour", "seven_day"].contains(kind)
      else { return }
      add(
        Limit(percent: nil, reset: Date(timeIntervalSince1970: reset), observed: date),
        weekly: kind == "seven_day", now: now)
    } else {
      guard event["type"] as? String == "event_msg", let p = event["payload"] as? Object,
        p["type"] as? String == "token_count", let q = p["rate_limits"] as? Object,
        (q["limit_id"] as? String ?? "codex") == "codex"
      else { return }
      guard date <= now.addingTimeInterval(60), date > (latestCodex ?? .distantPast) else { return }
      guard
        ["primary", "secondary"].contains(where: { (q[$0] as? Object)?["used_percent"] != nil })
      else { return }
      latestCodex = date
      session = nil
      week = nil
      for k in ["primary", "secondary"] {
        guard let row = q[k] as? Object, let minutes = row["window_minutes"] as? Int,
          [300, 10080].contains(minutes),
          let used = row["used_percent"] as? Double, let reset = row["resets_at"] as? Double
        else { continue }
        add(
          Limit(percent: used, reset: Date(timeIntervalSince1970: reset), observed: date),
          weekly: minutes == 10080, now: now)
      }
    }
  }
  private final class Cached: NSObject {
    let value: Quotas
    init(_ value: Quotas) { self.value = value }
  }
  private static let cache: NSCache<NSString, Cached> = {
    let cache = NSCache<NSString, Cached>()
    cache.countLimit = 48
    return cache
  }()
  mutating func consumeClaudeCache(_ data: Data, now: Date) {
    guard let config = try? JSONDecoder().decode(ClaudeSnapshot.self, from: data) else { return }
    let snapshot = config.cachedUsageUtilization
    guard !snapshot.accountUuid.isEmpty, snapshot.accountUuid == config.oauthAccount.accountUuid
    else { return }
    let observed = Date(timeIntervalSince1970: snapshot.fetchedAtMs / 1000)
    for (weekly, window) in [
      (false, snapshot.utilization.five_hour), (true, snapshot.utilization.seven_day),
    ] {
      guard let window, let value = window.utilization_precise ?? window.utilization
      else { continue }
      let reset = window.resets_at.flatMap {
        (try? Date($0, strategy: .iso8601))
          ?? (try? Date($0, strategy: .iso8601.time(includingFractionalSeconds: true)))
      }
      guard window.resets_at == nil || reset.map({ observed < $0 }) == true else { continue }
      add(Limit(percent: value, reset: reset, observed: observed), weekly: weekly, now: now)
    }
  }
  static func read(claude: Bool, profile: String? = nil) -> Quotas {
    let now = Date()
    let fm = FileManager.default
    let home =
      profile.map { URL(fileURLWithPath: $0) }
      ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(claude ? ".claude" : ".codex")
    var output = Quotas()
    if claude {
      // Never borrow the default account's data for an alternate profile.
      let directory =
        claudeConfigDir(home.path).map { URL(fileURLWithPath: $0) }
        ?? fm.homeDirectoryForCurrentUser
      let config = directory.appendingPathComponent(".claude.json")
      if let data = try? Data(contentsOf: config, options: .mappedIfSafe) {
        output.consumeClaudeCache(data, now: now)
      }
    }
    if claude,
      let data = try? Data(
        contentsOf: home.appendingPathComponent("supernotch-usage.json")),
      let rows = try? JSONSerialization.jsonObject(with: data) as? Object
    {
      for key in ["five_hour", "seven_day"] {
        guard let row = rows[key] as? Object, let used = row["used_percentage"] as? Double,
          let reset = row["resets_at"] as? Double, let stamp = row["observed"] as? Double
        else { continue }
        output.add(
          Limit(
            percent: used, reset: Date(timeIntervalSince1970: reset),
            observed: Date(timeIntervalSince1970: stamp)), weekly: key == "seven_day", now: now)
      }
    }
    let folder = home.appendingPathComponent(claude ? "projects" : "sessions")
    guard
      let files = fm.enumerator(
        at: folder,
        includingPropertiesForKeys: [
          .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
        ], options: [.skipsHiddenFiles])
    else { return output }
    var recent: [(URL, Date)] = []
    for case let url as URL in files where url.pathExtension == "jsonl" {
      guard
        let info = try? url.resourceValues(forKeys: [
          .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
        ]), info.isRegularFile == true, info.isSymbolicLink == false,
        let date = info.contentModificationDate, date > now.addingTimeInterval(-604800)
      else { continue }
      recent.append((url, date))
    }
    let marker = Data((claude ? "\"quotaLimits\"" : "\"rate_limits\"").utf8)
    for (url, modified) in recent.sorted(by: { $0.1 > $1.1 }).prefix(12) {
      if !claude, let latest = output.latestCodex, latest > modified { break }
      if let a = output.session, let b = output.week, min(a.observed, b.observed) > modified {
        break
      }
      let key = "\(claude)-\(modified.timeIntervalSince1970)-\(url.path)" as NSString
      var parsed = Quotas()
      if let stored = cache.object(forKey: key) {
        parsed = stored.value
      } else {
        guard let file = try? FileHandle(forReadingFrom: url) else { continue }
        defer { try? file.close() }
        let cap: UInt64 = claude ? 524288 : 2_097_152
        do {
          let size = try file.seekToEnd()
          try file.seek(toOffset: size > cap ? size - cap : 0)
          guard let bytes = try file.read(upToCount: Int(cap)) else { continue }
          if bytes.range(of: marker) != nil {
            for line in bytes.split(separator: 10).reversed()
            where line.count < 65536 && line.range(of: marker) != nil {
              parsed.consume(Data(line), claude: claude, now: now)
            }
          }
          cache.setObject(Cached(parsed), forKey: key)
        } catch { continue }
      }
      if !claude {
        guard let stamp = parsed.latestCodex, stamp > (output.latestCodex ?? .distantPast) else {
          continue
        }
        output = Quotas(latestCodex: stamp)
      }
      if let session = parsed.session { output.add(session, weekly: false, now: now) }
      if let week = parsed.week { output.add(week, weekly: true, now: now) }
    }
    return output
  }
}

struct Ticket: Decodable {
  let title: String
  let html_url: URL
  let number: Int
}
struct Inbox: Decodable {
  let total_count: Int
  let items: [Ticket]
  static let labels = ["Reviews", "My PRs", "Assigned"]
  static let queries = ["is:pr review-requested:@me", "is:pr author:@me", "is:issue assignee:@me"]
  static func query(_ index: Int) -> GitHubQuery { .search("is:open " + queries[index]) }
}
enum FetchError: Error { case missing, offline, signedOut }

func toolPath(_ name: String) -> String? {
  if name == "system_profiler" { return "/usr/sbin/system_profiler" }
  let home = NSHomeDirectory()
  return [
    home + "/.local/bin/", "/opt/homebrew/bin/", "/usr/local/bin/", home + "/.claude/local/",
    "/usr/bin/",
  ].map { $0 + name }.first(where: FileManager.default.isExecutableFile(atPath:))
}
func toolInstalled(_ name: String) -> Bool { toolPath(name) != nil }

// A nil value in `environment` removes that variable. GUI apps do not inherit the shell PATH.
func runTool(
  _ name: String, _ arguments: [String], environment: [String: String?], timeout: Double,
  directory: URL = URL(fileURLWithPath: "/")
) -> Result<Data, FetchError> {
  guard let tool = toolPath(name) else { return .failure(.missing) }
  let process = Process()
  let pipe = Pipe()
  process.executableURL = URL(fileURLWithPath: tool)
  process.currentDirectoryURL = directory
  process.arguments = arguments
  var env = ProcessInfo.processInfo.environment
  for (key, value) in environment { env[key] = value }
  process.environment = env
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = pipe
  process.standardError = FileHandle.nullDevice
  do { try process.run() } catch { return .failure(.missing) }
  DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
    if process.isRunning { process.terminate() }
  }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  // gh exits with 4 when it needs a sign-in.
  if name == "gh" && process.terminationStatus == 4 { return .failure(.signedOut) }
  return process.terminationStatus == 0 ? .success(data) : .failure(.offline)
}

// nil for the default profile: setting CLAUDE_CONFIG_DIR, even to ~/.claude, moves the config lookup.
func claudeConfigDir(_ profile: String) -> String? {
  let path = URL(fileURLWithPath: profile).standardizedFileURL.path
  return path == NSHomeDirectory() + "/.claude" ? nil : path
}

// Claude Code's built-in /usage command runs no model prompt. It rewrites the snapshot that
// Quotas.read already parses, so its text output is ignored.
func refreshClaudeUsage(_ profile: String) -> FetchError? {
  let directory = URL.applicationSupportDirectory.appendingPathComponent("SuperNotch")
  try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let result = runTool(
    "claude",
    ["-p", "/usage", "--no-session-persistence", "--restricted", "--strict-mcp-config"],
    environment: ["CLAUDE_CONFIG_DIR": claudeConfigDir(profile)], timeout: 30,
    directory: directory)
  if case .failure(let error) = result { return error }
  return nil
}

extension Model {
  func reloadActivity(for target: Int? = nil, force: Bool = false) {
    let selected = target ?? page
    if selected == 10 {
      if prefs.visible("Claude") { reloadActivity(for: 4, force: force) }
      if prefs.visible("ChatGPT") { reloadActivity(for: 5) }
      return
    }
    let tab = githubTab
    let path = root(selected)
    guard (4...6).contains(selected) else { return }
    let source = githubSource
    let attempt = githubAttempt
    if selected == 6 && source == .none { return }
    let key = selected == 6 ? 10 + tab : selected
    guard !pending.contains(key) else { return }
    pending.insert(key)
    DispatchQueue.global(qos: .utility).async {
      if selected == 6 {
        if tab == 0 {
          let result: Result<Contributions, FetchError> = Contributions.query.run(source)
          DispatchQueue.main.async {
            guard self.acceptGitHub(result, key, attempt) else { return }
            self.contributions = result
          }
          return
        }
        let result: Result<Inbox, FetchError> = Inbox.query(tab - 1).run(source)
        DispatchQueue.main.async {
          guard self.acceptGitHub(result, key, attempt) else { return }
          self.inboxes[tab] = result
          self.checked[tab] = Date()
        }
      } else {
        let snapshot = Quotas.read(claude: selected == 4, profile: path)
        DispatchQueue.main.async {
          self.pending.remove(key)
          guard path == self.root(selected) else {
            if self.page == selected { self.reloadActivity() }
            return
          }
          self.quotas[selected] = snapshot
          if selected == 4 {
            // Another Claude Code session may have refreshed the snapshot since a failure.
            if snapshot.fresh(Date()) { self.claudeError = nil }
            self.refreshClaude(path, snapshot, force: force)
          }
        }
      }
    }
  }
  private func acceptGitHub<T>(_ result: Result<T, FetchError>, _ key: Int, _ attempt: UUID) -> Bool {
    guard githubAttempt == attempt else { return false }
    pending.remove(key)
    guard case .failure(.signedOut) = result else { return true }
    let tool = githubSource == .gh
    if !tool { DispatchQueue.global().async { self.githubSession.clear() } }
    useGitHub(
      .none,
      message: .failed(
        tool
          ? "gh is signed out. Run gh auth login in Terminal."
          : "Your GitHub sign-in ended. Connect again to continue."))
    return false
  }
  private func refreshClaude(_ path: String, _ current: Quotas, force: Bool) {
    guard !refreshingClaude,
      force || Quotas.shouldRefresh(current, tried: claudeTried[path], now: Date())
    else { return }
    refreshingClaude = true
    claudeTried[path] = Date()
    DispatchQueue.global(qos: .utility).async {
      let error = refreshClaudeUsage(path)
      let snapshot = Quotas.read(claude: true, profile: path)
      DispatchQueue.main.async {
        self.refreshingClaude = false
        guard path == self.root(4) else { return self.reloadActivity(for: 4) }
        self.quotas[4] = snapshot
        // The CLI can exit cleanly without reaching the server, so trust the snapshot's age.
        self.claudeError = snapshot.fresh(Date()) ? nil : (error ?? .offline)
      }
    }
  }
}
extension Dashboard {
  @ViewBuilder func activityHeader(_ s: Service) -> some View {
    if s == .github {
      if m.githubSource == .none {
        icon("arrow.up.right.square", "Open GitHub") { s.launch() }
      } else {
        ForEach(0..<4, id: \.self) { i in
          chip(i == 0 ? "Activity" : Inbox.labels[i - 1], on: m.githubTab == i) {
            m.githubTab = i
            m.reloadActivity()
          }
        }
        githubMenu
      }
    } else {
      profileMenu(s)
      icon("gauge.with.dots.needle.50percent", "Compare Claude and Codex") { m.page = 10 }
    }
    if s != .github || m.githubSource != .none {
      refreshButton(
        busy: m.pending.contains(s == .github ? 10 + m.githubTab : s.rawValue)
          || (s == .claude && m.refreshingClaude))
    }
  }
  func refreshButton(busy: Bool) -> some View {
    icon("arrow.clockwise", "Refresh now") { m.reloadActivity(force: true) }
      .opacity(busy ? 0 : 1).disabled(busy)
      .overlay { if busy { ProgressView().controlSize(.mini) } }
  }
  func usageStatus(_ s: Service) -> String {
    let newest = m.quotas[s.rawValue]?.newest
    let when = newest.map { date in
      m.now.timeIntervalSince(date) < 60
        ? "just now" : date.formatted(.relative(presentation: .numeric, unitsStyle: .narrow))
    }
    if s == .claude {
      if m.refreshingClaude { return "Checking usage…" }
      if let error = m.claudeError {
        return (error == .missing ? "Claude Code not found" : "Couldn’t refresh")
          + (when.map { " · from " + $0 } ?? "")
      }
      return when.map { "Updated " + $0 } ?? "No usage yet"
    }
    return when.map { "Last Codex session " + $0 } ?? "No recent Codex session"
  }
  func bar(_ fraction: Double, _ color: Color, mark: Double? = nil) -> some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(.white.opacity(0.12))
        Capsule().fill(color).frame(width: g.size.width * min(1, max(0, fraction)))
        if let mark {
          Capsule().fill(.white).frame(width: 2, height: 10)
            .shadow(color: .black, radius: 1).offset(x: (g.size.width - 2) * mark)
        }
      }.frame(maxHeight: .infinity)
    }.frame(height: 5)
  }
  func usageBar(_ row: Limit?, weekly: Bool) -> some View {
    let percent = row.map { $0.percent ?? 100 } ?? 0
    return bar(
      percent / 100, percent >= 90 ? .red : percent >= 75 ? .orange : mint,
      mark: row?.elapsed(weekly: weekly, now: m.now))
  }
  func meter(_ title: String, _ window: Limit?, weekly: Bool) -> some View {
    let row = window.flatMap { $0.live(m.now) ? $0 : nil }
    let busy = m.pending.contains(m.page) || (m.page == 4 && m.refreshingClaude)
    return VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(title).font(.system(size: 12, weight: .semibold))
        Spacer()
        Text(row?.resetLabel(weekly: weekly) ?? "").foregroundStyle(.secondary)
      }
      Spacer()
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(row?.value ?? "—").font(.system(size: 27, weight: .semibold, design: .rounded))
          .monospacedDigit()
        if row?.percent != nil { Text("used").foregroundStyle(.secondary) }
        Spacer()
        Text(row.map { m.pace.label(m.paceKey(m.page,weekly),$0,weekly:weekly,now:m.now) } ?? (busy ? "Checking…" : "No current reading"))
          .foregroundStyle(.secondary)
      }
      Spacer()
      usageBar(row, weekly: weekly)
    }.font(.system(size: 11)).lineLimit(1).padding(14).frame(width: 276, height: 108).card()
      .contentShape(Rectangle()).help(
        row?.detail ?? "No current reading. Select to check usage in the browser.")
  }
  func quotaView(_ s: Service) -> some View {
    let data = m.quotas[s.rawValue]
    return HStack(spacing: 12) {
      Button {
        s.open(s.links[0].2)
      } label: {
        meter("5-hour session", data?.session, weekly: false)
      }
      Button {
        s.open(s.links[0].2)
      } label: {
        meter("Weekly", data?.week, weekly: true)
      }
    }.simultaneousGesture(
      DragGesture(minimumDistance: 40).onEnded { drag in
        guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
        if drag.translation.width < 0 && prefs.visible("ChatGPT") { m.page = 5 }
        if drag.translation.width > 0 && prefs.visible("Claude") { m.page = 4 }
      }
    ).onAppear { m.reloadActivity() }
  }
  var githubSubtitle: String {
    if case .success(let data)? = m.contributions { return "@" + data.login }
    return m.githubSource == .none ? "Not connected" : "Your account"
  }
  @ViewBuilder func githubFailure(_ error: FetchError) -> some View {
    Text(error == .missing ? "GitHub CLI missing" : "Couldn’t reach GitHub").bold()
    Text(
      error == .missing
        ? "Install gh again, or disconnect and use another sign-in."
        : "Check your connection, then try again."
    ).font(.caption).foregroundStyle(.secondary)
    chip("Retry") { m.reloadActivity() }
  }
  @ViewBuilder var githubView: some View {
    let tab = m.githubTab
    VStack(alignment: .leading, spacing: 4) {
      if m.githubSource == .none {
        githubConnect
      } else if tab == 0 {
        switch m.contributions {
        case .success(let data)?: Heatmap(data: data)
        case .failure(let error)?: githubFailure(error)
        case nil: Text("Loading your contributions…").foregroundStyle(.secondary)
        }
      } else {
        switch m.inboxes[tab] {
        case .failure(let error)?: githubFailure(error)
        case .success(let box)?: tickets(box, tab)
        case nil: Text("Checking GitHub…").foregroundStyle(.secondary)
        }
      }
    }.frame(width: 564, height: 114, alignment: .leading)
      .font(.system(size: 12)).onAppear { m.reloadActivity() }
  }
  @ViewBuilder func tickets(_ box: Inbox, _ tab: Int) -> some View {
    if box.items.isEmpty { Text("Nothing open here").foregroundStyle(.secondary) }
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(box.items, id: \.html_url) { item in
          Button {
            if item.html_url.scheme == "https", item.html_url.host == "github.com" {
              NSWorkspace.shared.open(item.html_url)
            }
          } label: {
            HStack {
              Text("#" + String(item.number)).foregroundStyle(.secondary)
              Text(item.title).lineLimit(1).truncationMode(.tail)
              Spacer()
              Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
            }.frame(height: 24).padding(.trailing, 12).contentShape(Rectangle())
          }.help(item.html_url.absoluteString + " " + item.title)
        }
      }
    }.id(tab)
    if let date = m.checked[tab] {
      Text(
        "Updated " + date.formatted(date: .omitted, time: .shortened) + " · Showing "
          + String(box.items.count) + " of " + String(box.total_count)
      ).foregroundStyle(.secondary).font(.caption2)
    }
  }
}

func testUsage() {
  var q = Quotas()
  let now = Date(timeIntervalSince1970: 100)
  let codex = Data(
    #"{"type":"event_msg","timestamp":"1970-01-01T00:01:30.000Z","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":0,"resets_at":300},"secondary":{"window_minutes":10080,"used_percent":38,"resets_at":600}}}}"#
      .utf8)
  q.consume(codex, claude: false, now: now)
  precondition(q.session?.percent == 0 && q.week?.percent == 38)
  var expired = Quotas()
  expired.consume(codex, claude: false, now: Date(timeIntervalSince1970: 305))
  precondition(expired.session == nil && expired.week?.percent == 38)
  let claude = Data(
    #"{"type":"assistant","timestamp":"1970-01-01T00:01:31.000Z","quotaLimits":{"status":"rejected","rateLimitType":"five_hour","resetsAt":400}}"#
      .utf8)
  q.consume(claude, claude: true, now: now)
  precondition(q.session?.value == "Limit hit")
  let json = Data(
    #"{"total_count":1,"items":[{"title":"Check layout","number":123,"html_url":"https://github.com/example/project/pull/123"}]}"#
      .utf8)
  let result = try? JSONDecoder().decode(Inbox.self, from: json)
  precondition(result?.items.first?.number == 123)
  let sample =
    #"{"oauthAccount":{"accountUuid":"A"},"cachedUsageUtilization":{"accountUuid":"A","fetchedAtMs":90000,"utilization":{"five_hour":{"utilization":77,"resets_at":"1970-01-01T00:01:39+00:00"},"seven_day":{"utilization":44,"utilization_precise":43.2,"resets_at":"1970-01-07T00:00:00+00:00"}}}}"#
  var windows = Quotas()
  windows.consumeClaudeCache(Data(sample.utf8), now: now)
  precondition(windows.session == nil && windows.week?.percent == 43.2)
  precondition(windows.week?.observed == Date(timeIntervalSince1970: 90))
  windows.add(Limit(percent: 48, reset: now + 1000, observed: now), weekly: true, now: now)
  windows.consumeClaudeCache(Data(sample.utf8), now: now)
  precondition(windows.week?.percent == 48)
  var mismatch = Quotas()
  mismatch.consumeClaudeCache(
    Data(
      sample.replacingOccurrences(
        of: #""oauthAccount":{"accountUuid":"A""#, with: #""oauthAccount":{"accountUuid":"B""#
      ).utf8), now: now)
  precondition(mismatch.week == nil)
  let fallback = sample.replacingOccurrences(of: #""utilization_precise":43.2,"#, with: "")
  mismatch.consumeClaudeCache(Data(fallback.utf8), now: now)
  precondition(mismatch.week?.percent == 44)
  let idle = sample.replacingOccurrences(
    of: #"{"utilization":77,"resets_at":"1970-01-01T00:01:39+00:00"}"#,
    with: #"{"utilization":0,"resets_at":null}"#)
  var waiting = Quotas()
  waiting.consumeClaudeCache(Data(idle.utf8), now: now)
  precondition(waiting.session?.percent == 0 && waiting.session?.reset == nil)
  precondition(waiting.session?.live(now) == true && waiting.session?.live(now + 18000) == false)
  precondition(!Quotas.shouldRefresh(waiting, tried: nil, now: now))
  precondition(Quotas.shouldRefresh(waiting, tried: nil, now: now + 300))
  precondition(!Quotas.shouldRefresh(waiting, tried: now + 200, now: now + 300))
  precondition(Quotas.shouldRefresh(Quotas(), tried: nil, now: now))
  precondition(waiting.fresh(now) && !waiting.fresh(now + 300) && !Quotas().fresh(now))
  precondition(claudeConfigDir(NSHomeDirectory() + "/.claude/") == nil)
  precondition(claudeConfigDir("/tmp/work") == "/tmp/work")
  if case .success = runTool("supernotch-no-such-tool", [], environment: [:], timeout: 1) {
    preconditionFailure()
  }
  print("Idle window, refresh throttle and profile environment checks passed")
  print(
    "Claude weekly snapshot, account matching, precision, expiration and freshness checks passed")
  print("Quota, expiration and GitHub fixture checks passed")
}
