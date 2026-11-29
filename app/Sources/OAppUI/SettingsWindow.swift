// OAppUI — Spec 10 §11, the Settings window: "its own window in SwiftUI, with
// a sidebar of pages (S11)", drawn to the mockup Adam took on 2026-11-28
// (nimbalyst-local/mockups/settings-window.mockup.html), Area 17.

import AppKit
import OApp
import OCore
import SwiftUI

/// What the Settings view reads from the show model, redrawn after every
/// change the model reports (`onSettingsChange`).
@MainActor
final class SettingsObserver: ObservableObject {
    let model: ShowModel
    @Published var revision = 0
    @Published var page: SettingsPage = .outputs
    /// A question waiting on a sheet, and what goes when it is answered.
    @Published var question: SettingsQuestion?
    var pending: (() -> Void)?
    /// Spec 10 §11 — "a rejected value springs back with the reason under it": the reason, by the control's key.
    @Published var refusals: [String: String] = [:]
    /// Spec 10 §7 — "Bind a Key… (Settings ▸ Key bindings with a new row for it)": the command the new row binds,
    /// and the key recorder listening for its key (Spec 10 §9).
    @Published var newBinding: Command?
    @Published var recorder: KeyRecorder?

    /// Opens a new row for `command`, its recorder listening.
    func bind(_ command: Command) {
        page = .keyBindings
        rekeying = nil
        newBinding = command
        recorder = KeyRecorder(now: ProcessInfo.processInfo.systemUptime)
    }

    /// Spec 10 §11 — "a changed key `… key "f6"`": the row's key recorded again.
    @Published var rekeying: String?

    func rekey(_ key: String) {
        newBinding = nil
        rekeying = key
        recorder = KeyRecorder(now: ProcessInfo.processInfo.systemUptime)
    }

    /// Spec 10 §11 — "an import `edit keys bindings [...]`, the whole table as one edit", asked first ("Replacing
    /// the table on import"), from a file the operator picks: a sheet on the Settings window.
    func importKeys() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url, let data = try? Data(contentsOf: url),
                  let document = try? JSONValue.parse(data), let sending = SettingsEdits.importBindings(from: document) else { return }
            let count = document["bindings"]?.arrayValue?.count ?? 0
            self.commit("keys", sending, asking: .replaceKeys(count: count))
        }
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "export writes the keys document, as `keys.json` holds it with its
    /// header (Spec 1 §5), to a file the operator picks".
    func exportKeys() {
        guard let window = NSApp.keyWindow, let data = SettingsEdits.exportDocument(catalog?.keys ?? []) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "keys.json"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// One key press while the recorder listens: recorded, the row is sent as an edit.
    func press(_ event: NSEvent) {
        guard var recording = recorder, newBinding != nil || rekeying != nil else { return }
        let key = KeyPositions.name(code: event.keyCode)
        let flags = event.modifierFlags
        let name = key.flatMap { KeyName(key: $0, ctrl: flags.contains(.control), alt: flags.contains(.option), shift: flags.contains(.shift)) }
        recording.press(name, command: flags.contains(.command), now: ProcessInfo.processInfo.systemUptime, bindings: catalog?.keys ?? [])
        recorder = recording
        switch recording.state {
        case .recorded(let recorded):
            if let command = newBinding {
                commit("keys", SettingsEdits.insertBinding(key: recorded.text, command: command, at: catalog?.keys.count ?? 0))
            } else if let old = rekeying, old != recorded.text {
                commit("keys", SettingsEdits.bindingKey(key: old, to: recorded.text))
            }
            newBinding = nil
            rekeying = nil
        case .cancelled, .timedOut:
            newBinding = nil
            rekeying = nil
            recorder = nil
        case .listening:
            break
        }
    }

    /// Spec 10 §11 as corrected 2026-11-28 — "Save and Restart sends the edit, waits until the `saving` topic
    /// counts nothing unsaved, then restarts the engine as Restart the engine does (§2)".
    var restartEngine: (() -> Void)?
    private var restartAfterSave = false

    init(model: ShowModel) {
        self.model = model
        model.onSettingsChange = { [weak self] in self?.changed() }
    }

    private func changed() {
        revision += 1
        if restartAfterSave, model.store.saving.unsaved == 0 {
            restartAfterSave = false
            restartEngine?()
        }
    }

    var catalog: Catalog? { model.store.catalog }
    var settings: MachineSettings? { catalog?.settings }

    /// Spec 10 §11 — "Under the lock every page is read-only, apart from the lock's own controls on Roles and
    /// lock (§12)"; and while the engine is away or silent nothing is sent (Spec 10 §2).
    var readOnly: String? { model.cannotEditMachine.map { UnavailableWording.sentence(for: $0) } }

    /// Sends a control's edit, asking first when §11 says so.
    func commit(_ key: String, _ sending: Sending, asking question: SettingsQuestion? = nil) {
        let go = { [weak self] in
            guard let self else { return }
            self.refusals[key] = nil
            self.model.settingsEdit(sending) { outcome in
                if outcome.kind == .rejected {
                    self.refusals[key] = outcome.rejection.map { EditWording.rejection($0) } ?? Strings.text(.settingsNotChanged)
                    self.revision += 1
                } else if case .needsRestart? = question {
                    self.restartAfterSave = true
                    self.changed()
                } else {
                    // Spec 10 §11 — "An output on the app's own screen": the app confirms it there.
                    SettingsEntry.confirm?(outcome.applied)
                }
            }
        }
        if let question {
            pending = go
            self.question = question
        } else {
            go()
        }
    }

    var facts: SettingsFacts {
        var facts = SettingsFacts()
        facts.presenting = Set(model.outputDots.filter { $0.state == .presenting }.map(\.number))
        // Spec 10 §11 — "an audio output a channel with sound feeds now".
        for channel in catalog?.channels ?? [] where model.store.channels[channel.number]?.content?.hasAudio == true {
            facts.sounding.formUnion(channel.audioOutputs)
        }
        let engine = model.store.engine
        facts.tick = engine.tick
        facts.lanClients = engine.lanClients
        if let at = engine.oscAt, let when = ISO8601DateFormatter().date(from: at) { facts.oscAgo = Date().timeIntervalSince(when) }
        return facts
    }
}

