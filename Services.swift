import ServiceManagement
import SwiftUI

enum Service: Int, CaseIterable {
  case claude = 4
  case chatGPT, github
  var name: String { ["Claude", "ChatGPT", "GitHub"][rawValue - 4] }
  var bundle: String {
    ["com.anthropic.claudefordesktop", "com.openai.codex", "com.github.GitHubClient"][rawValue - 4]
  }
  var app: URL? {
    let workspace = NSWorkspace.shared
    if self == .chatGPT,
      let original = workspace.urlForApplication(withBundleIdentifier: "com.openai.chat")
    {
      return original
    }
    return workspace.urlForApplication(withBundleIdentifier: bundle)
  }
  var home: String {
    ["https://claude.ai", "https://chatgpt.com", "https://github.com"][rawValue - 4]
  }
  var links: [(String, String, String)] {
    switch self {
    case .claude:
      return [
        ("Usage", "chart.bar", "/settings/usage"), ("New chat", "square.and.pencil", "/new"),
        ("Projects", "folder", "/projects"),
      ]
    case .chatGPT:
      return [
        ("Codex usage", "chart.bar", "/codex/settings/usage"),
        ("New chat", "square.and.pencil", "/"), ("Explore GPTs", "square.grid.2x2", "/gpts"),
      ]
    case .github:
      return [
        ("Inbox", "bell", "/notifications"), ("Pull requests", "arrow.triangle.pull", "/pulls"),
        ("Issues", "circle.circle", "/issues"),
      ]
    }
  }
  func launch() {
    if let app {
      NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, error in
        if error != nil { DispatchQueue.main.async { self.open("") } }
      }
    } else {
      open("")
    }
  }
  func open(_ path: String) {
    if let url = URL(string: home + path) { NSWorkspace.shared.open(url) }
  }
  var image: NSImage? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "svg") else { return nil }
    return NSImage(contentsOf: url)
  }
}
enum PanelSize: String, CaseIterable {
  case compact = "Compact"
  case classic = "Classic"
  case reference = "Reference"
  var width: CGFloat {
    switch self {
    case .compact: 540
    case .classic: 624
    case .reference: 640
    }
  }
  var scale: CGFloat { width / 624 }
  var wings: CGFloat { self == .compact ? 104 : 128 }
  func height(_ inset: CGFloat) -> CGFloat {
    let fit = inset + ceil(scale * 204)
    return self == .reference ? max(285, fit) : fit
  }
}
final class Preferences: ObservableObject {
  let defaults = UserDefaults.standard
  private var sizeKey = "panelSize"
  func selectDisplay(_ number: UInt32) {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return }
    let key = "panelSize-" + (CFUUIDCreateString(nil, uuid) as String)
    guard sizeKey != key else { return }
    sizeKey = key
    let value =
      PanelSize(
        rawValue: defaults.string(forKey: key) ?? defaults.string(forKey: "panelSize") ?? "")
      ?? .compact
    if size != value { size = value }
  }
  @Published var size =
    PanelSize(rawValue: UserDefaults.standard.string(forKey: "panelSize") ?? "") ?? .compact
  {
    didSet { defaults.set(size.rawValue, forKey: sizeKey) }
  }
  static let tools = [
    "Calendar", "Reminders", "Focus", "Claude", "ChatGPT", "GitHub", "YouTube", "Siri", "Finder",
    "Notes", "Calculator",
  ]
  @Published var order = Preferences.savedOrder() {
    didSet { defaults.set(order, forKey: "toolOrder") }
  }
  static func savedOrder() -> [String] {
    var result: [String] = []
    for key in (UserDefaults.standard.stringArray(forKey: "toolOrder") ?? []) + tools
    where tools.contains(key) && !result.contains(key) { result.append(key) }
    return result
  }
  @Published var hidden: Set<String> { didSet { defaults.set(Array(hidden), forKey: "hidden") } }
  @Published var stayOnTop = UserDefaults.standard.object(forKey: "stayOnTop") as? Bool ?? true {
    didSet { defaults.set(stayOnTop, forKey: "stayOnTop") }
  }
  @Published var openAtLogin = SMAppService.mainApp.status == .enabled
  func setOpenAtLogin(_ on: Bool) {
    let service = SMAppService.mainApp
    do { if on { try service.register() } else { try service.unregister() } } catch {
      NSLog("SuperNotch login item: %@", error.localizedDescription)
    }
    openAtLogin = service.status == .enabled
    if openAtLogin != on { SMAppService.openSystemSettingsLoginItems() }
  }
  @Published var measure: Bool { didSet { defaults.set(measure, forKey: "measure") } }
  @Published var seconds: [String: Int]
  private var day: Date
  init() {
    hidden = Set(UserDefaults.standard.stringArray(forKey: "hidden") ?? [])
    measure = UserDefaults.standard.bool(forKey: "measure")
    day = Calendar.current.startOfDay(for: Date())
    seconds = [:]
    if defaults.object(forKey: "usageDay") as? Date == day {
      seconds = defaults.dictionary(forKey: "seconds") as? [String: Int] ?? [:]
    }
  }
  func visible(_ key: String) -> Bool { !hidden.contains(key) }
  func tick() {
    let today = Calendar.current.startOfDay(for: Date())
    if today != day {
      seconds = [:]
      day = today
      save()
    }
    guard measure, let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
      return
    }
    for service in Service.allCases
    where visible(service.name)
      && (id == service.bundle || (service == .chatGPT && id == "com.openai.chat"))
    {
      seconds[service.name, default: 0] += 1
      if seconds[service.name, default: 0] % 15 == 0 { save() }
    }
  }
  func save() {
    defaults.set(day, forKey: "usageDay")
    defaults.set(seconds, forKey: "seconds")
  }
}
extension Dashboard {
  func logo(_ service: Service, _ size: CGFloat) -> some View {
    Image(nsImage: service.image ?? NSImage()).renderingMode(.template).resizable().scaledToFit()
      .frame(width: size, height: size)
  }
  func serviceButton(_ s: Service) -> some View {
    let selected = m.page == s.rawValue
    return Button {
      if selected { s.launch() } else { m.page = s.rawValue }
    } label: {
      logo(s, 15).frame(width: 28, height: 28)
    }.buttonStyle(Soft(on: selected)).help(selected ? "Open " + s.name : s.name)
      .accessibilityLabel(s.name)
      .contextMenu {
        if prefs.measure {
          Text(
            String(
              format: "%dm %02ds in app today", prefs.seconds[s.name, default: 0] / 60,
              prefs.seconds[s.name, default: 0] % 60))
        }
        Button("Open " + s.name) { s.launch() }
        ForEach(s.links.indices, id: \.self) { i in Button(s.links[i].0) { s.open(s.links[i].2) } }
      }
  }
  func shown(_ key: String) -> Binding<Bool> {
    Binding(
      get: { prefs.visible(key) },
      set: { on in
        if on { prefs.hidden.remove(key) } else { prefs.hidden.insert(key) }
        if key == "Calendar" || key == "Reminders" { m.agenda() }
      })
  }
  func move(_ i: Int, by step: Int) -> some View {
    Button {
      prefs.order.swapAt(i, i + step)
    } label: {
      Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
        .font(.system(size: 9, weight: .semibold)).frame(width: 18, height: 18)
    }.buttonStyle(Soft(radius: 5)).disabled(!prefs.order.indices.contains(i + step))
      .help(step < 0 ? "Move left" : "Move right")
      .accessibilityLabel("Move " + prefs.order[i] + (step < 0 ? " left" : " right"))
  }
  var settings: some View {
    VStack(spacing: 6) {
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 3
      ) {
        ForEach(Array(prefs.order.enumerated()), id: \.element) { i, key in
          HStack(spacing: 0) {
            Text(key).opacity(prefs.visible(key) ? 1 : 0.5)
            Spacer()
            move(i, by: -1)
            move(i, by: 1)
            Toggle("", isOn: shown(key)).accessibilityLabel("Show " + key)
          }.padding(.horizontal, 7).frame(height: 21)
            .background(.white.opacity(0.06), in: .rect(cornerRadius: 6))
        }
        // Shares the grid's last cell so the switches below keep their full labels.
        HStack(spacing: 14) {
          if !prefs.seconds.isEmpty {
            Button("Clear time") {
              prefs.seconds = [:]
              prefs.save()
            }.foregroundStyle(.secondary)
          }
          if !prefs.hidden.isEmpty {
            Button("Show all") {
              prefs.hidden = []
              m.agenda()
            }.foregroundStyle(mint)
          }
        }.frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 7)
      }
      HStack(spacing: 16) {
        Toggle("Stay on top", isOn: $prefs.stayOnTop)
          .help(
            "Raise SuperNotch above the menu bar. Some system overlays may still appear in front.")
        Toggle(
          "Open at login",
          isOn: Binding(get: { prefs.openAtLogin }, set: { prefs.setOpenAtLogin($0) }))
        Toggle("Song alerts", isOn: shown("Song alerts"))
        Toggle("Count app time", isOn: $prefs.measure)
          .help("Counts foreground time for these apps on this Mac only")
        Spacer()
      }.padding(.horizontal, 7)
    }.toggleStyle(Switch()).font(.system(size: 11))
  }
}
