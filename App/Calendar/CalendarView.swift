import SwiftUI
import TimeCore

/// A booked entry or an open recording, as both calendar views show it.
enum CalendarItem: Identifiable, Equatable {
    case entry(Entry), block(Block)

    var id: String {
        switch self {
        case .entry(let e): return "entry \(e.uuid)"
        case .block(let b): return "block \(b.startUTC.timeIntervalSinceReferenceDate)"
        }
    }
    var start: Date {
        switch self {
        case .entry(let e): return e.startUTC
        case .block(let b): return b.startUTC
        }
    }
    /// A running entry lasts until `now`.
    func end(now: Date) -> Date {
        switch self {
        case .entry(let e): return e.endUTC ?? max(now, e.startUTC)
        case .block(let b): return b.endUTC
        }
    }
}

struct CalendarActions {
    var book: (Booking) -> Void
    var remove: (Block) -> Void
    var select: (CalendarItem?) -> Void
    var retime: (Entry, Date, Date) -> Void
}

struct CalendarView: View {
    private enum Mode: String, CaseIterable { case today = "Today", week = "Week" }
    private enum Undo { case booking(Entry), removal(Date), split(of: Entry, parts: (first: Entry, second: Entry)), merge(Entry, Entry, merged: Entry), retime(of: Entry, retimed: Entry) }

    @Environment(AppState.self) private var state
    @AppStorage(DesktopRecorder.enabledKey) private var recording = false
    @State private var mode = Mode.today
    @State private var weekDay = Date()          // any moment in the week shown
    @State private var entries: [Entry] = []
    @State private var blocks: [Block] = []
    @State private var selected: CalendarItem?
    @State private var panelToken = 0           // a new panel for every new selection
    @State private var message = ""
    @State private var undo: Undo?
    @State private var undoToken = 0

    static let calendar: Calendar = {
        var c = Calendar(identifier: .iso8601)   // weeks start on Monday
        c.timeZone = .autoupdatingCurrent
        return c
    }()

    private var range: DateInterval {
        Self.calendar.dateInterval(of: mode == .today ? .day : .weekOfYear, for: mode == .today ? state.now : weekDay)!
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(10)
            Divider()
            if let hint {
                HStack {
                    Text(hint)
                    SettingsLink { Text("Open Settings → Recording") }
                }
                .font(.caption).foregroundStyle(.secondary).padding(8)
                Divider()
            }
            HStack(spacing: 0) {
                switch mode {
                case .today: TodayView(entries: entries, blocks: blocks, day: range, actions: actions)
                case .week: WeekView(entries: entries, blocks: blocks, week: range, selected: selected?.id, actions: actions)
                }
                if let selected {
                    Divider()
                    panel(selected).frame(width: 320)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: reload)
        .onDisappear { undo = nil }   // closing the window stops the timer below, so Undo would come back with the window
        .onChange(of: ObjectIdentifier(state.db)) { selected = nil; undo = nil }   // their ids belong to the other database
        .onChange(of: range) { selected = nil; reload() }
        .onChange(of: state.dataVersion) { reload() }
        .onChange(of: state.recordingVersion) { reload() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                reload()
            }
        }
        .task(id: undoToken) {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { undo = nil }
        }
    }

