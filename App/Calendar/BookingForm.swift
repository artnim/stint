import SwiftUI
import TimeCore

/// Times, project, issue and text of a block before it becomes an entry, or of the second part of an entry being split.
struct BookingForm: View {
    @Environment(AppState.self) private var state
    private let title: String
    private let start: Date             // of the block or entry
    private let splitEnd: Date?         // set when splitting: the end of the entry, which stays
    private let linkableSite: String?
    private let focusDescription: Bool
    /// The booking, and the site to link to its project when asked for.
    let onBook: (Booking, String?) -> Void
    let onRemove: () -> Void
    @State private var booking: Booking
    @State private var query = ""
    @State private var linkSite = false
    @FocusState private var editingDescription: Bool

    init(block: Block, onBook: @escaping (Booking, String?) -> Void, onRemove: @escaping () -> Void) {
        title = block.source
        start = block.startUTC
        splitEnd = nil
        linkableSite = block.projectId == nil && block.site?.hasPrefix("localhost") == true ? block.site : nil
        focusDescription = block.projectId != nil && block.issueTitle == nil
        self.onBook = onBook
        self.onRemove = onRemove
        _booking = State(initialValue: block.booking)
    }

    /// Starts in the middle of `entry`, with everything else copied from it.
    init(splitting entry: Entry, end: Date, onSplit: @escaping (Booking) -> Void, onCancel: @escaping () -> Void) {
        title = "Second part"
        start = entry.startUTC
        splitEnd = end
        linkableSite = nil
        focusDescription = false
        onBook = { booking, _ in onSplit(booking) }
        onRemove = onCancel
        let middle = entry.startUTC.addingTimeInterval((end.timeIntervalSince(entry.startUTC) / 120).rounded(.down) * 60)
        _booking = State(initialValue: Booking(startUTC: middle, endUTC: end, projectId: entry.projectId, repoId: entry.repoId, issueNumber: entry.issueNumber,
                                               issueTitle: entry.issueTitle, description: entry.description))
    }

    private var canBook: Bool {
        guard let splitEnd else { return booking.projectId != nil }
        return booking.startUTC > start && booking.startUTC < splitEnd
    }

    private var matches: [IssueRow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return Array(state.allIssueRows.filter {
            $0.issue.title.lowercased().contains(q) || "#\($0.issue.number)".contains(q) || $0.repo.fullName.lowercased().contains(q)
        }.prefix(12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).padding(.trailing, 20)
            HStack {
                DatePicker(splitEnd == nil ? "From" : "Split at", selection: time(\.startUTC), displayedComponents: .hourAndMinute)
                if let splitEnd {
                    Text("to \(splitEnd.formatted(date: .omitted, time: .shortened))").monospacedDigit()
                } else {
                    DatePicker("To", selection: time(\.endUTC), displayedComponents: .hourAndMinute)
                }
            }
            Picker("Project", selection: $booking.projectId) {
                Text("No project").tag(Int64?.none)
                ForEach(state.projects) { p in Text(p.name).tag(Int64?.some(p.id!)) }
            }
            .onChange(of: booking.projectId) { _, project in
                // an issue belongs to the project of its repository, if that has one
                if let repo = booking.repoId, let owner = state.repos.first(where: { $0.id == repo })?.projectId, owner != project { clearIssue() }
            }
            if let number = booking.issueNumber {
                HStack {
                    Text(verbatim: "#\(number) \(booking.issueTitle ?? "")").lineLimit(2)
                    Spacer()
                    Button { clearIssue() } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove issue")
                }
            }
            TextField("Search issues", text: $query).textFieldStyle(.roundedBorder)
            ForEach(matches) { row in
                Button { choose(row) } label: {
                    VStack(alignment: .leading) {
                        Text(verbatim: "#\(row.issue.number) \(row.issue.title)").lineLimit(1)
                        Text(row.projectName ?? row.repo.fullName).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            TextField("Description", text: $booking.description, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                .focused($editingDescription)
            if let linkableSite {
                Toggle("Always use this project for \(linkableSite)", isOn: $linkSite).disabled(booking.projectId == nil)
            }
            HStack {
                if splitEnd == nil { Button("Remove", role: .destructive, action: onRemove) } else { Button("Cancel", action: onRemove) }
                Spacer()
                Button(splitEnd == nil ? "Book" : "Split") { onBook(booking, linkSite ? linkableSite : nil) }
                    .keyboardShortcut(.defaultAction).disabled(!canBook)
            }
        }
        .padding(12)
        .onAppear { editingDescription = focusDescription }
    }

    private func choose(_ row: IssueRow) {
        booking.projectId = row.repo.projectId ?? booking.projectId
        booking.repoId = row.repo.id
        booking.issueNumber = row.issue.number
        booking.issueTitle = row.issue.title
        booking.description = "#\(row.issue.number): \(row.issue.title)"
        query = ""
    }

    private func clearIssue() {
        if let number = booking.issueNumber, booking.description == "#\(number): \(booking.issueTitle ?? "")" { booking.description = "" }
        booking.repoId = nil
        booking.issueNumber = nil
        booking.issueTitle = nil
    }

    /// The picked time on the day of `start`. An end at 0:00 is the midnight after it; an entry over midnight can be split after it.
    private func time(_ key: WritableKeyPath<Booking, Date>) -> Binding<Date> {
        Binding(get: { booking[keyPath: key] }, set: { picked in
            let cal = CalendarView.calendar, day = cal.startOfDay(for: start)
            let time = cal.dateComponents([.hour, .minute], from: picked)
            let isMidnight = time.hour == 0 && time.minute == 0
            func on(_ day: Date) -> Date { cal.date(bySettingHour: time.hour!, minute: time.minute!, second: 0, of: day) ?? picked }
            let nextDay = cal.date(byAdding: .day, value: 1, to: day)!
            if key == \.endUTC {
                booking.endUTC = isMidnight ? nextDay : on(day)
            } else {
                booking.startUTC = splitEnd.map { on(day) <= start && on(nextDay) < $0 } == true ? on(nextDay) : on(day)
            }
        })
    }
}
