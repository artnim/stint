import SwiftUI
import TimeCore

struct RecordingSettingsTab: View {
    @Environment(AppState.self) private var state
    @AppStorage(DesktopRecorder.enabledKey) private var enabled = false
    @State private var sites: [LinkedSite] = []
    @State private var removals: [Removal] = []
    @State private var newSite = ""
    @State private var newProject: Int64?
    private var recorder: DesktopRecorder { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("Record which app and project I work in", isOn: Binding(get: { enabled }, set: { recorder.setEnabled($0) }))
                Text("Stored on this Mac only: app names, GitHub repositories, branches, folder names, localhost ports and the sites below. No titles, no other addresses.")
                    .font(.caption).foregroundStyle(.secondary)
                if enabled { permissions }
                if let problem = recorder.problem { Text(problem).font(.caption).foregroundStyle(.red) }
            }
            Section("Sites") {
                ForEach(sites) { link in
                    HStack {
                        Text(link.site)
                        Spacer()
                        projectPicker(Binding(get: { link.projectId }, set: { if let id = $0 { state.linkSite(link.site, to: id) } }))
                        Button { state.unlinkSite(link.site) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Remove \(link.site)")
                    }
                }
                HStack {
                    TextField("Site", text: $newSite, prompt: Text("staging.example.com")).labelsHidden()
                    projectPicker($newProject)
                    Button("Add") { add() }
                        .disabled(newProject == nil || newSite.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text("Time on these sites goes to the project. Counts from the moment you add a site.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = state.lastError { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("Removed recordings") {
                if removals.isEmpty { Text("Nothing removed.").foregroundStyle(.secondary) }
                ForEach(removals) { removal in
                    HStack {
                        Text(removal.startUTC.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(Locale(identifier: "en_GB"))))
                        Text(timeRange(removal.startUTC, removal.endUTC)).monospacedDigit()
                        Text(removal.label).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Restore") { state.restoreRecording(removal.removedAt) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
        .onChange(of: state.recordingVersion) { reload() }
        .onChange(of: state.now) { recorder.refreshPermission() }   // granted in System Settings while this is open
    }

    @ViewBuilder private var permissions: some View {
        if recorder.accessibilityAllowed {
            Label("Accessibility is allowed", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
        } else {
            LabeledContent {
                Button("Open System Settings…") { openPrivacy("Privacy_Accessibility") }
            } label: {
                Label("Nothing is recorded until you allow Stint under Accessibility.", systemImage: "exclamationmark.triangle")
            }
        }
        ForEach(recorder.browserAccess.filter { !$0.value }.keys.sorted(), id: \.self) { browser in
            LabeledContent {
                Button("Open System Settings…") { openPrivacy("Privacy_Automation") }
            } label: {
                Label("\(browser) is recorded by name only. Allow it under Automation to recognise pull requests and sites.",
                      systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func projectPicker(_ selection: Binding<Int64?>) -> some View {
        Picker("Project", selection: selection) {
            if selection.wrappedValue == nil { Text("Project").tag(Int64?.none) }
            ForEach(state.projects) { p in Text(p.name).tag(Int64?.some(p.id!)) }
        }
        .labelsHidden().frame(width: 180)
    }

    private func add() {
        guard let newProject else { return }
        state.linkSite(newSite, to: newProject)
        if state.lastError == nil { newSite = "" }
    }

    private func reload() {
        let projects = Set(state.projects.map(\.id))
        removals = (try? state.db.removals()) ?? []
        sites = ((try? state.db.linkedSites()) ?? []).filter { projects.contains($0.projectId) }   // a deleted project's links do nothing
    }

    private func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

#Preview {
    RecordingSettingsTab().environment(AppState(db: .preview())).frame(width: 680, height: 480)
}