/// Spec 10 §11 — the window: the sidebar, the page, and the page's question as a sheet on this window.
struct SettingsView: View {
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        HStack(spacing: 4) {
            sidebar
            page
        }
        .padding(4)
        .background(Color(nsColor: Palette.window))
        .frame(minWidth: 860, minHeight: 600)
        .sheet(isPresented: Binding(get: { observer.question != nil }, set: { if !$0 { observer.question = nil } })) {
            if let question = observer.question { QuestionSheet(question: question, observer: observer) }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases, id: \.self) { page in
                Button { observer.page = page } label: {
                    Text(page.title).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: 28)
                        .background(observer.page == page ? Color(nsColor: Palette.selection).opacity(0.16) : Color.clear)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(page.title)
            }
            Spacer()
        }
        .padding(6)
        .frame(width: 196)
        .background(Color(nsColor: Palette.panel))
        .cornerRadius(6)
    }

    @ViewBuilder private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text(observer.page.title).font(.system(size: 14, weight: .semibold))
                if let reason = observer.readOnly {
                    Text(reason).foregroundColor(Color(nsColor: Palette.browsing))
                }
                SettingsPageView(observer: observer, page: observer.page)
                    .disabled(observer.readOnly != nil && observer.page != .rolesAndLock)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: Palette.panel))
        .cornerRadius(6)
        .id(observer.revision)
    }
}

/// One page's controls (Spec 10 §11's table), drawn as the mockup Adam took on 2026-11-28 draws them: a label
/// column, the control, a hairline between rows, a section's name in small capitals, and every switch a pair of
/// options.
struct SettingsPageView: View {
    @ObservedObject var observer: SettingsObserver
    let page: SettingsPage

