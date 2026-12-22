import AppKit

// Whatever macOS itself shows as Now Playing: a browser video, Spotify, Podcasts and so on.
// macOS 15.4 stopped answering ordinary apps, but still answers Apple's own osascript, so the
// reading goes through that. Playback commands still work from here. Neither asks for permission.
// shortcut: private MediaRemote interface, replace if Apple ships a public one or closes this.
struct NowPlaying: Decodable {
  let title: String
  let artist: String?
  let app: String?
  let playing: Bool
  let elapsed: Double?
  let duration: Double?
  let stamp: Double?
  let artID: String
  func position(_ now: Date) -> Double {
    let moved = playing ? stamp.map { max(0, now.timeIntervalSince1970 - $0) } ?? 0 : 0
    return min(length, (elapsed ?? 0) + moved)
  }
  // Live streams report no usable duration.
  var length: Double { duration.map { $0.isFinite && $0 > 0 ? $0 : 0 } ?? 0 }
  private static func run(_ request: String) -> Result<Data, FetchError> {
    runTool("osascript", ["-l", "JavaScript", "-e", script, request], environment: [:], timeout: 5)
  }
  // A separate process, so a failure here can never take the title and controls with it.
  static func artwork() -> Data? {
    guard case .success(let text) = run("art") else { return nil }
    return Data(base64Encoded: text, options: .ignoreUnknownCharacters)
  }
  static func read() -> Result<NowPlaying?, FetchError> {
    run("info")
      .flatMap { data in
        if data.starts(with: Data("null".utf8)) { return .success(nil) }
        return (try? JSONDecoder().decode(NowPlaying.self, from: data)).map { .success($0) }
          ?? .failure(.offline)
      }
  }
  private static let script = """
    function artwork(request) {
      let art = null, done = false
      // JavaScript cannot make a typed callback for a private method. A comparator also takes two
      // objects, so let Foundation build one and use that.
      const callback = $.NSSortDescriptor.sortDescriptorWithKeyAscendingComparator(
        'x', true, a => { art = a; done = true; return 0 }).valueForKey('comparator')
      request.alloc.initWithPlayerPath(request.localNowPlayingPlayerPath)
        .performSelectorWithObject('requestNowPlayingItemArtworkWithCompletion:', callback)
      const start = $.NSDate.date
      while (!done && start.timeIntervalSinceNow > -2)
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.02))
      if (!art || art.isNil() || art.imageData.isNil()) return ''
      return ObjC.unwrap(art.imageData.base64EncodedStringWithOptions(0))
    }
    function run(argv) {
      ObjC.import('Foundation')
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework').load
      const request = $.NSClassFromString('MRNowPlayingRequest')
      if (argv[0] === 'art') return artwork(request)
      const item = request.localNowPlayingItem
      if (item.isNil()) return 'null'
      const info = item.nowPlayingInfo
      const raw = k => info.valueForKey('kMRMediaRemoteNowPlayingInfo' + k)
      const get = k => { const v = raw(k); return v.isNil() ? null : ObjC.unwrap(v) }
      const title = get('Title')
      if (!title) return 'null'
      const client = request.localNowPlayingPlayerPath.client
      const id = k => client.isNil() || client[k].isNil() ? null : ObjC.unwrap(client[k])
      const stamp = raw('Timestamp')
      return JSON.stringify({
        title: title, artist: get('Artist'),
        app: id('parentApplicationBundleIdentifier') || id('bundleIdentifier'),
        playing: !!request.localIsPlaying, elapsed: get('ElapsedTime'), duration: get('Duration'),
        stamp: stamp.isNil() ? null : stamp.timeIntervalSince1970,
        artID: String(get('ArtworkIdentifier') || title)
      })
    }
    """
}

enum MediaRemote {
  static let commands: [String: Int32] = ["playpause": 2, "next track": 4, "previous track": 5]
  private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
    let url = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/MediaRemote.framework")
    guard let bundle = CFBundleCreate(nil, url as CFURL),
      let pointer = CFBundleGetFunctionPointerForName(bundle, name as CFString)
    else { return nil }
    return unsafeBitCast(pointer, to: type)
  }
  static func send(_ command: Int32) {
    typealias Send = @convention(c) (Int32, CFDictionary?) -> Bool
    _ = symbol("MRMediaRemoteSendCommand", Send.self)?(command, nil)
  }
  static func seek(_ seconds: Double) {
    typealias Seek = @convention(c) (Double) -> Void
    symbol("MRMediaRemoteSetElapsedTime", Seek.self)?(seconds)
  }
}

