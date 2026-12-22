import SwiftUI

// The signed-in account's contribution calendar, the same data GitHub draws on a profile.
struct Contributions: Decodable {
  struct Day: Decodable {
    let date: String
    let weekday: Int
    let contributionCount: Int
    let contributionLevel: String
    var level: Int {
      ["FIRST_QUARTILE", "SECOND_QUARTILE", "THIRD_QUARTILE", "FOURTH_QUARTILE"]
        .firstIndex(of: contributionLevel).map { $0 + 1 } ?? 0
    }
    var month: Int { Int(date.split(separator: "-").dropFirst().first ?? "") ?? 0 }
    var summary: String {
      let count = contributionCount == 0 ? "No" : contributionCount.formatted()
      let day = (try? Date(date + "T12:00:00Z", strategy: .iso8601)).map {
        $0.formatted(
          Date.FormatStyle(timeZone: .gmt).weekday(.abbreviated).month(.abbreviated).day().year())
      }
      return count + (contributionCount == 1 ? " contribution on " : " contributions on ")
        + (day ?? date)
    }
  }
  let login: String
  let total: Int
  let weeks: [[Day]]
  // One label per month, leaving out any that would collide with the next or run off the edge.
  var months: [(column: Int, month: Int)] {
    var starts: [(column: Int, month: Int)] = []
    for (column, week) in weeks.enumerated() {
      if let month = week.first?.month, month != starts.last?.month { starts.append((column, month)) }
    }
    return starts.enumerated().filter { i, start in
      (i + 1 < starts.count ? starts[i + 1].column : weeks.count) - start.column >= 3
    }.map(\.element)
  }
  static let query = GitHubQuery.graphQL(
    """
    {viewer{login contributionsCollection{contributionCalendar{totalContributions \
    weeks{contributionDays{date weekday contributionCount contributionLevel}}}}}}
    """)
  // The shape of GitHub's GraphQL reply.
  private struct Reply: Decodable {
    struct Body: Decodable { let viewer: Viewer }
    struct Viewer: Decodable {
      let login: String
      let contributionsCollection: Collection
    }
    struct Collection: Decodable { let contributionCalendar: Calendar }
    struct Calendar: Decodable {
      let totalContributions: Int
      let weeks: [Week]
    }
    struct Week: Decodable { let contributionDays: [Day] }
    let data: Body
  }
  init(from decoder: Decoder) throws {
    let viewer = try Reply(from: decoder).data.viewer
    let calendar = viewer.contributionsCollection.contributionCalendar
    login = viewer.login
    total = calendar.totalContributions
    weeks = calendar.weeks.map(\.contributionDays)
  }
}