    var settings: MachineSettings { observer.settings ?? MachineSettings() }
    var catalog: Catalog? { observer.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch page {
            case .outputs: OutputsPage(observer: observer)
            case .audioOutputs: AudioOutputsPage(observer: observer)
            case .keyBindings: KeysPage(observer: observer)
            case .media: media
            case .startup: startup
            case .rolesAndLock: rolesAndLock
            case .variables: variables
            case .tracking: tracking
            case .thumbnailsAndEngine: thumbnailsAndEngine
            case .network: network
            case .commandBar: SettingsRow(Strings.text(.settingsCommandBar)) { onOff("commandBar", settings.commandBar) }
            }
        }
    }

    // MARK: - The pages

    @ViewBuilder private var media: some View {
        field(Strings.text(.settingsMediaRoot), key: "mediaRoot", text: settings.mediaRoot, asking: { _ in .mediaRoot }) { .string($0) }
        field(Strings.text(.settingsDefaultImportFolder), key: "defaultImportFolder", text: settings.defaultImportFolder) { .string($0) }
        field(Strings.text(.settingsFallbackFont), key: "fallbackFont", text: settings.fallbackFont) { .string($0) }
        SettingsSection(Strings.text(.settingsSectionDropChannels))
        dropChannel(Strings.text(.settingsDropVideo), key: "dropChannels.video", value: settings.dropChannels?.video)
        dropChannel(Strings.text(.settingsDropImage), key: "dropChannels.image", value: settings.dropChannels?.image)
        dropChannel(Strings.text(.settingsDropAudio), key: "dropChannels.audio", value: settings.dropChannels?.audio)
    }

    @ViewBuilder private var startup: some View {
        macroPicker(Strings.text(.settingsStartupMacro), key: "startupMacro", value: settings.startupMacro)
        macroPicker(Strings.text(.settingsShutdownMacro), key: "shutdownMacro", value: settings.shutdownMacro)
        SettingsRow(Strings.text(.settingsRestoreLastState)) { onOff("restoreLastState", settings.restoreLastState) }
        SettingsRow(Strings.text(.settingsSnapshots)) { faint(Strings.text(.settingsSnapshotsFixed)) }
        SettingsRow("") {
            HStack(spacing: 6) {
                Button(Strings.text(.settingsTakeSnapshot)) { observer.model.takeSnapshot() }
                Button(Strings.text(.settingsRestoreSnapshot)) { SettingsEntry.restoreSnapshot?() }
                Button(Strings.text(.settingsRevealSnapshots)) { SettingsEntry.revealSnapshots?() }
            }
        }
        SettingsRow(Strings.text(.settingsOpenAtLogin)) {
            Button(Strings.text(.settingsLoginItems)) {
                if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(url) }
            }
        }
    }

    @ViewBuilder private var rolesAndLock: some View {
        SettingsSection(Strings.text(.settingsOperatorLock))
        SettingsRow("") {
            HStack(spacing: 6) {
                Button(Strings.text(.settingsLockNow)) {}.disabled(true)
                Button(Strings.text(.settingsSetPasscode)) {}.disabled(true)
                Button(Strings.text(.settingsForgotPasscode)) {}.disabled(true)
            }
        }
        note(Strings.text(.settingsLockLater))
        SettingsSection(Strings.text(.settingsLibraryMode))
        SettingsRow(Strings.text(.settingsLibraryMode)) {
            pair(selected: settings.libraryMode == .writable, Strings.text(.settingsWritable), Strings.text(.settingsReadOnly)) { writable in
                observer.commit("libraryMode", SettingsEdits.machine("libraryMode", .string(writable ? "writable" : "readOnlyMasters")), asking: .libraryMode)
            }
            .disabled(observer.readOnly != nil)
        }
    }

    @ViewBuilder private var variables: some View {
        SettingsRow(Strings.text(.settingsTimeFormat)) {
            Picker("", selection: Binding(get: { settings.timeFormat }, set: { new in
                observer.commit("timeFormat", SettingsEdits.machine("timeFormat", .string(new)))
            })) { ForEach(VariableFormat.times, id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(width: 300)
        }
        field(Strings.text(.settingsTimeZone), key: "timeZone", text: settings.timeZone) { .string($0) }
        count(Strings.text(.settingsTimers), key: "timers", value: settings.timers)
        count(Strings.text(.settingsPopups), key: "popups", value: settings.popups)
    }

    @ViewBuilder private var tracking: some View {
        SettingsRow(Strings.text(.settingsGrade)) { onOff("tracking.grade", settings.tracking.grade) }
        SettingsRow(Strings.text(.settingsTransition)) { onOff("tracking.transition", settings.tracking.transition) }
        SettingsRow(Strings.text(.settingsAudioTransition)) { onOff("tracking.audioTransition", settings.tracking.audioTransition) }
        SettingsRow(Strings.text(.settingsGain)) { onOff("tracking.gain", settings.tracking.gain) }
        note(Strings.text(.settingsChaseLater))
    }

    @ViewBuilder private var thumbnailsAndEngine: some View {
        SettingsRow(Strings.text(.settingsThumbnailStack)) {
            Picker("", selection: Binding(get: { settings.thumbnailStack }, set: { new in
                observer.commit("thumbnailStack", SettingsEdits.machine("thumbnailStack", .number(Double(new))))
            })) {
                ForEach(catalog?.stacks ?? [], id: \.number) { Text(Strings.text(.settingsChannelChoice, $0.number, $0.label)).tag($0.number) }
            }.labelsHidden().frame(width: 220)
        }
        SettingsRow(Strings.text(.settingsDecoderCap)) {
            pair(selected: settings.decoderCapDefault == 2, "2", "3") { two in
                observer.commit("decoderCapDefault", SettingsEdits.machine("decoderCapDefault", .number(two ? 2 : 3)))
            }
        }
    }

    @ViewBuilder private var network: some View {
        field(Strings.text(.settingsCampusName), key: "campusName", text: settings.campusName) { .string($0) }
        field(Strings.text(.settingsOscInPort), key: "network.oscInPort", text: String(settings.network.oscInPort)) { Int($0).map { .number(Double($0)) } ?? .string($0) }
        field(Strings.text(.settingsOscTargets), key: "network.oscOutTargets",
              text: settings.network.oscOutTargets.map { "\($0.host):\($0.port)" }.joined(separator: ", ")) { typed in
            .array(typed.split(whereSeparator: { $0 == "," || $0 == "\n" }).compactMap { part -> JSONValue? in
                let pieces = part.trimmingCharacters(in: .whitespaces).split(separator: ":")
                guard pieces.count == 2, let port = Int(pieces[1]) else { return nil }
                return .object(["host": .string(String(pieces[0])), "port": .number(Double(port))])
            })
        }
        field(Strings.text(.settingsApiPort), key: "network.apiPort", text: String(settings.network.apiPort)) { Int($0).map { .number(Double($0)) } ?? .string($0) }
        SettingsRow(Strings.text(.settingsApiToken)) {
            HStack(spacing: 6) {
                faint("••••••••••••")
                Button(Strings.text(.settingsShow)) {}.disabled(true)
                Button(Strings.text(.settingsCopy)) {}.disabled(true)
                Button(Strings.text(.settingsNewToken)) {}.disabled(true)
            }
            .help(Strings.text(.settingsTokenLater))
        }
        SettingsRow(Strings.text(.settingsLan)) {
            let engine = observer.model.store.engine
            faint(Strings.counted(.settingsLanState, engine.lanClients, engine.lanClients, engine.lanState))
        }
    }

    // MARK: - Controls

    func faint(_ text: String) -> some View { Text(text).foregroundColor(Color(nsColor: Palette.dimText)) }

    func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.faintText)).padding(.vertical, 6)
    }

    /// Spec 10 §11 — "Fields commit on Return or when they lose focus, and a rejected value springs back with the
    /// reason under it."
    func field(_ label: String, key: String, text: String, asking: ((JSONValue) -> SettingsQuestion?)? = nil,
               value: @escaping (String) -> JSONValue) -> some View {
        SettingsRow(label, refusal: observer.refusals[key]) {
            SettingsField(text: text) { typed in
                let new = value(typed)
                let question = asking?(new) ?? SettingsAskFirst.machine(key, value: new, settings: settings, facts: observer.facts)
                observer.commit(key, SettingsEdits.machine(key, new), asking: question)
            }
        }
    }

    /// A switch, as the mockup draws one: Off and On side by side.
    func onOff(_ key: String, _ on: Bool) -> some View {
        pair(selected: !on, Strings.text(.settingsOff), Strings.text(.settingsOn)) { off in
            observer.commit(key, SettingsEdits.machine(key, .bool(!off)))
        }
    }

    func count(_ label: String, key: String, value: Int) -> some View {
        SettingsRow(label, refusal: observer.refusals[key]) {
            Stepper(String(value), value: Binding(get: { value }, set: { new in
                let question = SettingsAskFirst.machine(key, value: .number(Double(new)), settings: settings, facts: observer.facts)
                observer.commit(key, SettingsEdits.machine(key, .number(Double(new))), asking: question)
            }), in: 1...16)
        }
    }

    /// Spec 8 §8 — "each a channel or "Ask"".
    func dropChannel(_ label: String, key: String, value: Int?) -> some View {
        SettingsRow(label) {
            Picker("", selection: Binding(get: { value ?? 0 }, set: { new in
                observer.commit(key, SettingsEdits.machine(key, new == 0 ? .null : .number(Double(new))))
            })) {
                Text(Strings.text(.settingsAsk)).tag(0)
                ForEach(catalog?.channels ?? [], id: \.number) { Text(Strings.text(.settingsChannelChoice, $0.number, $0.label)).tag($0.number) }
            }.labelsHidden().frame(width: 220)
        }
    }

    func macroPicker(_ label: String, key: String, value: Int?) -> some View {
        SettingsRow(label) {
            Picker("", selection: Binding(get: { value ?? 0 }, set: { new in
                observer.commit(key, SettingsEdits.machine(key, new == 0 ? .null : .number(Double(new))))
            })) {
                Text(Strings.text(.settingsNone)).tag(0)
                ForEach(catalog?.macros ?? [], id: \.number) { Text(Strings.text(.settingsChannelChoice, $0.number, $0.label)).tag($0.number) }
            }.labelsHidden().frame(width: 220)
        }
    }
}

