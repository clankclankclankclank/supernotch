import Security
import SwiftUI

// Either the account connected in SuperNotch or, if the user picks it, the gh command-line tool.
enum GitHubSource: String { case none, app, gh }
enum GitHubLink: Equatable {
  case idle, starting
  case code(String)
  case failed(String)
}

enum GitHubApp {
  // Public identifiers, not secrets. The device sign-in flow needs no client secret.
  static func info(_ key: String) -> String? {
    (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
  }
  static var clientID: String? { info("GitHubClientID") }
  // Private repositories appear only where the user installs the GitHub App.
  static var installURL: URL? {
    info("GitHubAppSlug").flatMap { URL(string: "https://github.com/apps/\($0)/installations/new") }
  }
  static let codePage = URL(string: "https://github.com/login/device")!
}

// Ephemeral, so tokens and replies are never cached on disk. Tests swap in a stub.
var githubNet = URLSession(configuration: .ephemeral)

// Blocks, so call it from a background queue. Nil means GitHub could not be reached.
func githubSend(_ request: URLRequest) -> (data: Data, status: Int)? {
  var request = request
  request.timeoutInterval = 15
  let done = DispatchSemaphore(value: 0)
  var reply: (Data, Int)?
  githubNet.dataTask(with: request) { data, response, _ in
    if let data, let http = response as? HTTPURLResponse { reply = (data, http.statusCode) }
    done.signal()
  }.resume()
  done.wait()
  return reply
}
func githubForm(_ path: String, _ fields: [String: String]) -> URLRequest {
  var request = URLRequest(url: URL(string: "https://github.com/login/" + path)!)
  request.httpMethod = "POST"
  request.setValue("application/json", forHTTPHeaderField: "Accept")
  var form = URLComponents()
  form.queryItems = fields.map { URLQueryItem(name: $0, value: $1) }
  request.httpBody = form.percentEncodedQuery.map { Data($0.utf8) }
  return request
}

struct DeviceCode: Decodable {
  let device_code: String
  let user_code: String
  let expires_in: Double
  let interval: Double
  static func request(_ id: String) -> Result<DeviceCode, FetchError> {
    guard let reply = githubSend(githubForm("device/code", ["client_id": id])) else {
      return .failure(.offline)
    }
    return (try? JSONDecoder().decode(DeviceCode.self, from: reply.data)).map { .success($0) }
      ?? .failure(.signedOut)
  }
}
struct GitHubToken: Codable, Equatable {
  var access: String
  var refresh: String?
  var expires: Date?
}
enum TokenReply: Equatable {
  case pending(Double)
  case token(GitHubToken)
  case refused(String)
  private struct Wire: Decodable {
    let access_token: String?
    let refresh_token: String?
    let expires_in: Double?
    let error: String?
    let interval: Double?
  }
  // Nil when the reply is not from the sign-in service, such as a captive portal page.
  static func parse(_ data: Data, interval: Double, now: Date) -> TokenReply? {
    guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return nil }
    if let access = wire.access_token, !access.isEmpty {
      return .token(
        GitHubToken(
          access: access, refresh: wire.refresh_token,
          expires: wire.expires_in.map { now.addingTimeInterval($0) }))
    }
    switch wire.error {
    case "authorization_pending": return .pending(interval)
    case "slow_down": return .pending(max(wire.interval ?? 0, interval + 5))
    case "expired_token": return .refused("That code expired. Try again.")
    case "access_denied": return .refused("Sign-in was cancelled on GitHub.")
    case nil: return nil
    default: return .refused("GitHub refused the sign-in. Try again.")
    }
  }
}

