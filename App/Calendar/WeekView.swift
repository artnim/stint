import SwiftUI
import TimeCore

/// One column per day: entries solid, open recordings dashed in the gaps. Finished entries are moved and stretched by mouse.
struct WeekView: View {
    @Environment(AppState.self) private var state
    let entries: [Entry]
    let blocks: [Block]
    let week: DateInterval
    let selected: CalendarItem.ID?
    let actions: CalendarActions

    /// The entry held by the mouse, and where it would land.
    private struct Drag { let entry: Entry, range: DateInterval }
    @GestureState private var drag: Drag?
    @State private var hovered: String?         // uuid of the entry under the mouse

    private static let hourHeight: CGFloat = 48
    private static let axisWidth: CGFloat = 44
    private var calendar: Calendar { CalendarView.calendar }

    private struct DayColumn: Identifiable {
        let range: DateInterval
        let entries: [Entry]
        let blocks: [Block]
        var id: Date { range.start }
    }

    /// Monday to Friday; Saturday and Sunday only when they contain something.
    private var days: [DayColumn] {
        (0..<7).compactMap { offset in
            let day = calendar.dateInterval(of: .day, for: calendar.date(byAdding: .day, value: offset, to: week.start)!)!
            let column = DayColumn(range: day,
                                   entries: entries.filter { $0.startUTC < day.end && ($0.endUTC ?? max(state.now, $0.startUTC)) > day.start },
                                   blocks: blocks.filter { $0.startUTC < day.end && $0.endUTC > day.start })
            return offset >= 5 && column.entries.isEmpty && column.blocks.isEmpty ? nil : column
        }
    }