/// Two options side by side, the first selected when `selected`: the mockup's switch.
@MainActor
func pair(selected first: Bool, _ a: String, _ b: String, choose: @escaping (Bool) -> Void) -> some View {
    Picker("", selection: Binding(get: { first }, set: { choose($0) })) {
        Text(a).tag(true)
        Text(b).tag(false)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .frame(width: 180)
}

/// A row as the mockup draws it: the label at 180 points, the control, a hairline below.
struct SettingsRow<Content: View>: View {
    let label: String
    let refusal: String?
    let content: Content

    init(_ label: String, refusal: String? = nil, @ViewBuilder content: () -> Content) {
        self.label = label
        self.refusal = refusal
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(label).foregroundColor(Color(nsColor: Palette.dimText)).frame(width: 180, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    content
                    if let refusal { Text(refusal).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.live)) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            Rectangle().fill(Color(nsColor: Palette.hairline)).frame(height: 1)
        }
    }
}

/// A section's name in small capitals, as the mockup's `.sect`.
struct SettingsSection: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(0.6)
            .foregroundColor(Color(nsColor: Palette.faintText)).padding(.top, 16).padding(.bottom, 6)
    }
}

/// A text field that commits on Return or when it loses focus, and shows the document's value otherwise.
struct SettingsField: View {
    let text: String
    var width: CGFloat = 320
    let commit: (String) -> Void
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: Binding(get: { draft ?? text }, set: { draft = $0 }))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: width)
            .focused($focused)
            .onSubmit { send() }
            .onChange(of: focused) { _, now in if !now { send() } }
            .onExitCommand { draft = nil }
    }

    private func send() {
        guard let typed = draft, typed != text else {
            draft = nil
            return
        }
        draft = nil
        commit(typed)
    }
}