    private var toolbar: some View {
        HStack {
            Picker("View", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            if mode == .week {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous week")
                Text(weekTitle).font(.headline).frame(minWidth: 230)
                Button { shift(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next week")
                Button("This week") { weekDay = Date() }
            } else {
                Text(fmtDate(Day(range.start, calendar: Self.calendar), .en)).font(.headline)
            }
            Spacer()
            if let undo {
                Text(message).font(.caption)
                Button("Undo") { perform(undo) }
            }
            if let error = state.lastError { Text(error).foregroundStyle(.red).font(.caption).lineLimit(2) }
            Text(CalendarTotals(entries: entries, blocks: blocks, in: range, now: state.now).text).monospacedDigit()
        }
    }

    /// Why nothing is being recorded; nil when all is well.
    private var hint: String? {
        guard DesktopRecorder.isAvailable else { return nil }
        guard recording else { return blocks.isEmpty ? "Desktop recording is off." : nil }
        if !DesktopRecorder.shared.accessibilityAllowed { return "Nothing is recorded: Stint is not allowed under Accessibility." }
        return DesktopRecorder.shared.problem
    }

    private var weekTitle: String {
        let days = range.start..<range.end.addingTimeInterval(-1)
        return "Week \(Self.calendar.component(.weekOfYear, from: range.start)), "
            + days.formatted(.interval.day().month(.wide).locale(Locale(identifier: "en_GB")))
    }

    @ViewBuilder private func panel(_ item: CalendarItem) -> some View {
        ScrollView {
            switch item {
            case .block(let block):
                BookingForm(block: block) { booking, site in book(booking, linking: site, from: block.startUTC) } onRemove: { remove(block) }
            case .entry(let entry):
                EntryDetails(entry: entry, onSplit: { split(entry, $0) }, onMerge: { merge(entry, $0) }, onRetime: { retime(entry, $0, $1) })
            }
        }
        .id(panelToken)
        .overlay(alignment: .topTrailing) {
            Button { selected = nil } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless).accessibilityLabel("Close").padding(8)
        }
    }

    // MARK: actions

    private var actions: CalendarActions {
        CalendarActions(book: { book($0, linking: nil, from: $0.startUTC) }, remove: remove, select: select, retime: retime)
    }

    /// Choosing the open item again keeps what was typed, unless the recording has grown since.
    private func select(_ item: CalendarItem?) {
        guard item != selected else { return }
        selected = item
        panelToken += 1
    }

    private func reload() {
        (entries, blocks) = state.calendarData(from: range.start, to: range.end)
        // an entry edited or deleted elsewhere must not stay in the panel as it was
        if case .entry(let shown) = selected { select(entries.first { $0.uuid == shown.uuid }.map(CalendarItem.entry)) }
    }

    private func shift(_ weeks: Int) { weekDay = Self.calendar.date(byAdding: .weekOfYear, value: weeks, to: weekDay)! }

    private func book(_ booking: Booking, linking site: String?, from blockStart: Date) {
        guard let entry = state.book(booking) else { return }
        if let site, let project = booking.projectId { state.linkSite(site, to: project) }
        offerUndo(.booking(entry), "Booked on \(state.projectName(booking.projectId))", closing: blockStart)
    }

    private func remove(_ block: Block) {
        guard let removal = state.removeRecording(block) else { return }
        offerUndo(.removal(removal), "Recording removed", closing: block.startUTC)
    }

    private func split(_ entry: Entry, _ second: Booking) {
        guard let parts = state.split(entry, second: second) else { return }
        selected = nil
        offerUndo(.split(of: entry, parts: parts), "Entry split")
    }

    private func merge(_ entry: Entry, _ next: Entry) {
        guard let merged = state.merge(entry, with: next) else { return }
        selected = nil
        offerUndo(.merge(entry, next, merged: merged), "Entries merged")
    }

    private func retime(_ entry: Entry, _ start: Date, _ end: Date) {
        guard let retimed = state.retime(entry, from: start, to: end) else { return }
        offerUndo(.retime(of: entry, retimed: retimed), "Times changed")
    }

    /// Closes the form of the block at `blockStart`; a form open for another one keeps what was typed.
    private func offerUndo(_ action: Undo, _ text: String, closing blockStart: Date? = nil) {
        if case .block(let open) = selected, open.startUTC == blockStart { selected = nil }
        (undo, message) = (action, text)
        undoToken += 1
    }

    private func perform(_ action: Undo) {
        switch action {
        case .booking(let entry): state.delete(entry)
        case .removal(let removal): state.restoreRecording(removal)
        case .split(let entry, let parts): state.undoSplit(of: entry, parts: parts)
        case .merge(let first, let second, let merged): state.undoMerge(of: first, and: second, merged: merged)
        case .retime(let entry, let retimed): state.undoRetime(of: entry, retimed: retimed)
        }
        undo = nil
    }
}

struct CalendarTotals {
    var booked: TimeInterval
    var open: TimeInterval

    init(entries: [Entry], blocks: [Block], in range: DateInterval, now: Date) {
        func length(_ item: CalendarItem) -> TimeInterval {
            max(0, min(item.end(now: now), range.end).timeIntervalSince(max(item.start, range.start)))
        }
        booked = entries.reduce(0) { $0 + length(.entry($1)) }
        open = blocks.reduce(0) { $0 + length(.block($1)) }
    }

    var text: String { "\(clock(booked)) booked" + (open > 0 ? " · \(clock(open)) open" : "") }
}

/// 5400 -> "1:30"
func clock(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded())
    return String(format: "%d:%02d", minutes / 60, minutes % 60)
}

/// The time of `picked` on `day`, without seconds. An end at 0:00 is the midnight after it.
func clockTime(_ picked: Date, on day: Date, isEnd: Bool = false) -> Date {
    let cal = CalendarView.calendar, time = cal.dateComponents([.hour, .minute], from: picked)
    if isEnd, time.hour == 0, time.minute == 0 { return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: day))! }
    return cal.date(bySettingHour: time.hour!, minute: time.minute!, second: 0, of: day) ?? picked
}

