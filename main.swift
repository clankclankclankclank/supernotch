import Carbon
import Combine
import EventKit
import SwiftUI

let mint = Color(red: 0.43, green: 0.95, blue: 0.79)
let lilac = Color(red: 0.75, green: 0.68, blue: 1)
struct Focus {
  var duration = 1500
  var remaining = 1500
  var end: Date?
  mutating func reset(_ minutes: Int) {
    duration = minutes * 60
    remaining = duration
    end = nil
  }
  mutating func toggle(_ now: Date) {
    if end != nil {
      _ = tick(now)
      end = nil
    } else {
      if remaining == 0 { remaining = duration }
      end = now.addingTimeInterval(Double(remaining))
    }
  }
  mutating func tick(_ now: Date) -> Bool {
    guard let end else { return false }
    remaining = max(0, Int(ceil(end.timeIntervalSince(now))))
    if remaining == 0 {
      self.end = nil
      return true
    }
    return false
  }
  var label: String { String(format: "%02d:%02d", remaining / 60, remaining % 60) }
}
func agendaOrder(_ a: Date, _ endA: Date, _ b: Date, _ endB: Date, _ now: Date) -> Bool {
  if (endA <= now) != (endB <= now) { return endA > now }
  return endA <= now ? a > b : a < b
}
final class Model: ObservableObject {
  let tools = Toolbox()
  var pace = Pace()
  func paceKey(_ id: Int, _ weekly: Bool) -> String { "\(id):\(weekly):" + root(id) }
  let prefs = Preferences()
  @Published var channel: Channel?
  @Published var notice = ""
  @Published var songUntil = Date.distantPast
  var ytRequest: URLSessionDataTask?
  var ytID = UUID()
  var ytHandle = "", ytKey = ""
  var lastAgenda = Date.distantPast