/// A Renumber… button with its popover: a new number, sent when it commits.
struct RenumberButton: View {
    let commit: (Int) -> Void
    @State private var open = false
    @State private var typed = ""

    var body: some View {
        Button(Strings.text(.settingsRenumber)) { open = true }
            .popover(isPresented: $open) {
                HStack {
                    Text(Strings.text(.settingsRenumberTo))
                    TextField("", text: $typed).frame(width: 60).onSubmit { go() }
                    Button(Strings.text(.settingsRenumber)) { go() }.keyboardShortcut(.defaultAction)
                }
                .padding(12)
            }
    }

    private func go() {
        if let number = Int(typed), number >= 1 { commit(number) }
        open = false
        typed = ""
    }
}

/// Spec 10 §11 — the Outputs page: each output's label, device, format, color range and genlock; its default stack
/// and transitions read-only; add, remove and renumber.
struct OutputsPage: View {
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        let outputs = observer.catalog?.outputs ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Menu(Strings.text(.settingsAddOutput)) {
                    ForEach(observer.model.store.devices?.screens ?? [], id: \.device) { screen in
                        Button(screen.name) { observer.commit("add", SettingsEdits.addOutput(screen: screen)) }
                    }
                    ForEach(observer.model.store.devices?.ports ?? [], id: \.device) { port in
                        if let mode = port.modes.first(where: { $0.width == 1920 && $0.height == 1080 && !$0.interlaced }) ?? port.modes.first {
                            Button(port.name) { observer.commit("add", SettingsEdits.addOutput(port: port, format: mode)) }
                        }
                    }
                }
                .frame(width: 150)
                Spacer()
                Text(OutputPacing.words(observer.model.store.engine.tick)).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.faintText))
            }
            if let refusal = observer.refusals["add"] { Text(refusal).foregroundColor(Color(nsColor: Palette.live)) }
            ForEach(outputs, id: \.uuid) { output in
                OutputRow(observer: observer, output: output, outputs: outputs)
            }
            if outputs.isEmpty { Text(Strings.text(.settingsNoOutputs)).foregroundColor(Color(nsColor: Palette.dimText)) }
        }
    }
}

struct OutputRow: View {
    @ObservedObject var observer: SettingsObserver
    let output: Output
    let outputs: [Output]

