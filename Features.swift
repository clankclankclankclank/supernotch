import SwiftUI
import UniformTypeIdentifiers

#if SUPERNOTCH_SPARKLE
  import Sparkle
#endif

@MainActor enum Updates {
  #if SUPERNOTCH_SPARKLE
    static let controller = SPUStandardUpdaterController(
      startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    static func start() { _ = controller }
    static func check() { controller.checkForUpdates(nil) }
    static let available = true
  #else
    static func start() {}
    static func check() {}
    static let available = false
  #endif
}

extension Limit {
  static func duration(weekly: Bool) -> Double { weekly ? 604800 : 18000 }
  // Fraction of the window that has passed, drawn as the pace mark on the usage bar.
  func elapsed(weekly: Bool, now: Date) -> Double? {
    reset.map { min(1, max(0, 1 - $0.timeIntervalSince(now) / Limit.duration(weekly: weekly))) }
  }
  static func short(_ date: Date, weekly: Bool) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    return weekly ? date.formatted(.dateTime.weekday(.abbreviated)) + " " + time : time
  }
  func resetLabel(weekly: Bool) -> String {
    reset.map { "Resets " + Limit.short($0, weekly: weekly) } ?? "Not started"
  }
  var detail: String {
    (reset.map { "Resets " + $0.formatted() + " · " } ?? "") + "Recorded " + observed.formatted()
      + ". The white mark shows how much of the window has passed."
  }
  func forecast(weekly: Bool, now: Date) -> String {
    guard let reset else { return "No active window" }
    guard reset > now else { return "Waiting for refresh" }
    guard let p = percent, p < 100 else { return "Limit reached" }
    let duration = Limit.duration(weekly: weekly)
    let elapsed = duration - reset.timeIntervalSince(observed)
    guard now.timeIntervalSince(observed) < (weekly ? 21600 : 1800) else { return "Older snapshot" }
    guard elapsed >= (weekly ? 3600 : 600), elapsed <= duration, p > 0 else {
      return "Too early to estimate"
    }
    let eta = observed.addingTimeInterval(elapsed * (100 - p) / p)
    if eta <= now { return "Near limit" }
    if eta < reset {
      // Minutes would be false precision days ahead, and they do not fit the card.
      return "Est. limit "
        + (weekly
          ? eta.formatted(.dateTime.weekday(.abbreviated).hour()) : Limit.short(eta, weekly: false))
    }
    return "Est. " + String(Int((p * duration / elapsed).rounded())) + "% at reset"
  }
}