func timeRange(_ start: Date, _ end: Date?) -> String {
    "\(start.formatted(date: .omitted, time: .shortened))–\(end?.formatted(date: .omitted, time: .shortened) ?? "running")"
}

extension Block {
    /// "Google Chrome, a/b #7"
    var source: String { clue.isEmpty ? app : "\(app), \(clue)" }
    var issueText: String? { issueNumber.map { "#\($0)" + (issueTitle.map { ": \($0)" } ?? "") } }
    /// Books without a form: nothing is missing on the timesheet.
    var isComplete: Bool { projectId != nil && issueTitle != nil }
}

/// A fixed colour per project; grey without one.
func projectColor(_ id: Int64?) -> Color {
    let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .brown]
    return id.map { palette[Int($0 % Int64(palette.count))] } ?? .gray
}

/// A booked entry: change its times, split it, merge it with the next one, and see what was recorded underneath.
private struct EntryDetails: View {
    @Environment(AppState.self) private var state
    let entry: Entry
    let onSplit: (Booking) -> Void
    let onMerge: (Entry) -> Void
    let onRetime: (Date, Date) -> Void
    @State private var newStart: Date?          // set once edited
    @State private var newEnd: Date?
    @State private var recorded: [(source: String, length: TimeInterval)] = []
    @State private var partner: Entry?
    @State private var splitting = false

    var body: some View {
        if splitting, let end = entry.endUTC {
            BookingForm(splitting: entry, end: end, onSplit: onSplit) { splitting = false }
        } else {
            details
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.description.isEmpty ? "—" : entry.description).font(.headline).padding(.trailing, 20)
            if let end = entry.endUTC { times(end) } else { Text(timeRange(entry.startUTC, nil)).monospacedDigit() }
            Text(entry.projectId == nil ? "No project" : state.projectName(entry.projectId)).foregroundStyle(.secondary)
            if !entry.tags.isEmpty { Text(entry.tags.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary) }
            if let end = entry.endUTC {
                Button("Split…") { splitting = true }.disabled(end.timeIntervalSince(entry.startUTC) < 120).padding(.top, 4)
                if let partner {
                    let gap = partner.startUTC.timeIntervalSince(end)
                    Button("Merge with next") { onMerge(partner) }
                    Text("\(timeRange(partner.startUTC, partner.endUTC)) \(partner.description)"
                         + (gap >= 60 ? "\nAdds \(clock(gap)) that is not booked now." : "")
                         + (gap <= -60 ? "\nRemoves \(clock(min(-gap, (partner.endUTC ?? end).timeIntervalSince(partner.startUTC)))) that is booked twice." : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Reports that round each entry can show a different total after splitting or merging.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Recorded during this time").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            if recorded.isEmpty { Text("Nothing recorded.").font(.caption) }
            ForEach(recorded, id: \.source) { item in
                HStack(alignment: .firstTextBaseline) {
                    Text(item.source)
                    Spacer()
                    Text(clock(item.length)).monospacedDigit()
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .onAppear { recorded = state.recorded(during: entry); partner = state.mergePartner(of: entry) }
        .onChange(of: state.dataVersion) { partner = state.mergePartner(of: entry) }
    }

    /// Applied with the button, not while typing: times on the way there could overlap another entry.
    @ViewBuilder private func times(_ oldEnd: Date) -> some View {
        let cal = CalendarView.calendar, day = cal.startOfDay(for: entry.startUTC)
        let overMidnight = oldEnd > cal.date(byAdding: .day, value: 1, to: day)!   // then the date is shown and editable too
        let parts: DatePickerComponents = overMidnight ? [.date, .hourAndMinute] : .hourAndMinute
        let start = newStart ?? entry.startUTC, end = newEnd ?? oldEnd
        let layout = overMidnight ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            DatePicker("From", selection: Binding(get: { start }, set: { newStart = clockTime($0, on: overMidnight ? $0 : day) }), displayedComponents: parts)
            DatePicker("To", selection: Binding(get: { end }, set: { newEnd = clockTime($0, on: overMidnight ? $0 : day, isEnd: !overMidnight) }),
                       displayedComponents: parts)
        }
        if newStart != nil || newEnd != nil {
            HStack {
                Button("Cancel") { (newStart, newEnd) = (nil, nil) }
                Button("Save times") { onRetime(start, end) }.keyboardShortcut(.defaultAction).disabled(end <= start)
            }
        }
    }
}

#Preview {
    CalendarView().environment(AppState(db: .preview())).frame(width: 1100, height: 720)
}