struct Heatmap: View {
  static let cell: CGFloat = 8
  static let step: CGFloat = 10
  static let origin = CGPoint(x: 26, y: 14)
  // GitHub's dark theme, from no contributions to the most.
  static let colors = [0x151B23, 0x033A16, 0x196C2E, 0x2EA043, 0x56D364].map { (hex: Int) -> Color in
    // Spelled out because slower machines give up on inferring this in one expression.
    let red = Double((hex >> 16) & 255)
    let green = Double((hex >> 8) & 255)
    let blue = Double(hex & 255)
    return Color(red: red / 255, green: green / 255, blue: blue / 255)
  }
  let data: Contributions
  // Spelled out for the same reason as in Soft: no @State macro in the Command Line Tools.
  private let hovered = State<CGPoint?>(initialValue: nil)
  init(data: Contributions) { self.data = data }
  static func width(_ weeks: Int) -> CGFloat { origin.x + CGFloat(weeks) * step - (step - cell) }
  static func frame(_ column: Int, _ row: Int) -> CGRect {
    CGRect(
      x: origin.x + CGFloat(column) * step, y: origin.y + CGFloat(row) * step, width: cell,
      height: cell)
  }
  static func day(at point: CGPoint, in data: Contributions) -> Contributions.Day? {
    let column = Int(floor((point.x - origin.x) / step))
    let row = Int(floor((point.y - origin.y) / step))
    guard data.weeks.indices.contains(column) else { return nil }
    return data.weeks[column].first { $0.weekday == row }
  }
  var body: some View {
    let current = hovered.wrappedValue.flatMap { Heatmap.day(at: $0, in: data) }
    VStack(alignment: .leading, spacing: 8) {
      Canvas { context, _ in
        func text(_ value: String, _ x: CGFloat, _ y: CGFloat) {
          context.draw(
            Text(value).font(.system(size: 9)).foregroundStyle(.white.opacity(0.6)),
            at: CGPoint(x: x, y: y), anchor: .leading)
        }
        let names = Calendar.current.shortMonthSymbols
        for label in data.months where (1...12).contains(label.month) {
          text(names[label.month - 1], Heatmap.frame(label.column, 0).minX, 5)
        }
        let days = Calendar.current.shortWeekdaySymbols
        for row in [1, 3, 5] { text(days[row], 0, Heatmap.frame(0, row).midY) }
        for (column, week) in data.weeks.enumerated() {
          for day in week {
            let shape = Path(roundedRect: Heatmap.frame(column, day.weekday), cornerRadius: 2)
            context.fill(shape, with: .color(Heatmap.colors[day.level]))
            context.stroke(
              shape, with: .color(.white.opacity(day.date == current?.date ? 0.9 : 0.06)),
              lineWidth: day.date == current?.date ? 1 : 0.5)
          }
        }
      }
      .frame(width: Heatmap.width(data.weeks.count), height: Heatmap.frame(0, 6).maxY + 1)
      .contentShape(Rectangle())
      .onContinuousHover { phase in
        if case .active(let point) = phase {
          hovered.wrappedValue = point
        } else {
          hovered.wrappedValue = nil
        }
      }
      .onTapGesture { point in
        let day = Heatmap.day(at: point, in: data)
        Service.github.open(
          "/" + data.login + (day.map { "?tab=overview&from=\($0.date)&to=\($0.date)" } ?? ""))
      }
      .accessibilityElement().accessibilityAddTraits(.isButton)
      .accessibilityLabel(
        "Contribution heatmap, \(data.total) in the last year. Opens your GitHub profile.")
      HStack(spacing: 3) {
        Text(current?.summary ?? data.total.formatted() + " contributions in the last year")
        Spacer()
        Text("Less").padding(.trailing, 2)
        ForEach(Heatmap.colors.indices, id: \.self) { i in
          RoundedRectangle(cornerRadius: 2).fill(Heatmap.colors[i])
            .frame(width: Heatmap.cell, height: Heatmap.cell)
        }
        Text("More").padding(.leading, 2)
      }.font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
        .padding(.leading, Heatmap.origin.x)
    }.frame(width: Heatmap.width(data.weeks.count))
  }
}

func testContributions() {
  func week(_ month: Int, _ days: ClosedRange<Int>) -> String {
    #"{"contributionDays":["# + days.map {
      #"{"date":"2026-\#(String(format: "%02d", month))-0\#($0 + 1)","weekday":\#($0),"contributionCount":\#($0),"contributionLevel":"\#($0 == 0 ? "NONE" : "FOURTH_QUARTILE")"}"#
    }.joined(separator: ",") + "]}"
  }
  // A short first week, then January for two columns, February for three and one of March.
  let weeks = [week(1, 5...6), week(1, 0...6), week(2, 0...6), week(2, 0...6), week(2, 0...6), week(3, 0...1)]
  let json =
    #"{"data":{"viewer":{"login":"me","contributionsCollection":{"contributionCalendar":{"totalContributions":42,"weeks":["#
    + weeks.joined(separator: ",") + "]}}}}}"
  guard let data = try? JSONDecoder().decode(Contributions.self, from: Data(json.utf8)) else {
    preconditionFailure("contribution fixture")
  }
  precondition(data.login == "me" && data.total == 42)
  precondition(data.months.map(\.column) == [2] && data.months.map(\.month) == [2])
  func hit(_ column: Int, _ row: Int) -> Contributions.Day? {
    let f = Heatmap.frame(column, row)
    return Heatmap.day(at: CGPoint(x: f.midX, y: f.midY), in: data)
  }
  precondition(hit(0, 0) == nil && hit(0, 5)?.contributionCount == 5)
  precondition(hit(5, 1)?.date == "2026-03-02" && hit(5, 2) == nil && hit(6, 0) == nil)
  precondition(Heatmap.day(at: .zero, in: data) == nil)
  precondition(hit(1, 0)?.level == 0 && hit(1, 1)?.level == 4)
  precondition(hit(1, 0)?.summary.hasPrefix("No contributions on ") == true)
  precondition(hit(1, 1)?.summary.hasPrefix("1 contribution on ") == true)
  precondition(Heatmap.width(54) <= 564)
  print("Contribution calendar, month label and hover checks passed")
}
