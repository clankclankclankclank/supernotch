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
  var width: CGFloat {
    switch self {
    case .compact: 540
    case .classic: 624
    }
  }
  var scale: CGFloat { width / 624 }
  var wings: CGFloat { self == .compact ? 104 : 128 }
  func height(_ inset: CGFloat) -> CGFloat {
    inset + ceil(scale * 204)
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
    "Tools", "Battery",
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
  // Takes the target's place, so it lands after it when moving right and before it when moving left.
  static func moving(_ key: String, to target: String, in order: [String]) -> [String] {
    guard let from = order.firstIndex(of: key), let to = order.firstIndex(of: target) else {
      return order
    }
    var result = order
    result.remove(at: from)
    result.insert(key, at: to)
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
    // Off until chosen in Settings. Runs once, so older installs lose the extra buttons too.
    if !defaults.bool(forKey: "optionalTools") {
      hidden.formUnion(["Finder", "Tools"])
      defaults.set(Array(hidden), forKey: "hidden")
      defaults.set(true, forKey: "optionalTools")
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
// Drag a shortcut along its row. Nothing moves in the layout until it is dropped: the held one
// follows the pointer and the others only slide aside, so the drag never loses its view.
struct Movable: ViewModifier {
  @ObservedObject var m: Model
  let prefs: Preferences
  let key: String
  let keys: [String]
  let row: String
  let slot: CGFloat
  func body(content: Content) -> some View {
    let index = keys.firstIndex(of: key) ?? 0
    let held = m.dragged == row + key
    let from = keys.firstIndex { row + $0 == m.dragged }
    let shift =
      held ? m.dragX : from.map { slot * Movable.aside(index, from: $0, to: m.dragTo) } ?? 0
    content.background(.black.opacity(held ? 1 : 0), in: .rect(cornerRadius: 10))
      .scaleEffect(held ? 1.06 : 1).offset(x: shift).zIndex(held ? 1 : 0)
      // High priority, so letting go does not also press the button.
      .highPriorityGesture(
        DragGesture(minimumDistance: 5, coordinateSpace: .named(row)).onChanged { drag in
          let (x, to) = landing(drag, index)
          if !held {
            m.dragTo = index
            m.dragged = row + key
          }
          m.dragX = x
          if to != m.dragTo { withAnimation(.easeOut(duration: 0.16)) { m.dragTo = to } }
        }.onEnded { drag in
          let to = landing(drag, index).to
          withAnimation(.easeOut(duration: 0.14)) {
            m.dragTo = to
            m.dragX = CGFloat(to - index) * slot
          } completion: {
            // Everything already sits where the new order puts it, so swap without animating.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
              m.dragged = nil
              prefs.order = Preferences.moving(key, to: keys[to], in: prefs.order)
            }
          }
        })
  }
  func landing(_ drag: DragGesture.Value, _ index: Int) -> (x: CGFloat, to: Int) {
    let x = min(
      max(drag.translation.width, -CGFloat(index) * slot), CGFloat(keys.count - 1 - index) * slot)
    return (x, index + Int((x / slot).rounded()))
  }
  // Slots a neighbor moves to make room.
  static func aside(_ index: Int, from: Int, to: Int) -> CGFloat {
    index > from && index <= to ? -1 : index < from && index >= to ? 1 : 0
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
  var starButton: some View {
    Button {
      NSWorkspace.shared.open(URL(string: "https://github.com/clankclankclankclank/supernotch")!)
    } label: {
      logo(.github, 15).frame(width: 28, height: 28)
        .overlay(alignment: .topTrailing) {
          Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.yellow)
            .padding(1.5).background(.black, in: .circle)
        }
    }.buttonStyle(Soft()).help("Star SuperNotch on GitHub")
      .accessibilityLabel("Star SuperNotch on GitHub")
  }
  func movable(_ key: String, in keys: [String], row: String, slot: CGFloat) -> Movable {
    Movable(m: m, prefs: prefs, key: key, keys: keys, row: row, slot: slot)
  }
  func tile(_ key: String) -> some View {
    let on = prefs.visible(key)
    let i = prefs.order.firstIndex(of: key) ?? 0
    return Button {
      shown(key).wrappedValue.toggle()
    } label: {
      VStack(spacing: 5) {
        glyph(key).font(.system(size: 15, weight: .medium)).frame(height: 18)
        Text(key).font(.system(size: 9.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
      }.frame(maxWidth: .infinity).frame(height: 54).opacity(on ? 1 : 0.7)
    }.buttonStyle(Soft(on: on, radius: 10)).help(on ? "Hide " + key : "Show " + key)
      .accessibilityLabel(key).accessibilityValue(on ? "Shown" : "Hidden")
      .contextMenu {
        Button("Move left") { prefs.order.swapAt(i, i - 1) }.disabled(i == 0)
        Button("Move right") { prefs.order.swapAt(i, i + 1) }
          .disabled(i == prefs.order.count - 1)
      }
  }
  var settings: some View {
    VStack(spacing: 10) {
      HStack(spacing: 4) {
        ForEach(prefs.order, id: \.self) { key in
          tile(key).modifier(
            movable(
              key, in: prefs.order, row: "settings", slot: 568 / CGFloat(prefs.order.count)))
        }
      }.coordinateSpace(name: "settings")
      HStack {
        Toggle("Stay on top", isOn: $prefs.stayOnTop)
          .help(
            "Raise SuperNotch above the menu bar. Some system overlays may still appear in front.")
        Spacer()
        Toggle(
          "Open at login",
          isOn: Binding(get: { prefs.openAtLogin }, set: { prefs.setOpenAtLogin($0) }))
        Spacer()
        Toggle("Song alerts", isOn: shown("Song alerts"))
        Spacer()
        Toggle("Count app time", isOn: $prefs.measure)
          .help("Counts foreground time for these apps on this Mac only")
        if !prefs.seconds.isEmpty {
          icon("trash", "Clear counted time", size: 11) {
            prefs.seconds = [:]
            prefs.save()
          }
        }
      }.padding(.horizontal, 14).frame(height: 40).card()
    }.toggleStyle(Switch()).font(.system(size: 11.5))
  }
}