    var body: some View {
        let key = "output \(output.number)"
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(output.number)").font(.system(size: 13, weight: .semibold)).frame(width: 24, alignment: .leading)
                SettingsField(text: output.label, width: 260) { observer.commit(key, SettingsEdits.output(output.number, "label", .string($0))) }
                Spacer()
                RenumberButton { to in observer.commit(key, SettingsEdits.renumber(.output, output.number, to: to)) }
                Button(Strings.text(.settingsRemove)) {
                    observer.commit(key, SettingsEdits.remove(.output, output.number),
                                    asking: SettingsAskFirst.removeOutput(output.number, facts: observer.facts) ?? .outputPresenting(output: output.number, removing: true))
                }
            }
            .padding(.bottom, 6)
            SettingsRow(Strings.text(.settingsDevice)) {
                Picker("", selection: Binding(get: { output.device }, set: { device in
                    let question = observer.facts.presenting.contains(output.number) ? SettingsQuestion.outputPresenting(output: output.number, removing: false) : nil
                    observer.commit(key, SettingsEdits.device(of: output, to: device), asking: question)
                })) {
                    ForEach(devices, id: \.self) { Text(deviceName($0)).tag($0) }
                }.labelsHidden().frame(width: 320)
            }
            SettingsRow(Strings.text(.settingsFormat)) { format(key) }
            SettingsRow(Strings.text(.settingsColorRange)) {
                pair(selected: output.colorRange == .full, Strings.text(.settingsRangeFull), Strings.text(.settingsRangeLimited)) { full in
                    let range = full ? "full" : "limited"
                    let question = SettingsAskFirst.output(output, path: "colorRange", outputs: outputs, value: .string(range), facts: observer.facts)
                    observer.commit(key, SettingsEdits.output(output.number, "colorRange", .string(range)), asking: question)
                }
            }
            SettingsRow(Strings.text(.settingsGenlock)) {
                if output.kind == .sdi {
                    pair(selected: output.genlock == .reference, Strings.text(.settingsGenlockReference), Strings.text(.settingsGenlockFreeRun)) { reference in
                        let value = JSONValue.string(reference ? "reference" : "freeRun")
                        let question = SettingsAskFirst.output(output, path: "genlock", outputs: outputs, value: value, facts: observer.facts)
                        observer.commit(key, SettingsEdits.output(output.number, "genlock", value), asking: question)
                    }
                } else {
                    Text("—").foregroundColor(Color(nsColor: Palette.faintText))
                }
            }
            SettingsSection(Strings.text(.settingsSectionStackEditor))
            SettingsRow(Strings.text(.settingsDefaultStack)) { Text("\(output.defaultStack)").foregroundColor(Color(nsColor: Palette.dimText)) }
            SettingsRow(Strings.text(.settingsTransitions)) {
                Text("\(output.transitions.switch) · \(output.transitions.blackout)").foregroundColor(Color(nsColor: Palette.dimText))
            }
            HStack {
                // Spec 10 §11 — "edited in the stack editor, which Edit in Stack Editor opens on it (E6, Spec 11 §6)".
                Button(Strings.text(.settingsEditInStackEditor)) {
                    observer.model.editing.selectOutput(output.number)
                    observer.model.editing.open(page: .stacks)
                }
                .disabled(observer.model.editing.cannotOpen != nil)
                if let refusal = observer.refusals[key] { Text(refusal).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.live)) }
            }
            .padding(.top, 8)
        }
        .padding(12)
        .background(Color(nsColor: Palette.raised))
        .cornerRadius(6)
    }

    /// Spec 10 §11 — "A DeckLink port's format is one of the modes it plays; a display's is its screen's current mode".
    @ViewBuilder private func format(_ key: String) -> some View {
        if output.kind == .sdi, let port = observer.model.store.devices?.ports.first(where: { $0.device == output.device }), !port.modes.isEmpty {
            Picker("", selection: Binding(get: { port.modes.firstIndex(where: { $0.width == output.format.width && $0.height == output.format.height && $0.interlaced == output.format.interlaced && $0.rate.reduced == output.format.rate.reduced }) ?? -1 },
                                          set: { index in
                guard index >= 0, index < port.modes.count, let value = try? JSONCoding.encode(port.modes[index]) else { return }
                let question = SettingsAskFirst.output(output, path: "format", outputs: outputs, value: value, facts: observer.facts)
                observer.commit(key, SettingsEdits.output(output.number, "format", value), asking: question)
            })) {
                ForEach(Array(port.modes.enumerated()), id: \.offset) { index, mode in Text(formatWords(mode)).tag(index) }
            }.labelsHidden().frame(width: 260)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(formatWords(output.format)).foregroundColor(Color(nsColor: Palette.dimText))
                if output.kind == .display {
                    Text(Strings.text(.settingsDisplayMode)).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.faintText))
                }
            }
        }
    }

    /// A device by the name the engine reports for it (`devices`), else as written.
    private func deviceName(_ device: String) -> String {
        let known = observer.model.store.devices
        return known?.screens.first { $0.device == device }?.name ?? known?.ports.first { $0.device == device }?.name ?? device
    }

    private var devices: [String] {
        let known = (observer.model.store.devices?.screens.map(\.device) ?? []) + (observer.model.store.devices?.ports.map(\.device) ?? [])
        return known.contains(output.device) ? known : [output.device] + known
    }
}

/// Spec 10 §11 — the Audio outputs page: "add, remove and renumber, and each one's label, kind (a device or an SDI
/// output's embedded audio), device, channels, delay (0 to 1000 ms) and fallback device".
struct AudioOutputsPage: View {
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Menu(Strings.text(.settingsAddAudioOutput)) {
                ForEach(observer.model.store.devices?.audio ?? [], id: \.uid) { device in
                    Button(device.name) { observer.commit("addAudio", SettingsEdits.addAudioOutput(device: device.uid, label: device.name)) }
                }
            }
            .frame(width: 170)
            if let refusal = observer.refusals["addAudio"] { Text(refusal).foregroundColor(Color(nsColor: Palette.live)) }
            ForEach(observer.catalog?.audioOutputs ?? [], id: \.uuid) { audio in
                AudioOutputRow(observer: observer, audio: audio)
            }
        }
    }
}

struct AudioOutputRow: View {
    @ObservedObject var observer: SettingsObserver
    let audio: AudioOutput