struct Channel {
  var title: String
  var values: [String]
  var labels: [String]
  var imported = false
  static func parse(_ data: Data) -> Channel? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let item = (json["items"] as? [[String: Any]])?.first,
      let stats = item["statistics"] as? [String: Any],
      let title = (item["snippet"] as? [String: Any])?["title"] as? String
    else { return nil }
    func count(_ key: String) -> String { UInt64(stats[key] as? String ?? "")?.formatted() ?? "—" }
    return Channel(
      title: title,
      values: [
        count("viewCount"),
        stats["hiddenSubscriberCount"] as? Bool == true ? "Hidden" : count("subscriberCount"),
        count("videoCount"),
      ], labels: ["Lifetime views", "Subscribers", "Public videos"])
  }
  static func studio(_ text: String) -> Channel? {
    func split(_ line: Substring) -> [String] {
      var result = [String]()
      var field = ""
      var quoted = false
      for c in line {
        if c == "\"" {
          quoted.toggle()
        } else if c == "," && !quoted {
          result.append(field)
          field = ""
        } else {
          field.append(c)
        }
      }
      return result + [field]
    }
    let rows = text.split(whereSeparator: { $0.isNewline }).prefix(12).map(split)
    guard let keys = rows.first,
      let values = rows.dropFirst().first(where: { $0.first?.lowercased() == "total" })
    else { return nil }
    func value(_ prefix: String) -> String {
      guard let i = keys.firstIndex(where: { $0.lowercased().hasPrefix(prefix) }), i < values.count
      else { return "—" }
      return values[i].isEmpty ? "—" : values[i]
    }
    guard value("views") != "—" else { return nil }
    return Channel(
      title: "Studio export · selected period",
      values: [value("views"), value("watch time"), value("subscribers")],
      labels: ["Views", "Watch hours", "Net subscribers"], imported: true)
  }
}
extension Model {
  func chooseProfile(_ id: Int) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.showsHiddenFiles = true
    panel.message =
      id == 4
      ? "Select a Claude Code profile containing projects or supernotch-usage.json"
      : "Select a Codex home containing sessions"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let names = id == 4 ? ["projects", "supernotch-usage.json"] : ["sessions"]
    guard
      names.contains(where: {
        FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path)
      })
    else {
      let a = NSAlert()
      a.messageText = "Profile data missing"
      a.informativeText = panel.message ?? ""
      a.runModal()
      return
    }
    let path = url.standardizedFileURL.path
    if !profiles(id).contains(path) {
      UserDefaults.standard.set(profiles(id) + [path], forKey: "roots-\(id)")
    }
    switchProfile(id, path)
  }
  func profiles(_ id: Int) -> [String] {
    let standard = NSHomeDirectory() + (id == 4 ? "/.claude" : "/.codex")
    return [standard]
      + (UserDefaults.standard.stringArray(forKey: "roots-\(id)") ?? []).filter { $0 != standard }
  }
  func root(_ id: Int) -> String {
    let p = UserDefaults.standard.string(forKey: "current-\(id)") ?? ""
    return profiles(id).contains(p) ? p : profiles(id)[0]
  }
  func switchProfile(_ id: Int, _ path: String) {
    UserDefaults.standard.set(path, forKey: "current-\(id)")
    quotas[id] = nil
    if id == 4 { claudeError = nil }
    reloadActivity()
  }
  func importStudio() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.commaSeparatedText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let raw = try? String(contentsOf: url, encoding: .utf8), let parsed = Channel.studio(raw)
    else {
      notice = "Choose English Studio Table data.csv with a Total row."
      return
    }
    ytRequest?.cancel()
    ytRequest = nil
    channel = parsed
    notice = ""
  }
  func connectYT() {
    let alert = NSAlert()
    alert.messageText = "YouTube channel statistics"
    alert.informativeText =
      "Enter a channel handle and a YouTube Data API v3 key. The key is sent to Google and held in memory until you disconnect or quit."
    let handle = NSTextField(string: ytHandle)
    let key = NSSecureTextField()
    handle.placeholderString = "@channel or channel ID"
    key.placeholderString = "Google API key"
    let box = NSStackView(views: [handle, key])
    box.orientation = .vertical
    box.frame = NSRect(x: 0, y: 0, width: 320, height: 60)
    for field in [handle, key] {
      field.widthAnchor.constraint(equalToConstant: 315).isActive = true
    }
    alert.accessoryView = box
    alert.addButton(withTitle: "Connect")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = handle
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let h = handle.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let k = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !h.isEmpty, !k.isEmpty else {
      notice = "Enter both a channel and API key."
      return
    }
    ytHandle = h
    ytKey = k
    channel = nil
    fetchYT()
  }
  func fetchYT() {
    guard !ytKey.isEmpty else { return }
    ytRequest?.cancel()
    var url = URLComponents(string: "https://www.googleapis.com/youtube/v3/channels")!
    url.queryItems = [
      URLQueryItem(name: "part", value: "snippet,statistics"),
      URLQueryItem(
        name: ytHandle.hasPrefix("UC") && ytHandle.count == 24 ? "id" : "forHandle", value: ytHandle
      ),
    ]
    guard let endpoint = url.url else { return }
    var req = URLRequest(
      url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    req.setValue(ytKey, forHTTPHeaderField: "X-Goog-Api-Key")
    notice = "Loading…"
    let token = UUID()
    ytID = token
    ytRequest = URLSession.shared.dataTask(with: req) { data, response, error in
      DispatchQueue.main.async {
        guard self.ytID == token, self.ytRequest != nil else { return }
        self.ytRequest = nil
        guard error == nil, let data, let result = Channel.parse(data) else {
          self.notice = "Couldn’t load channel. Check handle, API access and network."
          return
        }
        self.channel = result
        self.notice = "Updated " + Date().formatted(date: .omitted, time: .shortened)
      }
    }
    ytRequest?.resume()
  }
}
extension Dashboard {
  var creatorView: some View {
    VStack(spacing: 7) {
      if let ch = m.channel {
        HStack(spacing: 9) {
          ForEach(0..<3, id: \.self) { i in
            VStack(spacing: 3) {
              Text(ch.values[i]).font(.system(size: 22, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
              Text(ch.labels[i]).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 182, height: 84).card()
          }
        }
      } else {
        Text("Connect a public channel or import your YouTube Studio report.").foregroundStyle(
          .secondary)
      }
      Text(
        m.notice.isEmpty
          ? (m.channel?.imported == true ? "Imported locally" : "CSV stays on this Mac") : m.notice
      ).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
  }
  @ViewBuilder var creatorControls: some View {
    chip("Connect") { m.connectYT() }
    chip("Import CSV") { m.importStudio() }
    chip("Studio") { NSWorkspace.shared.open(URL(string: "https://studio.youtube.com")!) }
    if m.channel != nil || !m.ytKey.isEmpty {
      icon("xmark", "Disconnect") {
        m.ytRequest?.cancel()
        m.ytRequest = nil
        m.ytKey = ""
        m.ytHandle = ""
        m.channel = nil
        m.notice = ""
      }
    }
    if !m.ytKey.isEmpty { icon("arrow.clockwise", "Reload channel") { m.fetchYT() } }
  }
}

extension Dashboard {
  static let siriSymbol =
    NSImage(systemSymbolName: "siri", accessibilityDescription: nil) == nil ? "waveform" : "siri"
  @ViewBuilder func glyph(_ key: String) -> some View {
    if let service = Service.allCases.first(where: { $0.name == key }) {
      logo(service, 16)
    } else {
      Image(
        systemName: [
          "Calendar": "calendar", "Reminders": "checklist", "Focus": "timer",
          "Battery": "battery.75", "YouTube": "play.rectangle.fill", "Finder": "folder",
          "Tools": "square.stack.3d.up", "Siri": Dashboard.siriSymbol,
        ][key] ?? "questionmark")
    }
  }
  @ViewBuilder func tool(_ key: String) -> some View {
    switch key {
    case "Calendar": tab(1, "calendar", "All events")
    case "Reminders": tab(2, "checklist", "All reminders")
    case "Battery": tab(12, "battery.75", "Battery · Mac and AirPods")
    case "Focus": tab(3, "timer", "Focus presets")
    case "YouTube": tab(9, "play.rectangle.fill", "YouTube analytics")
    case "Siri":
      // Apple's own Siri mark, missing from older macOS symbol sets.
      icon(Dashboard.siriSymbol, "Ask Siri", size: 15) {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Siri.app"))
      }
    case "Finder":
      // Launching Finder can leave it behind other windows. Opening the home folder always brings a
      // window forward, and it is not a protected folder, so macOS asks for no permission.
      icon("folder", key) {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
      }
    case "Tools":
      icon(
        "square.stack.3d.up", "Live tasks, workflows, clipboard and layouts",
        on: [11, 13, 14, 15].contains(m.page)
      ) { m.page = 11 }
    default: if let s = Service.allCases.first(where: { $0.name == key }) { serviceButton(s) }
    }
  }
  func profileMenu(_ s: Service) -> some View {
    let id = s.rawValue
    let selected = m.root(id)
    return Menu {
      Button("Open " + s.name) { s.launch() }
      Button("Account usage in browser") { s.open(s.links[0].2) }
      Divider()
      ForEach(m.profiles(id), id: \.self) { path in
        Button((path == selected ? "✓ " : "") + path) { m.switchProfile(id, path) }
      }
      Divider()
      if id == 4 { Button("Track Claude session…") { m.copyClaudeCommand() } }
      Button("Add profile folder…") { m.chooseProfile(id) }
      if selected != m.profiles(id)[0] {
        Button("Forget this folder") {
          UserDefaults.standard.set(m.profiles(id).filter { $0 != selected }, forKey: "roots-\(id)")
          m.switchProfile(id, m.profiles(id)[0])
        }
      }
    } label: {
      Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
    }
    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Soft()).fixedSize()
    .help("Open, profiles and tracking · " + selected).accessibilityLabel("More options")
  }
}
func testFeatures() {
  let now = Date()
  let usage = Limit(percent: 60, reset: now + 9000, observed: now)
  precondition(usage.forecast(weekly: false, now: now).hasPrefix("Est. limit"))
  precondition(usage.forecast(weekly: false, now: now + 2000) == "Older snapshot")
  precondition(usage.elapsed(weekly: false, now: now) == 0.5)
  let idle = Limit(percent: 0, reset: nil, observed: now)
  precondition(idle.forecast(weekly: false, now: now) == "No active window")
  precondition(idle.elapsed(weekly: false, now: now) == nil)
  precondition(sessionCommand(profile: nil, script: "/s")?.hasPrefix("claude ") == true)
  precondition(sessionCommand(profile: "/p", script: "/s")?.hasPrefix("CLAUDE_CONFIG_DIR='/p' ") == true)
  let csv = Channel.studio("Content,Views,Watch time (hours),Subscribers\r\nTotal,\"1,200\",15,6")
  precondition(csv?.values == ["1,200", "15", "6"])
  let yt = Channel.parse(
    Data(
      #"{"items":[{"snippet":{"title":"Channel"},"statistics":{"viewCount":"20","hiddenSubscriberCount":true,"videoCount":"2"}}]}"#
        .utf8))
  precondition(yt?.values == ["20", "Hidden", "2"])
  print("Forecast and YouTube parser checks passed")
}

func testProfiles() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let now = Date()
  for n in [12, 77] {
    let dir = root.appendingPathComponent(String(n))
    let logs = dir.appendingPathComponent("sessions")
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    let record: [String: Any] = [
      "type": "event_msg", "timestamp": ISO8601DateFormatter().string(from: now),
      "payload": [
        "type": "token_count",
        "rate_limits": [
          "limit_id": "codex",
          "primary": [
            "window_minutes": 300, "used_percent": n,
            "resets_at": Int(now.timeIntervalSince1970) + 500,
          ],
        ],
      ],
    ]
    try JSONSerialization.data(withJSONObject: record).write(
      to: logs.appendingPathComponent("test.jsonl"))
    let usage = Quotas.read(claude: false, profile: dir.path)
    precondition(usage.session?.percent == Double(n) && usage.week == nil)
    let status = [
      "seven_day": [
        "used_percentage": Double(n), "observed": now.timeIntervalSince1970,
        "resets_at": now.timeIntervalSince1970 + 3600,
      ]
    ]
    try JSONSerialization.data(withJSONObject: status).write(
      to: dir.appendingPathComponent("supernotch-usage.json"))
    let c = Quotas.read(claude: true, profile: dir.path)
    precondition(c.week?.percent == Double(n) && c.session == nil)
  }
  print("Independent Claude and Codex profile checks passed")
}

func shellArgument(_ text: String) -> String {
  "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
func sessionCommand(profile: String?, script: String) -> String? {
  let options = [
    "statusLine": ["type": "command", "command": "/bin/bash " + shellArgument(script)]
  ]
  guard
    let data = try? JSONSerialization.data(
      withJSONObject: options, options: [.withoutEscapingSlashes]),
    let json = String(data: data, encoding: .utf8)
  else { return nil }
  return (profile.map { "CLAUDE_CONFIG_DIR=" + shellArgument($0) + " " } ?? "")
    + "claude --settings " + shellArgument(json)
}
extension Model {
  func copyClaudeCommand() {
    guard let script = Bundle.main.path(forResource: "claude-status", ofType: "sh"),
      let command = sessionCommand(profile: claudeConfigDir(root(4)), script: script)
    else { return }
    let a = NSAlert()
    a.messageText = "Track one Claude Code session"
    a.informativeText =
      "Run this in Terminal to start a new session with quota tracking. The status line changes for that session only. When Claude reports limits, the helper saves numeric percentages and times inside the selected profile. Your settings and existing sessions stay unchanged."
    let field = NSTextField(wrappingLabelWithString: command)
    field.frame = NSRect(x: 0, y: 0, width: 360, height: 110)
    field.isSelectable = true
    a.accessoryView = field
    a.addButton(withTitle: "Copy command")
    a.addButton(withTitle: "Cancel")
    if a.runModal() == .alertFirstButtonReturn {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(command, forType: .string)
    }
  }
}

extension Dashboard {
  func summaryRow(_ label: String, _ limit: Limit?, weekly: Bool) -> some View {
    let row = limit.flatMap { $0.live(m.now) ? $0 : nil }
    return HStack(spacing: 8) {
      Text(label).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
      usageBar(row, weekly: weekly)
      Text(row?.value ?? "—").monospacedDigit().frame(width: 52, alignment: .trailing)
    }.font(.system(size: 12)).help(row?.detail ?? "No current reading")
  }
  var combinedUsage: some View {
    HStack(spacing: 12) {
      ForEach([Service.claude, .chatGPT], id: \.rawValue) { s in
        if prefs.visible(s.name) {
          let data = m.quotas[s.rawValue]
          Button {
            m.page = s.rawValue
          } label: {
            VStack(alignment: .leading, spacing: 0) {
              HStack(spacing: 6) {
                logo(s, 14)
                Text(s == .claude ? "Claude" : "Codex").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(usageStatus(s)).font(.system(size: 11)).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                  .foregroundStyle(.secondary)
              }.lineLimit(1)
              Spacer()
              summaryRow("5h", data?.session, weekly: false)
              Spacer()
              summaryRow("Week", data?.week, weekly: true)
            }.padding(14).frame(width: 276, height: 108).card().contentShape(Rectangle())
          }
        }
      }
    }.onAppear { m.reloadActivity() }
  }
}