final class GitHubSession {
  static let shared = GitHubSession()
  private let testStorage: NSMutableDictionary?
  private let service: String
  private let defaults: UserDefaults
  // Serial, because a refresh token works only once.
  private let queue = DispatchQueue(label: "github.session")
  private var token: GitHubToken?
  private var loaded = false
  init(
    service: String = "SuperNotch GitHub", defaults: UserDefaults = .standard,
    testStorage: NSMutableDictionary? = nil
  ) {
    self.testStorage = testStorage
    self.service = service
    self.defaults = defaults
  }
  // Without a Developer ID, macOS ties each Keychain item to one exact build. After an update the
  // old item is unreadable, so fail quietly instead of asking for the login password, and save
  // under a fresh name next time.
  private var item: [CFString: Any] {
    SecKeychainSetUserInteractionAllowed(false)
    return [
      kSecClass: kSecClassGenericPassword, kSecAttrService: service,
      kSecAttrAccount: defaults.string(forKey: "githubItem") ?? "",
    ]
  }
  private func forget() {
    // An older build's item cannot be deleted here, but it can be emptied.
    if let testStorage {
      testStorage.removeObject(forKey: service)
    } else if SecItemDelete(item as CFDictionary) != errSecSuccess {
      SecItemUpdate(item as CFDictionary, [kSecValueData: Data()] as CFDictionary)
    }
    defaults.removeObject(forKey: "githubItem")
    token = nil
    loaded = true
  }
  private func store(_ new: GitHubToken) {
    forget()
    token = new
    defaults.set(UUID().uuidString, forKey: "githubItem")
    guard let data = try? JSONEncoder().encode(new) else { return }
    if let testStorage {
      testStorage[service] = data
      return
    }
    let status = SecItemAdd(item.merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
    if status != errSecSuccess { NSLog("SuperNotch could not save the GitHub sign-in: %d", status) }
  }
  func save(_ new: GitHubToken) { queue.sync { store(new) } }
  func clear() { queue.sync { forget() } }
  func access(_ id: String?, now: Date = Date()) -> Result<String, FetchError> {
    queue.sync {
      if !loaded {
        loaded = true
        var found: CFTypeRef?
        if let testStorage {
          found = testStorage[service] as CFTypeRef?
        } else {
          SecItemCopyMatching(item.merging([kSecReturnData: true]) { $1 } as CFDictionary, &found)
        }
        token = (found as? Data).flatMap { try? JSONDecoder().decode(GitHubToken.self, from: $0) }
      }
      guard let current = token else { return .failure(.signedOut) }
      guard let expires = current.expires, expires < now.addingTimeInterval(120) else {
        return .success(current.access)
      }
      guard let refresh = current.refresh, let id else { return .failure(.signedOut) }
      let request = githubForm(
        "oauth/access_token",
        ["client_id": id, "grant_type": "refresh_token", "refresh_token": refresh])
      guard let reply = githubSend(request),
        let parsed = TokenReply.parse(reply.data, interval: 5, now: now)
      else { return .failure(.offline) }
      guard case .token(let new) = parsed else { return .failure(.signedOut) }
      store(new)
      return .success(new.access)
    }
  }
}

enum GitHubQuery {
  case runs(String)
  case graphQL(String)
  case search(String)
  var toolArguments: [String] {
    switch self {
    case .runs(let repo): ["repos/\(repo)/actions/runs?per_page=10"]
    case .graphQL(let query): ["graphql", "-f", "query=" + query]
    case .search(let query):
      [
        "--method", "GET", "search/issues", "-f", "q=" + query, "-f", "sort=updated", "-f",
        "per_page=10",
      ]
    }
  }
  var request: URLRequest {
    var request: URLRequest
    switch self {
    case .runs(let repo):
      request = URLRequest(
        url: URL(string: "https://api.github.com/repos/\(repo)/actions/runs?per_page=10")!)
    case .graphQL(let query):
      request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
      request.httpMethod = "POST"
      request.httpBody = try? JSONEncoder().encode(["query": query])
    case .search(let query):
      var url = URLComponents(string: "https://api.github.com/search/issues")!
      url.queryItems = [
        URLQueryItem(name: "q", value: query), URLQueryItem(name: "sort", value: "updated"),
        URLQueryItem(name: "per_page", value: "10"),
      ]
      request = URLRequest(url: url.url!)
    }
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("SuperNotch", forHTTPHeaderField: "User-Agent")
    return request
  }
  func run<T: Decodable>(
    _ source: GitHubSource, session: GitHubSession = .shared, id: String? = GitHubApp.clientID
  ) -> Result<T, FetchError> {
    let reply: Result<Data, FetchError>
    switch source {
    case .none: return .failure(.signedOut)
    case .gh:
      reply = runTool(
        "gh", ["api", "--hostname", "github.com"] + toolArguments,
        environment: ["GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"], timeout: 12)
    case .app:
      reply = session.access(id).flatMap { token in
        var request = self.request
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        guard let answer = githubSend(request) else { return .failure(.offline) }
        if answer.status == 401 { return .failure(.signedOut) }
        return answer.status == 200 ? .success(answer.data) : .failure(.offline)
      }
    }
    return reply.flatMap { data in
      (try? JSONDecoder().decode(T.self, from: data)).map { .success($0) } ?? .failure(.offline)
    }
  }
}

extension Model {
  func connectGitHub() {
    guard let id = GitHubApp.clientID else { return }
    let attempt = UUID()
    githubAttempt = attempt
    githubLink = .starting
    DispatchQueue.global(qos: .userInitiated).async {
      let result = DeviceCode.request(id)
      DispatchQueue.main.async {
        guard self.githubAttempt == attempt else { return }
        switch result {
        case .success(let code):
          self.githubLink = .code(code.user_code)
          self.awaitGitHub(
            id, code, interval: max(1, code.interval), attempt,
            until: Date().addingTimeInterval(code.expires_in))
        case .failure(let error):
          self.githubLink = .failed(
            error == .offline
              ? "Couldn’t reach GitHub. Check your connection."
              : "GitHub refused the sign-in request.")
        }
      }
    }
  }
  private func awaitGitHub(
    _ id: String, _ code: DeviceCode, interval: Double, _ attempt: UUID, until: Date
  ) {
    DispatchQueue.main.asyncAfter(deadline: .now() + interval) {
      guard self.githubAttempt == attempt else { return }
      guard Date() < until else {
        self.githubLink = .failed("That code expired. Try again.")
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let reply = githubSend(
          githubForm(
            "oauth/access_token",
            [
              "client_id": id, "device_code": code.device_code,
              "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ]))
        let parsed = reply.flatMap { TokenReply.parse($0.data, interval: interval, now: Date()) }
        DispatchQueue.main.async {
          guard self.githubAttempt == attempt else { return }
          switch parsed {
          case .token(let token)?:
            self.githubSession.save(token)
            self.useGitHub(.app)
          case .refused(let reason)?: self.githubLink = .failed(reason)
          case .pending(let next)?:
            self.awaitGitHub(id, code, interval: next, attempt, until: until)
          case nil: self.awaitGitHub(id, code, interval: interval, attempt, until: until)
          }
        }
      }
    }
  }
  // A new attempt ID also drops replies that belong to the previous account.
  func useGitHub(_ source: GitHubSource, message: GitHubLink = .idle) {
    githubAttempt = UUID()
    githubLink = message
    githubSource = source
    contributions = nil
    inboxes = [:]
    checked = [:]
    pending = pending.filter { $0 < 10 }
    if source != .none { reloadActivity(for: 6) }
  }
  func disconnectGitHub() {
    if githubSource == .app { githubSession.clear() }
    useGitHub(.none)
  }
  func copyGitHubCode(_ code: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(code, forType: .string)
    NSWorkspace.shared.open(GitHubApp.codePage)
  }
}

extension Dashboard {
  @ViewBuilder var githubConnect: some View {
    if case .code(let code) = m.githubLink {
      HStack(spacing: 18) {
        Text(code).font(.system(size: 30, weight: .semibold, design: .monospaced))
          .textSelection(.enabled).accessibilityLabel("Sign-in code " + code)
        VStack(alignment: .leading, spacing: 8) {
          Text("Enter this code on GitHub").font(.system(size: 13, weight: .semibold))
          HStack(spacing: 6) {
            chip("Copy code and open GitHub", on: true) { m.copyGitHubCode(code) }
            chip("Cancel") { m.useGitHub(.none) }
          }
        }
      }
    } else {
      let starting = m.githubLink == .starting
      Text("See your contributions and open work").font(.system(size: 13, weight: .semibold))
      if case .failed(let reason) = m.githubLink {
        Text(reason).foregroundStyle(.orange)
      } else {
        Text(
          GitHubApp.clientID == nil && !toolInstalled("gh")
            ? "GitHub sign-in is not set up in this build."
            : "SuperNotch only reads. It never changes anything on GitHub."
        ).foregroundStyle(.secondary)
      }
      HStack(spacing: 6) {
        if GitHubApp.clientID != nil {
          chip(starting ? "Getting a code…" : "Connect GitHub", on: true) { m.connectGitHub() }
            .disabled(starting)
        }
        if toolInstalled("gh") {
          chip("Use gh sign-in") { m.useGitHub(.gh) }
            .help("Use the account signed in to the gh command-line tool on this Mac")
        }
      }.padding(.top, 6)
    }
  }
  var githubMenu: some View {
    Menu {
      Button("Open GitHub") { Service.github.launch() }
      Button("Notifications") { Service.github.open("/notifications") }
      Divider()
      if m.githubSource == .app, let url = GitHubApp.installURL {
        Button("Add private repositories…") { NSWorkspace.shared.open(url) }
      }
      if m.githubSource == .gh { Text("Signed in through gh") }
      Button("Disconnect") { m.disconnectGitHub() }
    } label: {
      Image(systemName: "ellipsis").frame(width: 28, height: 28).contentShape(Rectangle())
    }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(Soft()).fixedSize()
      .help("Open, notifications and account").accessibilityLabel("GitHub options")
  }
}

// Plays GitHub's side of the sign-in so the checks need no account or network.
private final class GitHubStub: URLProtocol {
  static var replies: [(Int, String)] = []
  static var seen: [URLRequest] = []
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    GitHubStub.seen.append(request)
    guard !GitHubStub.replies.isEmpty else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    let (status, body) = GitHubStub.replies.removeFirst()
    client?.urlProtocol(
      self,
      didReceive: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
func testGitHub() {
  let now = Date()
  func parse(_ json: String) -> TokenReply? {
    TokenReply.parse(Data(json.utf8), interval: 5, now: now)
  }
  precondition(parse(#"{"error":"authorization_pending"}"#) == .pending(5))
  precondition(parse(#"{"error":"slow_down","interval":12}"#) == .pending(12))
  precondition(parse(#"{"error":"slow_down"}"#) == .pending(10))
  for stop in ["access_denied", "expired_token", "bad_refresh_token"] {
    guard case .refused? = parse(#"{"error":"\#(stop)"}"#) else { preconditionFailure(stop) }
  }
  precondition(parse("<html>") == nil && parse("{}") == nil)

  let live = githubNet
  let suite = "supernotch-test-" + UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  let config = URLSessionConfiguration.ephemeral
  config.protocolClasses = [GitHubStub.self]
  githubNet = URLSession(configuration: config)
  let storage = CommandLine.arguments.contains("--memory-test") ? NSMutableDictionary() : nil
  func session() -> GitHubSession {
    GitHubSession(service: suite, defaults: defaults, testStorage: storage)
  }
  defer {
    session().clear()
    defaults.removePersistentDomain(forName: suite)
    githubNet = live
  }
  func search(_ s: GitHubSession) -> Result<Inbox, FetchError> {
    GitHubQuery.search("is:open is:pr author:@me").run(.app, session: s, id: "id")
  }
  func failure(_ r: Result<Inbox, FetchError>) -> FetchError? {
    if case .failure(let e) = r { e } else { nil }
  }
  let inbox = #"{"total_count":0,"items":[]}"#
  precondition(failure(search(session())) == .signedOut && GitHubStub.seen.isEmpty)
  session().save(GitHubToken(access: "old", refresh: "r1", expires: now - 5))
  // A new session reads the saved sign-in, renews it once and then uses the new token.
  GitHubStub.replies = [
    (200, #"{"access_token":"new","refresh_token":"r2","expires_in":28800}"#), (200, inbox),
  ]
  precondition(failure(search(session())) == nil)
  precondition(
    GitHubStub.seen.map { $0.url!.path } == ["/login/oauth/access_token", "/search/issues"])
  precondition(GitHubStub.seen[1].value(forHTTPHeaderField: "Authorization") == "Bearer new")
  precondition(GitHubStub.seen[1].url!.query!.contains("author:@me"))
  GitHubStub.replies = [(200, inbox)]
  precondition(failure(search(session())) == nil && GitHubStub.seen.count == 3)
  precondition(failure(search(session())) == .offline)
  GitHubStub.replies = [(401, "{}")]
  precondition(failure(search(session())) == .signedOut)
  // Being offline during a renewal must not sign anyone out.
  session().save(GitHubToken(access: "old", refresh: "r1", expires: now - 5))
  precondition(failure(search(session())) == .offline)
  GitHubStub.replies = [(200, #"{"error":"bad_refresh_token"}"#)]
  precondition(failure(search(session())) == .signedOut)
  session().clear()
  precondition(failure(search(session())) == .signedOut)
  print(
    "GitHub sign-in, renewal and offline checks passed using",
    storage == nil ? "Keychain" : "memory")
}