extension Model {
  static let anyApp = "Any app"
  static let players = [anyApp, "Spotify", "Music"]
  func seekTo(_ seconds: Double) {
    position = seconds
    if player == Model.anyApp {
      MediaRemote.seek(seconds)
      settle()
    } else {
      media("set player position to \(Int(seconds))")
    }
  }
  // Players take a moment to report the change.
  private func settle() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.media() }
  }
  func systemMedia(_ command: String) {
    if let code = MediaRemote.commands[command] {
      MediaRemote.send(code)
      if code == 2 { playing.toggle() }
      return settle()
    }
    guard !busy else { return }
    busy = true
    queue.async {
      let result = NowPlaying.read()
      DispatchQueue.main.async {
        self.busy = false
        guard self.player == Model.anyApp else { return self.media() }
        guard case .success(let item?) = result else {
          self.clearTrack()
          if case .success = result {
            self.track = "Nothing playing"
            self.artist = "Play something in any app"
          } else {
            self.track = "Now Playing unavailable"
            self.artist = "Choose Spotify or Music from ♪"
          }
          self.playing = false
          return
        }
        if item.artID != self.artID {
          self.cover = nil
          self.coverRatio = 1
          self.artID = item.artID
          self.artTries = 0
        }
        self.source = item.app ?? ""
        self.loadArtwork()
        self.length = item.length
        self.position = item.position(Date())
        let app = item.app.flatMap {
          NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }.map { FileManager.default.displayName(atPath: $0.path) }
        self.announce(
          item.title,
          [item.artist, app].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
          active: item.playing)
      }
    }
  }
  // Browsers can publish the thumbnail after the title, so ask again, but not forever.
  private func loadArtwork() {
    guard cover == nil, artTries < 3 else { return }
    artTries += 1
    let id = artID
    queue.async {
      let data = NowPlaying.artwork()
      DispatchQueue.main.async {
        guard self.artID == id, self.player == Model.anyApp, let data,
          let size = NSImage(data: data)?.size, size.height > 0
        else { return }
        self.coverRatio = min(16 / 9, max(1, size.width / size.height))
        self.cover = URL(string: "data:image;base64," + data.base64EncodedString())
      }
    }
  }
  func announce(_ title: String, _ subtitle: String, active: Bool) {
    if active && !track.isEmpty && title != track && !expanded
      && prefs.visible("Song alerts") && !ProcessInfo.processInfo.isLowPowerModeEnabled
    {
      songUntil = Date().addingTimeInterval(3)
    }
    track = title
    artist = subtitle
    playing = active
  }
}

func testNowPlaying() {
  let json =
    #"{"title":"A \"quoted\" video","artist":null,"app":"com.google.Chrome","playing":true,"elapsed":60,"duration":100,"stamp":1000,"artID":"x"}"#
  let item = try? JSONDecoder().decode(NowPlaying.self, from: Data(json.utf8))
  precondition(item?.position(Date(timeIntervalSince1970: 1010)) == 70)
  precondition(item?.position(Date(timeIntervalSince1970: 9000)) == 100)
  let live = json.replacingOccurrences(of: #""duration":100"#, with: #""duration":null"#)
  let stream = try? JSONDecoder().decode(NowPlaying.self, from: Data(live.utf8))
  precondition(stream?.length == 0 && stream?.position(Date()) == 0)
  let m = Model()
  m.cover = URL(string: "https://example.com/art.png")
  for (source, playing, shown) in [
    ("com.google.Chrome", true, true), ("com.google.Chrome", false, false),
    ("com.spotify.client", false, true),
  ] {
    m.source = source
    m.playing = playing
    precondition(m.showsArt == shown)
  }
  guard case .success = NowPlaying.read() else {
    print("Now Playing is unavailable on this macOS version")
    return
  }
  print("Now Playing checks passed")
}