    var body: some View {
        let key = "audio \(audio.number)"
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(audio.number)").font(.system(size: 13, weight: .semibold)).frame(width: 24, alignment: .leading)
                SettingsField(text: audio.label, width: 260) { observer.commit(key, SettingsEdits.audioOutput(audio.number, "label", .string($0))) }
                Spacer()
                RenumberButton { to in observer.commit(key, SettingsEdits.renumber(.audioOutput, audio.number, to: to)) }
                Button(Strings.text(.settingsRemove)) {
                    observer.commit(key, SettingsEdits.remove(.audioOutput, audio.number),
                                    asking: SettingsAskFirst.removeAudioOutput(audio.number, facts: observer.facts))
                }
            }
            .padding(.bottom, 6)
            SettingsRow(Strings.text(.settingsKind)) {
                Text(audio.kind == .device ? Strings.text(.settingsKindDevice) : Strings.text(.settingsKindEmbedded)).foregroundColor(Color(nsColor: Palette.dimText))
            }
            SettingsRow(Strings.text(.settingsDevice)) { device(key) }
            SettingsRow(Strings.text(.settingsChannels), refusal: nil) {
                SettingsField(text: audio.channels.map { String($0 + 1) }.joined(separator: ", "), width: 120) { typed in
                    let channels = typed.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Int($0) }.map { JSONValue.number(Double($0 - 1)) }
                    observer.commit(key, SettingsEdits.audioOutput(audio.number, "channels", .array(channels)),
                                    asking: SettingsAskFirst.audioOutput(audio.number, path: "channels", facts: observer.facts))
                }
            }
            SettingsRow(Strings.text(.settingsDelay)) {
                HStack(spacing: 6) {
                    SettingsField(text: String(audio.delayMs), width: 70) { typed in
                        observer.commit(key, SettingsEdits.audioOutput(audio.number, "delayMs", Int(typed).map { .number(Double($0)) } ?? .string(typed)))
                    }
                    Text(Strings.text(.settingsMs)).foregroundColor(Color(nsColor: Palette.dimText))
                }
            }
            SettingsRow(Strings.text(.settingsFallback)) {
                Picker("", selection: Binding(get: { audio.fallbackDevice ?? "" }, set: { uid in
                    observer.commit(key, SettingsEdits.audioOutput(audio.number, "fallbackDevice", uid.isEmpty ? .null : .string(uid)))
                })) {
                    Text(Strings.text(.settingsNone)).tag("")
                    ForEach(audioDevices, id: \.self) { Text(name($0)).tag($0) }
                }.labelsHidden().frame(width: 260)
            }
            if let refusal = observer.refusals[key] { Text(refusal).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.live)).padding(.top, 6) }
        }
        .padding(12)
        .background(Color(nsColor: Palette.raised))
        .cornerRadius(6)
    }

    @ViewBuilder private func device(_ key: String) -> some View {
        switch audio.device {
        case .uid(let uid):
            Picker("", selection: Binding(get: { uid }, set: { new in
                observer.commit(key, SettingsEdits.audioOutput(audio.number, "device", .string(new)),
                                asking: SettingsAskFirst.audioOutput(audio.number, path: "device", facts: observer.facts))
            })) {
                ForEach(audioDevices.contains(uid) ? audioDevices : [uid] + audioDevices, id: \.self) { Text(name($0)).tag($0) }
            }.labelsHidden().frame(width: 260)
        case .sdiOutput(let number):
            Picker("", selection: Binding(get: { number }, set: { new in
                observer.commit(key, SettingsEdits.audioOutput(audio.number, "device", .number(Double(new))),
                                asking: SettingsAskFirst.audioOutput(audio.number, path: "device", facts: observer.facts))
            })) {
                ForEach(sdiOutputs, id: \.number) { Text(Strings.text(.settingsChannelChoice, $0.number, $0.label)).tag($0.number) }
            }.labelsHidden().frame(width: 260)
        }
    }

    private var audioDevices: [String] { observer.model.store.devices?.audio.map(\.uid) ?? [] }
    private var sdiOutputs: [Output] { (observer.catalog?.outputs ?? []).filter { $0.kind == .sdi } }
    private func name(_ uid: String) -> String { observer.model.store.devices?.audio.first { $0.uid == uid }?.name ?? uid }
}

/// Spec 10 §11 — the Key bindings page: "The binding table (§9), each row an edit of the keys document ... A key is
/// recorded by pressing it (§9) and the command typed with the parser's feedback (§9)".
struct KeysPage: View {
    @ObservedObject var observer: SettingsObserver
    @State private var drafting = false
    @State private var draft = ""