  @Published var focus = Focus()
  @Published var pinned = false
  @Published var expanded = false
  @Published var now = Date()
  @Published var gap: CGFloat = 180
  @Published var height: CGFloat = 32
  @Published var player = UserDefaults.standard.string(forKey: "player") ?? Model.anyApp
  @Published var track = ""
  @Published var artist = ""
  @Published var playing = false
  @Published var page = 0 { didSet { dragged = nil } }
  @Published var quotas: [Int: Quotas] = [:] {
    didSet {
      for id in [4, 5] {
        pace.observe(paceKey(id, false), quotas[id]?.session, weekly: false)
        pace.observe(paceKey(id, true), quotas[id]?.week, weekly: true)
      }
    }
  }
  @Published var pending: Set<Int> = []
  @Published var refreshingClaude = false
  @Published var claudeError: FetchError?
  var claudeTried: [String: Date] = [:]
  @Published var githubTab = 0  // 0 is the heatmap, then Inbox.labels.
  @Published var contributions: Result<Contributions, FetchError>?
  @Published var githubLink = GitHubLink.idle
  @Published var githubSource =
    GitHubSource(rawValue: UserDefaults.standard.string(forKey: "githubSource") ?? "") ?? .none
  {
    didSet { UserDefaults.standard.set(githubSource.rawValue, forKey: "githubSource") }
  }
  var githubAttempt = UUID()
  var githubSession = GitHubSession.shared
  @Published var inboxes: [Int: Result<Inbox, FetchError>] = [:]
  @Published var checked: [Int: Date] = [:]
  @Published var reminders: [String] = []
  @Published var reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
  @Published var reminderMessage = ""
  @Published var eventMessage = ""
  @Published var events: [(String, String)] = []
  @Published var eventStatus = EKEventStore.authorizationStatus(for: .event)
  private var calendar = EKEventStore()
  private var taskStore = EKEventStore()
  private var generation = 0
  private var refreshWork: DispatchWorkItem?
  func scheduleRefresh() {
    refreshWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.agenda() }
    refreshWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
  }
  func retry() {
    calendar = EKEventStore()
    taskStore = EKEventStore()
    agenda()
  }
  func loadReminders() {
    generation += 1
    let token = generation
    reminderStatus = EKEventStore.authorizationStatus(for: .reminder)
    guard reminderStatus == .fullAccess else {
      reminders = []
      return
    }
    let store = taskStore
    let lists = store.calendars(for: .reminder)
    guard !lists.isEmpty else {
      reminders = []
      reminderMessage = "No lists found · Retry"
      return
    }
    if reminders.isEmpty { reminderMessage = "Loading reminders…" }
    let query = store.predicateForReminders(in: lists)
    store.fetchReminders(matching: query) { [store] items in
      let titles = items?.filter { !$0.isCompleted }.sorted {
        ($0.dueDateComponents?.date ?? .distantFuture)
          < ($1.dueDateComponents?.date ?? .distantFuture)
      }.map { $0.title ?? "Reminder" }
      DispatchQueue.main.async {
        guard self.generation == token, self.taskStore === store else { return }
        self.reminderMessage = titles == nil ? "Load failed · Retry" : ""
        self.reminders = titles ?? []
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
      if self.generation == token && self.reminderMessage == "Loading reminders…" {
        self.reminderMessage = "Timed out · Retry"
      }
    }
  }
  func connect(_ tasks: Bool) {
    let status = EKEventStore.authorizationStatus(for: tasks ? .reminder : .event)
    if status == .denied || status == .restricted {
      let pane = tasks ? "Privacy_Reminders" : "Privacy_Calendars"
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
        NSWorkspace.shared.open(url)
      }
      return
    }
    let done: (Bool, Error?) -> Void = { ok, error in
      DispatchQueue.main.async {
        self.retry()
        if !ok || error != nil {
          if tasks {
            self.reminderMessage = "Permission failed · Retry"
          } else {
            self.eventMessage = "Permission failed · Retry"
          }
        }
      }
    }
    if tasks {
      taskStore.requestFullAccessToReminders(completion: done)
    } else {
      calendar.requestFullAccessToEvents(completion: done)
    }
  }
  func agenda() {
    lastAgenda = Date()
    eventStatus = EKEventStore.authorizationStatus(for: .event)
    if prefs.visible("Reminders") {
      loadReminders()
    } else {
      generation += 1
      reminders = []
    }
    eventMessage = ""
    guard prefs.visible("Calendar"), eventStatus == .fullAccess,
      let day = Calendar.current.dateInterval(of: .day, for: Date())
    else {
      events = []
      return
    }
    let lists = calendar.calendars(for: .event)
    guard !lists.isEmpty else {
      events = []
      eventMessage = "No calendars found · Retry"
      return
    }
    let query = calendar.predicateForEvents(withStart: day.start, end: day.end, calendars: lists)
    let now = Date()
    events = calendar.events(matching: query).sorted {
      agendaOrder($0.startDate, $0.endDate, $1.startDate, $1.endDate, now)
    }.map {
      (
        $0.isAllDay ? "All day" : $0.startDate.formatted(date: .omitted, time: .shortened),
        $0.title ?? "Event"
      )
    }
  }
  @Published var seek: Double?
  @Published var cover: URL?
  @Published var coverRatio: CGFloat = 1
  @Published var dragged: String?  // The row and shortcut being moved.
  @Published var dragX: CGFloat = 0  // How far it has moved.
  @Published var dragTo = 0  // The slot it would land in.
  var artID = ""
  var source = ""
  // The closed notch drops a paused video, but keeps the song you were in the middle of.
  var showsArt: Bool {
    cover != nil && (playing || ["com.spotify.client", "com.apple.Music"].contains(source))
  }
  var artTries = 0
  @Published var position = 0.0
  @Published var length = 0.0
  @Published var shuffle = false
  @Published var looping = false
  func clearTrack() {
    cover = nil
    coverRatio = 1
    artID = ""
    position = 0
    length = 0
    shuffle = false
    looping = false
  }
  func select(_ name: String) {
    clearTrack()
    player = name
    UserDefaults.standard.set(name, forKey: "player")
    track = ""
    artist = ""
    playing = false
    media()
  }
  let queue = DispatchQueue(label: "playback")
  var busy = false
  func media(_ command: String = "") {
    if player == Model.anyApp { return systemMedia(command) }
    let name = player
    guard ["Spotify", "Music"].contains(name), !busy || !command.isEmpty else { return }
    let id = name == "Spotify" ? "com.spotify.client" : "com.apple.Music"
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
      clearTrack()
      track = "Open " + name
      artist = ""
      playing = false
      return
    }
    busy = true
    queue.async {
      let extra =
        name == "Spotify"
        ? "artwork url of current track, shuffling, repeating" : "\"\", false, false"
      let script = """
        with timeout of 3 seconds
            tell application "\(name)"
                \(command)
                if player state is stopped then return {"Ready", "", "stopped"}
                return {name of current track, artist of current track, player state as text, player position, duration of current track, \(extra)}
            end tell
        end timeout
        """
      var error: NSDictionary?
      let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
      let title = result?.atIndex(1)?.stringValue ?? "Player unavailable"
      let subtitle = result?.atIndex(2)?.stringValue ?? "Check Automation access"
      let active = result?.atIndex(3)?.stringValue == "playing"
      let position = result?.atIndex(4)?.doubleValue ?? 0
      let duration = result?.atIndex(5)?.doubleValue ?? 0
      let url = URL(string: result?.atIndex(6)?.stringValue ?? "")
      let shuffle = result?.atIndex(7)?.booleanValue ?? false
      let looping = result?.atIndex(8)?.booleanValue ?? false
      DispatchQueue.main.async {
        self.busy = false
        guard self.player == name else {
          self.media()
          return
        }
        self.source = id
        self.cover = url?.scheme == "https" ? url : nil
        self.length = name == "Spotify" && duration > 10000 ? duration / 1000 : duration
        self.position = max(0, min(self.length, position))
        self.shuffle = shuffle
        self.looping = looping
        self.announce(title, subtitle, active: active)
      }
    }
  }
}
struct Shell: Shape {
  func path(in rect: CGRect) -> Path {
    var p = Path()
    let w = rect.width
    let h = rect.height
    let r = min(24, h / 2)
    p.move(to: .zero)
    p.addLine(to: CGPoint(x: w, y: 0))
    p.addQuadCurve(to: CGPoint(x: w - 10, y: 10), control: CGPoint(x: w - 10, y: 0))
    p.addLine(to: CGPoint(x: w - 10, y: h - r))
    p.addQuadCurve(to: CGPoint(x: w - 10 - r, y: h), control: CGPoint(x: w - 10, y: h))
    p.addLine(to: CGPoint(x: 10 + r, y: h))
    p.addQuadCurve(to: CGPoint(x: 10, y: h - r), control: CGPoint(x: 10, y: h))
    p.addLine(to: CGPoint(x: 10, y: 10))
    p.addQuadCurve(to: .zero, control: CGPoint(x: 10, y: 0))
    return p
  }
}
// The one button look for the panel: quiet at rest, tinted on hover, filled when selected.
struct Soft: ButtonStyle {
  var on = false
  var filled = false
  var radius: CGFloat = 8
  var tint: Color?
  func makeBody(configuration: Configuration) -> some View {
    Face(style: self, configuration: configuration)
  }
  private struct Face: View {
    let style: Soft
    let configuration: Configuration
    // Spelled out because the @State macro plugin ships with Xcode, not the Command Line Tools.
    private let hovering = State(initialValue: false)
    @Environment(\.isEnabled) private var enabled
    var body: some View {
      let hover = hovering.wrappedValue
      let rest = style.on ? 0.17 : style.filled ? 0.07 : 0
      configuration.label
        .foregroundStyle(style.tint ?? .white.opacity(style.on || style.filled || hover ? 1 : 0.62))
        .background(
          .white.opacity(rest + (hover && enabled ? 0.08 : 0)),
          in: .rect(cornerRadius: style.radius)
        )
        .contentShape(.rect(cornerRadius: style.radius))
        .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.35)
        .onHover { hovering.wrappedValue = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }
  }
}
// Native switches lose their tint in a panel that never becomes key.
struct Switch: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: 6) {
        configuration.label
        Capsule().fill(configuration.isOn ? mint : .white.opacity(0.18)).frame(
          width: 25, height: 14
        )
        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
          Circle().fill(configuration.isOn ? .black : .white).padding(2)
        }
      }.contentShape(Rectangle()).animation(.easeOut(duration: 0.14), value: configuration.isOn)
    }.accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
  }
}
extension View {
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
  func card() -> some View {
    background(.white.opacity(0.07), in: .rect(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.07)))
  }
}
extension AnyTransition {
  // Fades in, but leaves at once so nothing hangs in the panel while it shrinks.
  static let closing = asymmetric(insertion: .opacity, removal: .identity)
}
struct Dashboard: View {
  @ObservedObject var m: Model
  @ObservedObject var prefs: Preferences
  func icon(
    _ symbol: String, _ hint: String, on: Bool = false, tint: Color? = nil, size: CGFloat = 13,
    _ action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: size, weight: .medium))
        .frame(width: 28, height: 28)
    }.buttonStyle(Soft(on: on, tint: tint)).help(hint).accessibilityLabel(hint)
      .accessibilityAddTraits(on ? .isSelected : [])
  }
  func chip(_ title: String, on: Bool = false, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(.system(size: 11, weight: .medium)).padding(.horizontal, 10)
        .frame(height: 26)
    }.buttonStyle(Soft(on: on, filled: true)).accessibilityAddTraits(on ? .isSelected : [])
  }
  func artwork(_ size: CGFloat, width: CGFloat? = nil) -> some View {
    AsyncImage(url: m.cover) { phase in
      if let image = phase.image {
        image.resizable().scaledToFill()
      } else {
        ZStack {
          lilac.opacity(0.16)
          Image(systemName: "music.note").foregroundStyle(lilac)
        }
      }
    }.frame(width: width ?? size, height: size).clipShape(.rect(cornerRadius: size / 5))
  }
  func stamp(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
  var music: some View {
    VStack(alignment: .leading, spacing: 5) {
      if m.player.isEmpty {
        Label("Now playing", systemImage: "waveform").foregroundStyle(lilac).font(.caption.bold())
        Text("Choose a player").font(.headline)
        HStack {
          ForEach(Model.players, id: \.self) { name in
            chip(name) { m.select(name) }
          }
        }
      } else {
        HStack(spacing: 12) {
          // Video thumbnails keep their wide shape.
          artwork(m.coverRatio > 1.2 ? 64 : 82, width: m.coverRatio > 1.2 ? 64 * m.coverRatio : nil)
            .id(m.cover).transition(.opacity).animation(
              .easeInOut(duration: 0.24), value: m.cover)
          VStack(alignment: .leading, spacing: 2) {
            Text(m.track.isEmpty ? "Connecting…" : m.track).font(
              .system(size: 13, weight: .semibold)
            ).help(m.track)
            Text(m.artist.isEmpty ? m.player : m.artist).font(.system(size: 11)).foregroundStyle(
              .secondary
            ).help(m.artist)
            HStack(spacing: 5) {
              Text(stamp(m.seek ?? m.position))
              Slider(
                value: Binding(get: { m.seek ?? m.position }, set: { m.seek = $0 }),
                in: 0...max(1, m.length)
              ) { editing in
                if !editing, let seconds = m.seek {
                  m.seekTo(seconds)
                  m.seek = nil
                }
              }.controlSize(.mini).tint(mint).disabled(m.length <= 0).accessibilityLabel(
                "Track position")
              Text(stamp(m.length))
            }.font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 8) {
              if m.player == "Spotify" {
                icon("shuffle", "Shuffle", tint: m.shuffle ? mint : nil, size: 12) {
                  m.media("set shuffling to (not shuffling)")
                }
              }
              icon("backward.fill", "Previous", tint: .white) { m.media("previous track") }
              icon(
                m.playing ? "pause.circle.fill" : "play.circle.fill", "Play or pause", tint: .white,
                size: 24
              ) { m.media("playpause") }
              icon("forward.fill", "Next", tint: .white) { m.media("next track") }
              if m.player == "Spotify" {
                icon("repeat", "Repeat", tint: m.looping ? mint : nil, size: 12) {
                  m.media("set repeating to (not repeating)")
                }
              }
            }.frame(maxWidth: .infinity)
          }
        }
      }
    }.lineLimit(1).padding(11).frame(
      width: prefs.visible("Calendar") || prefs.visible("Reminders") ? 338 : 564, height: 114,
      alignment: .leading
    )
    .background {
      ZStack {
        LinearGradient(
          colors: [Color(red: 0.19, green: 0.26, blue: 0.35), Color(white: 0.09)],
          startPoint: .topLeading, endPoint: .bottomTrailing)
        if let url = m.cover {
          AsyncImage(url: url) { image in
            image.resizable().scaledToFill().blur(radius: 25).opacity(0.48)
          } placeholder: {
            Color.clear
          }
          .frame(
            width: prefs.visible("Calendar") || prefs.visible("Reminders") ? 338 : 564, height: 114
          ).clipped()
        }
        Color.black.opacity(0.32)
      }.clipShape(.rect(cornerRadius: 13))
    }.overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.11)))
  }
  func section(_ title: String, _ symbol: String, _ page: Int) -> some View {
    Button {
      m.page = page
    } label: {
      HStack(spacing: 5) {
        Image(systemName: symbol)
        Text(title)
        Image(systemName: "chevron.right").font(.system(size: 8))
      }.font(.system(size: 10, weight: .semibold))
    }
  }
  func event(_ i: Int, item: (String, String), detail: Bool) -> some View {
    HStack(spacing: 5) {
      Capsule().fill(i.isMultiple(of: 2) ? lilac : mint).frame(width: 3, height: 11)
      Text(item.1).lineLimit(detail ? nil : 1).fixedSize(horizontal: false, vertical: detail)
        .frame(maxWidth: .infinity, alignment: .leading).help(item.1)
      Text(item.0).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        .minimumScaleFactor(0.7).frame(width: 59, alignment: .trailing)
    }.font(.system(size: detail ? 12 : 10.5))
  }
  @ViewBuilder func rows(_ tasks: Bool, detail: Bool) -> some View {
    let reminders = m.reminders
    let events = m.events
    let count = tasks ? reminders.count : events.count
    let status = tasks ? m.reminderStatus : m.eventStatus
    let message = tasks ? m.reminderMessage : m.eventMessage
    if status != .fullAccess {
      let name = tasks ? "Reminders" : "Calendar"
      Button(
        status == .denied || status == .restricted ? name + " access · Settings" : "Connect " + name
      ) { m.connect(tasks) }.foregroundStyle(tasks ? lilac : mint)
    } else if !message.isEmpty {
      Button(message) { m.retry() }.foregroundStyle(.secondary)
    } else if count == 0 {
      Text(tasks ? "No open reminders" : "No events today").foregroundStyle(.secondary)
    } else {
      ForEach(0..<(detail ? count : min(count, 2)), id: \.self) { i in
        if tasks {
          HStack(spacing: 5) {
            Image(systemName: "circle").foregroundStyle(.secondary)
            Text(reminders[i]).lineLimit(detail ? nil : 1).fixedSize(
              horizontal: false, vertical: detail
            ).help(reminders[i])
          }
        } else {
          event(i, item: events[i], detail: detail)
        }
      }
    }
  }
  var today: some View {
    VStack(alignment: .leading, spacing: 4) {
      if prefs.visible("Calendar") {
        section("Today", "calendar", 1)
        rows(false, detail: false)
      }
      if prefs.visible("Reminders") {
        section("Reminders", "checklist", 2).padding(.top, 4)
        rows(true, detail: false)
      }
    }.font(.system(size: 10.5)).lineLimit(1).frame(width: 210, height: 114, alignment: .topLeading)
      .clipped()
  }
  func tab(_ id: Int, _ symbol: String, _ title: String) -> some View {
    icon(symbol, title, on: m.page == id) { m.page = id }
  }
  var heading: (symbol: String, title: String, subtitle: String) {
    let hour = Calendar.current.component(.hour, from: m.now)
    let date = m.now.formatted(.dateTime.weekday(.wide).month(.wide).day())
    switch m.page {
    case 12: return ("battery.75", "Battery", "Mac and connected devices")
    case 11...15: return ("square.stack.3d.up", destinations[m.page]!, "SuperNotch tools")
    case 1: return ("calendar", "Today’s schedule", date)
    case 2: return ("checklist", "Open reminders", date)
    case 3:
      return ("timer", "Focus timer", m.focus.end == nil ? "Ready when you are" : "In progress")
    case 7: return ("gearshape", "Settings", "Click to show or hide, drag to rearrange")
    case 9: return ("play.rectangle.fill", "YouTube", m.channel?.title ?? "Creator analytics")
    case 10: return ("gauge.with.dots.needle.50percent", "AI usage", "Percent of limits used")
    default:
      return (
        hour < 6 || hour >= 18 ? "moon.stars.fill" : "sun.max.fill",
        "Good " + (hour < 12 ? "morning" : hour < 18 ? "afternoon" : "evening"), date
      )
    }
  }
  @ViewBuilder var controls: some View {
    if let service = Service(rawValue: m.page) {
      activityHeader(service)
    } else {
      switch m.page {
      case 12:
        chip("Bluetooth Settings") {
          NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
        }
        icon("arrow.clockwise", "Refresh battery levels") {
          m.tools.battery()
          m.tools.bluetooth()
        }
      case 7:
        if Updates.available {
          icon("arrow.down.circle", "Check for updates") { Updates.check() }
        }
        ForEach(PanelSize.allCases, id: \.self) { size in
          chip(size.rawValue, on: prefs.size == size) { prefs.size = size }
            .help("\(Int(size.width)) × \(Int(size.height(m.height))) pt")
        }
      case 9: creatorControls
      case 10:
        refreshButton(
          busy: m.refreshingClaude || m.pending.contains(4) || m.pending.contains(5))
      case 0...2:
        if m.page == 0 && !m.player.isEmpty {
          Menu {
            ForEach(Model.players, id: \.self) { name in
              Button((name == m.player ? "✓ " : "") + name) { m.select(name) }
            }
            Divider()
            Button("Disconnect") { m.select("") }
          } label: {
            Image(systemName: "music.note").font(.system(size: 13, weight: .medium))
              .frame(width: 28, height: 28).contentShape(Rectangle())
          }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(Soft()).fixedSize()
            .help("Player · " + m.player).accessibilityLabel("Choose player")
        }
        if prefs.visible("Claude") || prefs.visible("ChatGPT") {
          icon("gauge.with.dots.needle.50percent", "AI usage") { m.page = 10 }
        }
        icon("arrow.clockwise", "Reload Calendar and Reminders") { m.retry() }
      default: EmptyView()
      }
    }
  }
  var header: some View {
    HStack(spacing: 9) {
      let service = Service(rawValue: m.page)
      let text = heading
      Group {
        if let service { logo(service, 19) } else { Image(systemName: text.symbol) }
      }.font(.system(size: 17)).frame(width: 28)
      VStack(alignment: .leading, spacing: 1) {
        Text(service.map { ["Claude Code", "Codex", "GitHub"][$0.rawValue - 4] } ?? text.title)
          .font(.system(size: 14, weight: .semibold))
        Text(service.map { $0 == .github ? githubSubtitle : usageSubtitle($0) } ?? text.subtitle)
          .font(.system(size: 11)).foregroundStyle(.secondary)
      }.lineLimit(1)
      Spacer(minLength: 12)
      // Controls keep their natural size; the title truncates first.
      HStack(spacing: 4) { controls }.fixedSize()
    }
  }
  func usageSubtitle(_ s: Service) -> String {
    let path = m.root(s.rawValue)
    let name =
      path == m.profiles(s.rawValue)[0] ? "" : URL(fileURLWithPath: path).lastPathComponent + " · "
    return name + usageStatus(s)
  }
  var focusView: some View {
    HStack {
      VStack(alignment: .leading, spacing: 6) {
        Text(m.focus.remaining == 0 ? "Done" : m.focus.label)
          .font(.system(size: 42, weight: .semibold, design: .rounded)).monospacedDigit()
        bar(1 - Double(m.focus.remaining) / Double(m.focus.duration), mint).frame(width: 190)
      }
      Spacer()
      VStack(alignment: .trailing, spacing: 10) {
        HStack(spacing: 6) {
          ForEach([5, 25, 50], id: \.self) { n in
            chip("\(n) min", on: m.focus.duration == n * 60) { m.focus.reset(n) }
          }
        }
        HStack(spacing: 6) {
          chip("Reset") { m.focus.reset(m.focus.duration / 60) }
          chip(m.focus.end == nil ? "Start" : "Pause") { m.focus.toggle(Date()) }
        }
      }
    }.padding(.horizontal, 18).frame(width: 564, height: 108).card()
  }
  var content: some View {
    VStack(spacing: 0) {
      header.frame(height: 46)
      Group {
        if let service = Service(rawValue: m.page) {
          if service == .github { githubView } else { quotaView(service).id(service.rawValue) }
        } else {
          switch m.page {
          case 1, 2:
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 9) { rows(m.page == 2, detail: true) }
                .padding(.trailing, 12)
            }.id(m.page).padding(.vertical, 4)
          case 3: focusView
          case 7: settings
          case 9: creatorView
          case 10: combinedUsage
          case 12: BatteryPage(t: m.tools)
          case 11, 13...15: ToolPage(m: m, t: m.tools)
          default:
            HStack(spacing: 16) {
              music
              if prefs.visible("Calendar") || prefs.visible("Reminders") { today }
            }
          }
        }
      }.frame(width: 564, height: 114).clipped()
      HStack(spacing: 2) {
        tab(0, "square.grid.2x2.fill", "Dashboard")
        let shortcuts = prefs.order.filter(prefs.visible)
        HStack(spacing: 2) {
          ForEach(shortcuts, id: \.self) { key in
            tool(key).modifier(movable(key, in: shortcuts, row: "bar", slot: 30))
          }
        }.coordinateSpace(name: "bar")
        starButton
        Spacer(minLength: 4)
        if prefs.visible("Focus") {
          Button {
            m.focus.toggle(Date())
          } label: {
            HStack(spacing: 5) {
              Image(systemName: m.focus.end == nil ? "play.fill" : "pause.fill")
                .font(.system(size: 9)).foregroundStyle(mint)
              Text(m.focus.remaining == 0 ? "Done" : m.focus.label)
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
            }.padding(.horizontal, 10).frame(height: 26)
          }.buttonStyle(Soft(filled: true, radius: 13)).help("Start or pause focus")
            .accessibilityLabel("Focus timer " + m.focus.label)
        }
        tab(7, "gearshape", "Settings")
        icon("power", "Quit SuperNotch") { NSApp.terminate(nil) }
      }.frame(height: 44)
    }.frame(width: 564)
  }
  func appLogo(_ size: CGFloat) -> some View {
    Image(nsImage: NSImage(named: "AppIcon") ?? NSImage()).resizable().frame(width: size, height: size)
      .accessibilityHidden(true)
  }
  // Lines the top strip up with the content below it.
  var inset: CGFloat { (prefs.size.width - 564 * prefs.size.scale) / 2 }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        if m.expanded {
          HStack(spacing: 7) {
            appLogo(24)
            Text("SuperNotch").font(.system(size: 13, weight: .bold).width(.expanded)).fixedSize()
          }.frame(maxWidth: .infinity, alignment: .leading).transition(.closing)
        } else {
          if m.songUntil > m.now && prefs.visible("Song alerts") {
            HStack(spacing: 4) {
              artwork(22)
              Text(m.track).font(.caption).lineLimit(1)
            }.frame(maxWidth: .infinity)
          } else if m.showsArt {
            artwork(24).frame(maxWidth: .infinity)
          } else if m.playing {
            Image(systemName: "waveform").foregroundStyle(lilac).frame(maxWidth: .infinity)
          } else {
            appLogo(24).frame(maxWidth: .infinity)
          }
        }
        Color.clear.frame(width: m.gap)
        HStack(spacing: 8) {
          if m.expanded {
            Text(m.now, style: .time).transition(.closing)
            icon(
              m.pinned ? "pin.fill" : "pin", m.pinned ? "Unpin dashboard" : "Pin dashboard",
              tint: m.pinned ? mint : nil, size: 11
            ) { m.pinned.toggle() }.transition(.closing)
          } else if m.focus.end != nil && prefs.visible("Focus") {
            Text(m.focus.label).foregroundStyle(mint)
          }
        }.font(.caption.bold().monospacedDigit()).frame(
          maxWidth: .infinity, alignment: m.expanded ? .trailing : .center)
      }.padding(.leading, m.expanded ? inset + 6 : 10).padding(.trailing, m.expanded ? inset : 10)
        .frame(height: m.height)
      if m.expanded {
        content.frame(width: 564, height: 204)
          .scaleEffect(prefs.size.scale)
          .frame(width: 564 * prefs.size.scale, height: prefs.size.height(m.height) - m.height)
          .transition(.closing)
      }
    }.buttonStyle(.plain).preferredColorScheme(.dark)
      // Hover alone does not make the panel key. Keep the slider active.
      .environment(\.controlActiveState, .key).foregroundStyle(.white)
      .frame(
        width: m.expanded
          ? prefs.size.width
          : m.gap + prefs.size.wings
            + (m.songUntil > m.now && prefs.visible("Song alerts") ? 140 : 0),
        height: m.expanded ? prefs.size.height(m.height) : m.height,
        alignment: .top
      )
      .background(.black, in: Shell()).clipShape(Shell())
      .animation(.spring(duration: 0.26, bounce: 0.08), value: m.expanded)
      .frame(width: prefs.size.width, height: prefs.size.height(m.height), alignment: .top)
  }
}
func notchLevel(raised: Bool, trackingMenu: Bool) -> NSWindow.Level {
  guard raised && !trackingMenu else { return .statusBar }
  return NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
}
// The program behind the quit request being handled, or nil when the app quits itself.
func quitSender() -> String? {
  guard let event = NSAppleEventManager.shared().currentAppleEvent,
    event.eventID == AEEventID(kAEQuitApplication),
    let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
  else { return nil }
  var path = [CChar](repeating: 0, count: 4096)
  return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
}
// After Siri looks at a running app, linkd quits it as if Siri had opened it. Every other quit is real.
func quitReply(to sender: String?) -> NSApplication.TerminateReply {
  sender == "/usr/libexec/linkd" ? .terminateCancel : .terminateNow
}
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    quitReply(to: quitSender())
  }
  let m = Model()
  var panel: NotchPanel!
  let hotKeys = HotKeys()
  var pulse: Timer?
  var hoverTimer: Timer?
  var asleep = false
  var keyboardOpen = false
  var suppressHover = false
  func closeKeyboard() {
    keyboardOpen = false
    panel.makeFirstResponder(nil)
    panel.resignKey()
    suppressHover = true
    last = .distantPast
    hover()
  }
  func setupTools() {
    let tools = m.tools
    tools.resetClips()
    tools.front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] notification in
      guard let self,
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
          as? NSRunningApplication, let id = app.bundleIdentifier,
        id != Bundle.main.bundleIdentifier, app.activationPolicy == .regular
      else { return }
      tools.front = id
      if let page = tools.contexts[id], destinations[page] != nil { self.m.page = page }
    }
    for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        guard let self else { return }
        self.asleep = name == NSWorkspace.screensDidSleepNotification
        if self.asleep {
          self.hoverTimer?.invalidate()
          self.pulse?.fireDate = .distantFuture
          tools.timer?.fireDate = .distantFuture
        } else {
          self.scheduleHover()
          self.pulse?.fireDate = Date()
          tools.timer?.fireDate = Date()
          self.m.now = Date()
          self.hover()
          self.m.media()
        }
      }
    }
    hotKeys.action = { [weak self] _ in
      guard let self else { return }
      if keyboardOpen {
        closeKeyboard()
        return
      }
      suppressHover = false
      keyboardOpen = true
      hover()
      panel.makeKeyAndOrderFront(nil)
    }
    tools.hotkey = hotKeys.bind(1, kVK_ANSI_N, controlKey | optionKey)
    panel.navigate = { [weak self] code in
      guard let self else { return false }
      if code == 53 {
        closeKeyboard()
        return true
      }
      guard code == 123 || code == 124 else { return false }
      let pages = destinations.keys.sorted()
      let index = pages.firstIndex(of: m.page) ?? 0
      m.page = pages[(index + pages.count + (code == 123 ? -1 : 1)) % pages.count]
      return true
    }
  }
  private var sizeSubscription: AnyCancellable?
  private var levelSubscription: AnyCancellable?
  private var menuDepth = 0
  private func updateLevel(_ raised: Bool) {
    panel.level = notchLevel(raised: raised, trackingMenu: menuDepth > 0)
    if menuDepth == 0 && panel.isVisible { panel.orderFrontRegardless() }
  }
  @objc private func menuChanged(_ note: Notification) {
    menuDepth = max(0, menuDepth + (note.name == NSMenu.didBeginTrackingNotification ? 1 : -1))
    updateLevel(m.prefs.stayOnTop)
  }
  var last = Date.distantPast
  var ticks = 0
  func applicationDidFinishLaunching(_ notification: Notification) {
    // Show the panel for a moment the first time, since there is no window or Dock icon to find.
    if !UserDefaults.standard.bool(forKey: "welcomed") {
      UserDefaults.standard.set(true, forKey: "welcomed")
      last = Date().addingTimeInterval(8)
    }
    Updates.start()
    panel = NotchPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    levelSubscription = m.prefs.$stayOnTop.sink { [weak self] raised in self?.updateLevel(raised) }
    for name in [NSMenu.didBeginTrackingNotification, NSMenu.didEndTrackingNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(menuChanged(_:)), name: name, object: nil)
    }
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.contentView = NSHostingView(rootView: Dashboard(m: m, prefs: m.prefs))
    position()
    sizeSubscription = m.prefs.$size.dropFirst().receive(on: DispatchQueue.main).sink {
      [weak self] _ in
      self?.position()
    }
    NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main)
    { [weak self] _ in
      guard let self else { return }
      self.m.lastAgenda = .distantPast
      if self.m.expanded { self.m.scheduleRefresh() }
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(position),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    setupTools()
    scheduleHover()
    pulse = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
      guard !self.asleep else { return }
      if self.m.expanded {
        let tools = self.m.tools
        if self.m.page == 11 && self.ticks % 3 == 0 { tools.refreshJobs() }
        if self.m.page == 12 && self.ticks % 30 == 0 { tools.battery() }
        if self.m.page == 13 && self.ticks % 60 == 0
          && tools.repo == tools.defaults.string(forKey: "workflowRepo")
        {
          tools.workflows(self.m)
        }
      }
      if self.m.expanded || self.m.songUntil >= self.m.now || self.ticks % 30 == 0 {
        self.m.now = Date()
      }
      if self.m.prefs.measure { self.m.prefs.tick() }
      if self.m.focus.end != nil && self.m.focus.tick(Date()) { NSSound(named: "Glass")?.play() }
      self.ticks += 1
      if self.m.expanded && self.ticks % (self.m.page == 6 ? 120 : 30) == 0 {
        self.m.reloadActivity()
      }
      let saving = ProcessInfo.processInfo.isLowPowerModeEnabled
      let cadence =
        self.m.expanded && self.m.page == 0
        ? (saving ? 2 : 1) : (saving ? 24 : (self.m.playing ? 6 : 12))
      // Reading the system player starts a short process, so check half as often and count between.
      let system = self.m.player == Model.anyApp
      if system && self.m.expanded && self.m.playing && self.m.position < self.m.length {
        self.m.position += 1
      }
      if (self.m.expanded || self.m.prefs.visible("Song alerts") || self.m.playing)
        && !self.m.player.isEmpty && self.ticks % (system ? cadence * 2 : cadence) == 0
      {
        self.m.media()
      }
      if self.m.expanded && self.m.page < 3 && self.ticks % 60 == 0 { self.m.agenda() }
    }
    pulse?.tolerance = 0.15
    m.media()
  }
  func applicationWillTerminate(_ notification: Notification) { m.prefs.save() }
  @objc func position() {
    guard
      let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
        ?? NSScreen.screens.first
    else { return }
    if let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
      as? NSNumber
    {
      m.prefs.selectDisplay(screenNumber.uint32Value)
    }
    m.height = max(32, screen.safeAreaInsets.top)
    if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
      m.gap = max(160, r.minX - l.maxX + 4)
    } else {
      m.gap = 60
    }
    let h = m.prefs.size.height(m.height)
    let w = m.prefs.size.width
    panel.setFrame(
      NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h),
      display: true)
    panel.ignoresMouseEvents = true
    panel.orderFrontRegardless()
  }
  func scheduleHover() {
    guard !asleep else { return }
    hoverTimer?.invalidate()
    let delay = m.expanded ? 0.14 : (ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.40 : 0.22)
    hoverTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
      self?.hover()
      self?.scheduleHover()
    }
    hoverTimer?.tolerance = delay * 0.15
  }
  func hover() {
    guard !asleep else { return }
    let f = panel.frame
    let point = NSEvent.mouseLocation
    let compactWidth =
      m.gap + m.prefs.size.wings - 20
      + (m.songUntil > m.now && m.prefs.visible("Song alerts") ? 140 : 0)
    let hit =
      m.expanded
      ? f
      : NSRect(
        x: f.midX - compactWidth / 2, y: f.maxY - m.height, width: compactWidth, height: m.height)
    if !hit.contains(point) { suppressHover = false }
    let inside = !suppressHover && hit.contains(point)
    if inside { last = Date() }
    // Keep the panel open and listening while a shortcut is being moved, even outside its edge.
    let dragging = m.dragged != nil && NSEvent.pressedMouseButtons != 0
    let show =
      keyboardOpen || dragging || inside || (menuDepth > 0 && m.expanded) || m.pinned
      || Date().timeIntervalSince(last) < 0.35
    if show != m.expanded {
      m.expanded = show
      if !show {
        m.dragged = nil
        panel.makeFirstResponder(nil)
        panel.resignKey()
      }
      if show {
        m.now = Date()
        if Date().timeIntervalSince(m.lastAgenda) > 20 { m.agenda() }
        m.media()
      }
    }
    panel.ignoresMouseEvents = !dragging && (!show || !f.contains(point))
  }
}
if CommandLine.arguments.contains("--check-usage") {
  if let error = refreshClaudeUsage(NSHomeDirectory() + "/.claude") {
    print("Claude refresh failed:", error)
  }
  for claude in [true, false] {
    let q = Quotas.read(claude: claude)
    print(claude ? "Claude" : "Codex", q.session?.value ?? "—", q.week?.value ?? "—")
  }
  exit(0)
}
if CommandLine.arguments.contains("--test") {
  setbuf(stdout, nil)
  testUsage()
  testTools()
  testFeatures()
  testNowPlaying()
  try testProfiles()
  testContributions()
  testGitHub()
  precondition(PanelSize.compact.height(40) == 217)
  precondition(PanelSize.classic.width == 624 && PanelSize.classic.height(40) == 244)
  for size in PanelSize.allCases {
    precondition(size.width - 20 >= 564 * size.scale)
    precondition(size.height(40) - 40 >= 204 * size.scale)
  }
  print("Panel sizing checks passed")
  var t = Focus()
  let now = Date()
  precondition(t.label == "25:00")
  t.toggle(now)
  t.toggle(now + 30)
  precondition(t.label == "24:30")
  t.toggle(now + 100)
  precondition(t.tick(now + 1570))
  precondition(!t.tick(now + 1571))
  t.reset(5)
  precondition(t.label == "05:00")
  let slots = [(-90, -60), (60, 80), (-30, -10), (-5, 10)]
  let ordered = slots.sorted { a, b in
    agendaOrder(now + Double(a.0), now + Double(a.1), now + Double(b.0), now + Double(b.1), now)
  }
  precondition(ordered.map { $0.0 } == [-5, 60, -30, -90])
  for service in Service.allCases {
    precondition(service.image != nil)
    precondition(service.links.count == 3)
  }
  let raised = notchLevel(raised: true, trackingMenu: false)
  precondition(raised.rawValue > NSWindow.Level.popUpMenu.rawValue)
  precondition(raised.rawValue < NSWindow.Level.screenSaver.rawValue)
  precondition(notchLevel(raised: false, trackingMenu: false) == .statusBar)
  precondition(notchLevel(raised: true, trackingMenu: true) == .statusBar)
  precondition(NSImage(named: "AppIcon") != nil)
  precondition(quitReply(to: "/usr/libexec/linkd") == .terminateCancel)
  precondition(quitReply(to: nil) == .terminateNow)
  precondition(quitReply(to: "/System/Library/CoreServices/loginwindow.app") == .terminateNow)
  print("Focus, agenda, logo, shortcut and panel level checks passed")
  exit(0)
}
let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.run()
