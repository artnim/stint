import SwiftUI
import TimeCore

/// Times, project, issue and text of a block before it becomes an entry.
struct BookingForm: View {
    @Environment(AppState.self) private var state
    let block: Block
    /// The booking, and the site to link to its project when asked for.
    let onBook: (Booking, String?) -> Void
    let onRemove: () -> Void
    @State private var booking: Booking
    @State private var query = ""
    @State private var linkSite = false
    @FocusState private var editingDescription: Bool

    init(block: Block, onBook: @escaping (Booking, String?) -> Void, onRemove: @escaping () -> Void) {
        self.block = block
        self.onBook = onBook
        self.onRemove = onRemove
        _booking = State(initialValue: block.booking)
    }

    private var linkableSite: String? {
        guard block.projectId == nil, let site = block.site, site.hasPrefix("localhost") else { return nil }
        return site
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
            Text(block.source).font(.headline).padding(.trailing, 20)
            HStack {
                DatePicker("From", selection: time(\.startUTC), displayedComponents: .hourAndMinute)
                DatePicker("To", selection: time(\.endUTC), displayedComponents: .hourAndMinute)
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
                Button("Remove", role: .destructive, action: onRemove)
                Spacer()
                Button("Book") { onBook(booking, linkSite ? linkableSite : nil) }
                    .keyboardShortcut(.defaultAction).disabled(booking.projectId == nil)
            }
        }
        .padding(12)
        .onAppear { editingDescription = block.projectId != nil && block.issueTitle == nil }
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

    /// The picked time on the block's own day. An end at 0:00 is the midnight after it.
    private func time(_ key: WritableKeyPath<Booking, Date>) -> Binding<Date> {
        Binding(get: { booking[keyPath: key] }, set: { picked in
            let cal = CalendarView.calendar, day = cal.startOfDay(for: block.startUTC)
            let time = cal.dateComponents([.hour, .minute], from: picked)
            let isMidnight = time.hour == 0 && time.minute == 0
            booking[keyPath: key] = key == \.endUTC && isMidnight
                ? cal.date(byAdding: .day, value: 1, to: day)!
                : cal.date(bySettingHour: time.hour!, minute: time.minute!, second: 0, of: day) ?? picked
        })
    }
}