    var body: some View {
        let keys = observer.catalog?.keys ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(Strings.text(.settingsNewBinding)) { drafting = true }
                Button(Strings.text(.settingsImport)) { observer.importKeys() }
                Button(Strings.text(.settingsExport)) { observer.exportKeys() }
            }
            .padding(.bottom, 8)
            if drafting {
                SettingsRow(Strings.text(.settingsNewBinding), refusal: parsed(draft).failure) {
                    TextField("", text: $draft).textFieldStyle(.roundedBorder).frame(maxWidth: 320).onSubmit {
                        if case .success(let entry) = CommandText.parse(draft) {
                            observer.bind(entry.command)
                            drafting = false
                            draft = ""
                        }
                    }
                }
            }
            if let command = observer.newBinding {
                recorderRow(CommandText.print(command) ?? command.cmd)
            }
            ForEach(Array(keys.enumerated()), id: \.offset) { _, binding in
                if binding.device == "keyboard", let key = binding.key {
                    if observer.rekeying == key {
                        recorderRow(CommandText.print(binding.command) ?? binding.command.cmd)
                    } else {
                        SettingsRow(key) {
                            HStack(spacing: 6) {
                                SettingsField(text: CommandText.print(binding.command) ?? binding.command.cmd, width: 300) { typed in
                                    if case .success(let entry) = CommandText.parse(typed) {
                                        observer.commit("keys", SettingsEdits.bindingCommand(key: key, entry.command))
                                    } else {
                                        observer.refusals["keys"] = parsed(typed).failure
                                    }
                                }
                                Button(Strings.text(.settingsPressKey, KeyRecorder.seconds)) { observer.rekey(key) }
                                Button(Strings.text(.settingsRemoveBinding)) { observer.commit("keys", SettingsEdits.removeBinding(key: key)) }
                            }
                        }
                    }
                }
            }
            let others = keys.filter { $0.device != "keyboard" }.count
            if others > 0 { Text(Strings.counted(.settingsOthersKept, others, others)).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.faintText)).padding(.top, 8) }
            if let refusal = observer.refusals["keys"] { Text(refusal).foregroundColor(Color(nsColor: Palette.live)).padding(.top, 6) }
        }
    }

    private func recorderRow(_ command: String) -> some View {
        SettingsRow(Strings.text(.settingsPressKey, observer.recorder?.secondsLeft ?? 0)) {
            HStack {
                Text(command)
                if let note = observer.recorder?.message { Text(note.words).foregroundColor(Color(nsColor: Palette.browsing)) }
            }
        }
        .background(Color(nsColor: Palette.selection).opacity(0.12))
    }

    /// Spec 10 §9 — "the command typed with the parser's feedback": the parser's error, or nil.
    private func parsed(_ text: String) -> (success: Command?, failure: String?) {
        guard !text.isEmpty else { return (nil, nil) }
        switch CommandText.parse(text) {
        case .success(let entry): return (entry.command, nil)
        case .failure(let rejection): return (nil, rejection.message)
        }
    }
}

/// Spec 10 §11 as corrected 2026-11-28 — "Settings' questions ... are sheets on the Settings window": Cancel the
/// default, Escape presses it.
struct QuestionSheet: View {
    let question: SettingsQuestion
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(question.words.title).font(.system(size: 14, weight: .semibold))
            Text(question.words.body).foregroundColor(Color(nsColor: Palette.dimText))
            HStack {
                Spacer()
                Button(question.goAhead) {
                    let go = observer.pending
                    observer.pending = nil
                    observer.question = nil
                    go?()
                }
                Button(Strings.text(.settingsCancel)) {
                    observer.pending = nil
                    observer.question = nil
                    observer.revision += 1
                }
                .keyboardShortcut(.defaultAction)
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}

/// Spec 10 §11 — the ways into Settings beside its menu item: the top bar's
/// "No outputs", which "opens Settings ▸ Outputs" (§8), the first window's
/// Settings ▸ Outputs (§13), and "Restart waiting" (§8). The app controller
/// sets it once.
@MainActor
enum SettingsEntry {
    static var open: ((SettingsPage?) -> Void)?
    /// Spec 10 §7 — "Bind a Key… (Settings ▸ Key bindings with a new row for it)".
    static var bind: ((Command) -> Void)?
    /// Spec 10 §11 — an applied edit from this window that may have put an output on the app's own screen.
    static var confirm: (([AppliedEdit]) -> Void)?
    /// Spec 10 §11, Startup and backup — "Restore a Snapshot… (§14); Reveal Snapshots in Finder".
    static var restoreSnapshot: (() -> Void)?
    static var revealSnapshots: (() -> Void)?
}

/// Spec 10 §4 — "Settings opens on the main window's screen and moves the same way".
@MainActor
final class SettingsWindowController: NSWindowController {
    let observer: SettingsObserver

    init(model: ShowModel) {
        observer = SettingsObserver(model: model)
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(observer: observer)))
        window.title = Strings.text(.settingsTitle)
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 920, height: 640))
        window.appearance = NSAppearance(named: .darkAqua)
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Spec 10 §9 — "The key recorder (§11) takes every key": while it listens, the window's key presses go to it
    /// and nowhere else; ⌃⌥⌘⎋, a system hot key, still works.
    private var keyMonitor: Any?

    func listenForKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.observer.recorder != nil,
                  self.observer.newBinding != nil || self.observer.rekeying != nil else { return event }
            self.observer.press(event)
            return nil
        }
    }

    /// Opens on the screen holding `main`, centered there, on `page` when given.
    func show(on main: NSWindow?, page: SettingsPage? = nil) {
        if let page { observer.page = page }
        if let window, let screen = main?.screen ?? NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        listenForKeys()
    }
}

/// A format as a person reads it: "1920×1080 at 59.94 Hz, interlaced" (numbers and units, no words to translate).
@MainActor
func formatWords(_ format: VideoFormat) -> String {
    "\(format.width)×\(format.height)\(format.interlaced ? "i" : "p") · \(OutputPacing.words(format.rate))"
}