    var body: some View {
        let days = days
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: Self.axisWidth, height: 1)
                ForEach(days) { header($0).frame(maxWidth: .infinity) }
            }
            .padding(.vertical, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hours
                        ForEach(days) { column($0, days) }
                    }
                }
                .onAppear { scroll(proxy, days) }
                .onChange(of: week) { scroll(proxy, self.days) }
                .onChange(of: entries.isEmpty && blocks.isEmpty) { scroll(proxy, self.days) }
            }
        }
    }

    private func header(_ day: DayColumn) -> some View {
        let totals = CalendarTotals(entries: day.entries, blocks: day.blocks, in: day.range, now: state.now)
        return VStack(spacing: 2) {
            Text(day.range.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "en_GB"))))
                .fontWeight(calendar.isDateInToday(day.range.start) ? .bold : .regular)
            Text("\(clock(totals.booked)) booked").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Text("\(clock(totals.open)) open").font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private var hours: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%d:00", hour)).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: Self.axisWidth, height: Self.hourHeight, alignment: .top)
                    .id(hour)
            }
        }
    }

    private func column(_ day: DayColumn, _ days: [DayColumn]) -> some View {
        let sorted = day.entries.sorted { $0.startUTC < $1.startUTC }
        let places = lanes(sorted.map { ($0.startUTC, CalendarItem.entry($0).end(now: state.now)) })
        return GeometryReader { geo in
            let width = geo.size.width - 5
            ZStack(alignment: .topLeading) {
                ForEach(0..<24, id: \.self) { hour in
                    Divider().offset(y: CGFloat(hour) * Self.hourHeight)
                }
                ForEach(Array(zip(sorted, places)), id: \.0.uuid) { e, place in
                    let w = width / CGFloat(place.count)
                    entryBox(e, day.range, columnWidth: geo.size.width, days: days.map(\.range)).frame(width: max(w - 1, 1)).offset(x: 2 + w * CGFloat(place.lane), y: y(e.startUTC, day.range))
                }
                ForEach(day.blocks) { b in
                    blockBox(b, day.range).frame(width: max(width, 1)).offset(x: 2, y: y(b.startUTC, day.range))
                }
                if let drag, drag.range.start < day.range.end, drag.range.end > day.range.start {
                    entryLabel(drag.entry, drag.range.start, drag.range.end, day.range).frame(width: max(width, 1))
                        .offset(x: 2, y: y(drag.range.start, day.range)).allowsHitTesting(false)
                }
            }
        }
        .frame(height: 24 * Self.hourHeight)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .leading) { Divider() }
    }

    private func entryBox(_ e: Entry, _ day: DateInterval, columnWidth: CGFloat, days: [DateInterval]) -> some View {
        Button { actions.select(.entry(e)) } label: {
            entryLabel(e, e.startUTC, e.endUTC, day)
                .overlay { outline(CalendarItem.entry(e).id) }
                .overlay(alignment: .top) { if hovered == e.uuid, grip(e, day, atStart: true) > 0 { handle } }
                .overlay(alignment: .bottom) { if hovered == e.uuid, grip(e, day, atStart: false) > 0 { handle } }
        }
        .buttonStyle(.plain)
        .opacity(drag?.entry.uuid == e.uuid ? 0.35 : 1)
        .help("\(timeRange(e.startUTC, e.endUTC)) \(e.description)")
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                hovered = e.uuid
                (part(e, day, at: point.y) == .move ? NSCursor.arrow : .resizeUpDown).set()
            case .ended:
                if hovered == e.uuid { hovered = nil }
                NSCursor.arrow.set()
            }
        }
        .highPriorityGesture(DragGesture(minimumDistance: 3)
            .updating($drag) { value, drag, _ in
                drag = target(e, day, value, columnWidth, days).map { Drag(entry: e, range: $0) }
            }
            .onEnded { value in
                guard let range = target(e, day, value, columnWidth, days), range.start != e.startUTC || range.end != e.endUTC else { return }
                actions.retime(e, range.start, range.end)
            }, including: e.endUTC == nil ? .subviews : .all)
    }

    private func entryLabel(_ e: Entry, _ start: Date, _ end: Date?, _ day: DateInterval) -> some View {
        let color = projectColor(e.projectId)
        return label(e.description.isEmpty ? "—" : e.description, state.projectName(e.projectId), timeRange(start, end),
                     height(start, end ?? max(state.now, start), day))
            .background(color.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .leading) { color.frame(width: 3).clipShape(RoundedRectangle(cornerRadius: 1)) }
    }

    private var handle: some View {
        Capsule().fill(Color.primary.opacity(0.5)).frame(width: 20, height: 2).padding(.vertical, 1)
    }

    // MARK: dragging

    /// Height of the strip that stretches the entry; 0 when it is running or that end lies on another day.
    private func grip(_ e: Entry, _ day: DateInterval, atStart: Bool) -> CGFloat {
        guard let end = e.endUTC, atStart ? e.startUTC >= day.start : end <= day.end else { return 0 }
        return min(6, height(e.startUTC, end, day) / 3)
    }

    private func part(_ e: Entry, _ day: DateInterval, at y: CGFloat) -> DragPart {
        if y < grip(e, day, atStart: true) { return .start }
        let bottom = grip(e, day, atStart: false)
        return bottom > 0 && y > height(e.startUTC, e.endUTC ?? state.now, day) - bottom ? .end : .move
    }

    private func target(_ e: Entry, _ day: DateInterval, _ value: DragGesture.Value, _ columnWidth: CGFloat, _ days: [DateInterval]) -> DateInterval? {
        guard let end = e.endUTC, let column = days.firstIndex(of: day) else { return nil }
        let other = min(max(column + Int((value.translation.width / columnWidth).rounded()), 0), days.count - 1)
        return dragged(DateInterval(start: e.startUTC, end: end), part(e, day, at: value.startLocation.y),
                       minutes: value.translation.height / Self.hourHeight * 60,
                       days: calendar.dateComponents([.day], from: day.start, to: days[other].start).day!, in: day, calendar: calendar)
    }

    private func blockBox(_ b: Block, _ day: DateInterval) -> some View {
        let color = projectColor(b.projectId)
        let title = b.issueText ?? (b.projectId == nil ? b.source : state.projectName(b.projectId))
        return Button { actions.select(.block(b)) } label: {
            label(title, b.projectId == nil ? "No project" : b.source, timeRange(b.startUTC, b.endUTC), height(b.startUTC, b.endUTC, day))
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(color, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])) }
                .overlay { outline(CalendarItem.block(b).id) }
        }
        .buttonStyle(.plain)
        .help("\(timeRange(b.startUTC, b.endUTC)) \(title)")
        .overlay(alignment: .topTrailing) {
            if height(b.startUTC, b.endUTC, day) >= 12 {   // shorter ones are removed in the side panel
                Button { actions.remove(b) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).padding(3) }
                    .buttonStyle(.borderless).accessibilityLabel("Remove recording").help("Remove recording")
            }
        }
    }

    @ViewBuilder private func outline(_ id: CalendarItem.ID) -> some View {
        if id == selected { RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 2) }
    }

    /// As many lines as the height holds; the text never depends on the project's colour.
    private func label(_ title: String, _ detail: String, _ times: String, _ height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if height >= 12 { Text(title).font(.caption).lineLimit(height >= 60 ? 2 : 1).padding(.trailing, 12) }
            if height >= 30 { Text(detail).font(.caption2).lineLimit(1) }
            if height >= 44 { Text(times).font(.caption2).monospacedDigit().lineLimit(1) }
        }
        .foregroundStyle(Color.primary)
        .padding(.leading, 7).padding(.top, height >= 18 ? 2 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height, alignment: .top)
        .clipped()
        .contentShape(Rectangle())
    }

    // MARK: geometry

    /// Position by the clock on the wall, so the hour lines also fit on days with a daylight-saving change.
    private func y(_ date: Date, _ day: DateInterval) -> CGFloat {
        guard date > day.start else { return 0 }
        guard date < day.end else { return 24 * Self.hourHeight }
        let time = calendar.dateComponents([.hour, .minute], from: date)
        return (CGFloat(time.hour!) + CGFloat(time.minute!) / 60) * Self.hourHeight
    }

    private func height(_ start: Date, _ end: Date, _ day: DateInterval) -> CGFloat {
        max(y(end, day) - y(start, day) - 1, 4)
    }

    /// Opens at the hour before the earliest item, at the latest at 8:00.
    private func scroll(_ proxy: ScrollViewProxy, _ days: [DayColumn]) {
        let first = days.flatMap { day in
            (day.entries.map(\.startUTC) + day.blocks.map(\.startUTC))
                .filter { $0 >= day.range.start }   // not what began the evening before
                .map { y($0, day.range) / Self.hourHeight }
        }.min() ?? 9
        proxy.scrollTo(max(0, min(8, Int(first) - 1)), anchor: .top)
    }
}
