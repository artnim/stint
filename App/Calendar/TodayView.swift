import SwiftUI
import TimeCore

struct TodayView: View {
    @Environment(AppState.self) private var state
    let entries: [Entry]
    let blocks: [Block]
    let day: DateInterval
    let actions: CalendarActions

    private var items: [CalendarItem] {
        (entries.map(CalendarItem.entry) + blocks.map(CalendarItem.block)).sorted { $0.start < $1.start }
    }

    var body: some View {
        if items.isEmpty {
            Text("Nothing booked or recorded today.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(items) { item in
                switch item {
                case .entry(let e): entryRow(e)
                case .block(let b): blockRow(b)
                }
            }
        }
    }

    private func entryRow(_ e: Entry) -> some View {
        Button { actions.select(.entry(e)) } label: {
            row(start: e.startUTC, end: e.endUTC, projectId: e.projectId, title: e.description.isEmpty ? "—" : e.description,
                detail: e.projectId == nil ? "No project" : state.projectName(e.projectId), 
                length: CalendarTotals(entries: [e], blocks: [], in: day, now: state.now).booked, open: false)
        }
        .buttonStyle(.plain)
    }

    private func blockRow(_ b: Block) -> some View {
        HStack {
            row(start: b.startUTC, end: b.endUTC, projectId: b.projectId,
                title: b.issueText ?? (b.projectId == nil ? "No project" : state.projectName(b.projectId)),
                detail: (b.issueNumber == nil ? "" : "\(state.projectName(b.projectId)) · ") + b.source,
                length: b.endUTC.timeIntervalSince(b.startUTC), open: true)
            Button(b.projectId == nil ? "Assign" : "Book") {
                if b.isComplete { actions.book(b.booking) } else { actions.select(.block(b)) }
            }
            Button("Edit") { actions.select(.block(b)) }
            Button { actions.remove(b) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).accessibilityLabel("Remove recording").help("Remove recording")
        }
    }

    private func row(start: Date, end: Date?, projectId: Int64?, title: String, detail: String, length: TimeInterval, open: Bool) -> some View {
        HStack {
            Text(timeRange(start, end)).monospacedDigit().frame(width: 130, alignment: .leading)
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(projectColor(projectId), style: StrokeStyle(lineWidth: open ? 1 : 4, dash: open ? [3, 2] : []))
                .frame(width: 6, height: 30)
            VStack(alignment: .leading) {
                Text(title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(clock(length)).monospacedDigit()
        }
        .contentShape(Rectangle())
    }
}
