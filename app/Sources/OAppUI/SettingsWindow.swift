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

    init(model: ShowModel) {
        self.model = model
        model.onSettingsChange = { [weak self] in self?.revision += 1 }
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
                    self.refusals[key] = outcome.rejection.map { EditWording.rejection($0) } ?? "Not changed"
                    self.revision += 1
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

/// One page's controls (Spec 10 §11's table).
struct SettingsPageView: View {
    @ObservedObject var observer: SettingsObserver
    let page: SettingsPage

    var settings: MachineSettings { observer.settings ?? MachineSettings() }

    var body: some View {
        switch page {
        case .outputs: OutputsPage(observer: observer)
        case .audioOutputs: AudioOutputsPage(observer: observer)
        case .keyBindings: KeysPage(observer: observer)
        case .media:
            field("Default import folder", key: "defaultImportFolder", text: settings.defaultImportFolder) { .string($0) }
            field("Fallback font", key: "fallbackFont", text: settings.fallbackFont) { .string($0) }
            field("Media root", key: "mediaRoot", text: settings.mediaRoot, asking: { _ in .mediaRoot }) { .string($0) }
        case .startup:
            toggle("Restore last state", key: "restoreLastState", on: settings.restoreLastState)
            row("Snapshots") { Text("At launch and each service, kept by the fixed rule").foregroundColor(Color(nsColor: Palette.dimText)) }
        case .rolesAndLock:
            row("Operator lock") {
                HStack { Button("Lock Now") {}.disabled(true); Button("Set Passcode…") {}.disabled(true); Button("Forgot Passcode…") {}.disabled(true) }
            }
            Text("The operator lock comes in a later build.").foregroundColor(Color(nsColor: Palette.faintText))
            row("Library mode") {
                Picker("", selection: Binding(get: { settings.libraryMode.rawValue }, set: { new in
                    observer.commit("libraryMode", SettingsEdits.machine("libraryMode", .string(new)), asking: .libraryMode)
                })) { Text("Writable").tag("writable"); Text("Read-only").tag("readOnlyMasters") }
                .pickerStyle(.segmented).frame(width: 220)
                .disabled(observer.readOnly != nil)
            }
        case .variables:
            row("Time format") {
                Picker("", selection: Binding(get: { settings.timeFormat }, set: { new in
                    observer.commit("timeFormat", SettingsEdits.machine("timeFormat", .string(new)))
                })) { ForEach(VariableFormat.times, id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented).frame(width: 300)
            }
            field("Time zone", key: "timeZone", text: settings.timeZone) { .string($0) }
            count("Timer slots", key: "timers", value: settings.timers)
            count("Popup slots", key: "popups", value: settings.popups)
        case .tracking:
            toggle("Grade", key: "tracking.grade", on: settings.tracking.grade)
            toggle("Transition", key: "tracking.transition", on: settings.tracking.transition)
            toggle("Audio transition", key: "tracking.audioTransition", on: settings.tracking.audioTransition)
            toggle("Gain", key: "tracking.gain", on: settings.tracking.gain)
            Text("Chase waits for timecode.").foregroundColor(Color(nsColor: Palette.faintText))
        case .thumbnailsAndEngine:
            count("Thumbnail stack", key: "thumbnailStack", value: settings.thumbnailStack, range: 1...99)
            row("Decoder cap for new channels") {
                Picker("", selection: Binding(get: { settings.decoderCapDefault }, set: { new in
                    observer.commit("decoderCapDefault", SettingsEdits.machine("decoderCapDefault", .number(Double(new))))
                })) { Text("2").tag(2); Text("3").tag(3) }.pickerStyle(.segmented).frame(width: 120)
            }
        case .network:
            field("Campus name", key: "campusName", text: settings.campusName) { .string($0) }
            field("OSC in port", key: "network.oscInPort", text: String(settings.network.oscInPort)) { Int($0).map { .number(Double($0)) } ?? .string($0) }
            field("API port", key: "network.apiPort", text: String(settings.network.apiPort)) { Int($0).map { .number(Double($0)) } ?? .string($0) }
        case .commandBar:
            toggle("Command bar", key: "commandBar", on: settings.commandBar)
        }
    }

    // MARK: - Controls

    func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundColor(Color(nsColor: Palette.dimText)).frame(width: 190, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 30)
    }

    /// Spec 10 §11 — "Fields commit on Return or when they lose focus, and a rejected value springs back with the
    /// reason under it."
    func field(_ label: String, key: String, text: String, asking: ((JSONValue) -> SettingsQuestion?)? = nil,
               value: @escaping (String) -> JSONValue) -> some View {
        row(label) {
            VStack(alignment: .leading, spacing: 2) {
                SettingsField(text: text) { typed in
                    let new = value(typed)
                    let question = asking?(new) ?? SettingsAskFirst.machine(key, value: new, settings: settings, facts: observer.facts)
                    observer.commit(key, SettingsEdits.machine(key, new), asking: question)
                }
                if let refusal = observer.refusals[key] { Text(refusal).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.live)) }
            }
        }
    }

    func toggle(_ label: String, key: String, on: Bool) -> some View {
        row(label) {
            Toggle("", isOn: Binding(get: { on }, set: { observer.commit(key, SettingsEdits.machine(key, .bool($0))) })).labelsHidden()
        }
    }

    func count(_ label: String, key: String, value: Int, range: ClosedRange<Int> = 1...16) -> some View {
        row(label) {
            Stepper(String(value), value: Binding(get: { value }, set: { new in
                let question = SettingsAskFirst.machine(key, value: .number(Double(new)), settings: settings, facts: observer.facts)
                observer.commit(key, SettingsEdits.machine(key, .number(Double(new))), asking: question)
            }), in: range)
        }
    }
}

/// A text field that commits on Return or when it loses focus, and shows the document's value otherwise.
struct SettingsField: View {
    let text: String
    let commit: (String) -> Void
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: Binding(get: { draft ?? text }, set: { draft = $0 }))
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 320)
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

/// Spec 10 §11 — the Outputs page: each output's label, device, format, color range and genlock; its default stack
/// and transitions read-only; add, remove and renumber.
struct OutputsPage: View {
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        let outputs = observer.catalog?.outputs ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Menu("Add Output") {
                    ForEach(observer.model.store.devices?.screens ?? [], id: \.device) { screen in
                        Button(screen.name) { observer.commit("add", SettingsEdits.addOutput(screen: screen)) }
                    }
                    ForEach(observer.model.store.devices?.ports ?? [], id: \.device) { port in
                        if let mode = port.modes.first(where: { $0.width == 1920 && $0.height == 1080 && !$0.interlaced }) ?? port.modes.first {
                            Button(port.name) { observer.commit("add", SettingsEdits.addOutput(port: port, format: mode)) }
                        }
                    }
                }
                .frame(width: 140)
                if let refusal = observer.refusals["add"] { Text(refusal).foregroundColor(Color(nsColor: Palette.live)) }
            }
            ForEach(outputs, id: \.uuid) { output in
                OutputRow(observer: observer, output: output, outputs: outputs)
            }
            if outputs.isEmpty { Text("No outputs").foregroundColor(Color(nsColor: Palette.dimText)) }
        }
    }
}

struct OutputRow: View {
    @ObservedObject var observer: SettingsObserver
    let output: Output
    let outputs: [Output]

    var body: some View {
        let key = "output \(output.number)"
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(output.number)").font(.system(size: 13, weight: .semibold))
                SettingsField(text: output.label) { observer.commit(key, SettingsEdits.output(output.number, "label", .string($0))) }
                Spacer()
                Button("Remove…") {
                    observer.commit(key, SettingsEdits.remove(.output, output.number),
                                    asking: SettingsAskFirst.removeOutput(output.number, facts: observer.facts) ?? .outputPresenting(output: output.number, removing: true))
                }
            }
            HStack {
                Text("Device").foregroundColor(Color(nsColor: Palette.dimText)).frame(width: 90, alignment: .leading)
                Picker("", selection: Binding(get: { output.device }, set: { device in
                    let question = observer.facts.presenting.contains(output.number) ? SettingsQuestion.outputPresenting(output: output.number, removing: false) : nil
                    observer.commit(key, SettingsEdits.device(of: output, to: device), asking: question)
                })) {
                    ForEach(devices, id: \.self) { Text($0).tag($0) }
                }.frame(width: 320)
            }
            HStack {
                Text("Color range").foregroundColor(Color(nsColor: Palette.dimText)).frame(width: 90, alignment: .leading)
                Picker("", selection: Binding(get: { output.colorRange.rawValue }, set: { range in
                    let question = SettingsAskFirst.output(output, path: "colorRange", outputs: outputs, value: .string(range), facts: observer.facts)
                    observer.commit(key, SettingsEdits.output(output.number, "colorRange", .string(range)), asking: question)
                })) { Text("Full").tag("full"); Text("Limited").tag("limited") }.pickerStyle(.segmented).frame(width: 180)
            }
            Text("Format \(output.format.width)×\(output.format.height) at \(OutputPacing.words(output.format.rate))\(output.format.interlaced ? ", interlaced" : "") · default stack \(output.defaultStack) · switch \(output.transitions.switch), blackout \(output.transitions.blackout)")
                .font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.faintText))
            if let refusal = observer.refusals[key] { Text(refusal).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.live)) }
        }
        .padding(10)
        .background(Color(nsColor: Palette.raised))
        .cornerRadius(6)
    }

    private var devices: [String] {
        let known = (observer.model.store.devices?.screens.map(\.device) ?? []) + (observer.model.store.devices?.ports.map(\.device) ?? [])
        return known.contains(output.device) ? known : [output.device] + known
    }
}

/// Spec 10 §11 — the Audio outputs page: each one's label, device, channels, delay and fallback.
struct AudioOutputsPage: View {
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(observer.catalog?.audioOutputs ?? [], id: \.uuid) { audio in
                let key = "audio \(audio.number)"
                HStack {
                    Text("\(audio.number)").frame(width: 24)
                    SettingsField(text: audio.label) { observer.commit(key, SettingsEdits.audioOutput(audio.number, "label", .string($0))) }
                    Text("Delay")
                    SettingsField(text: String(audio.delayMs)) { typed in
                        observer.commit(key, SettingsEdits.audioOutput(audio.number, "delayMs", Int(typed).map { .number(Double($0)) } ?? .string(typed)))
                    }.frame(width: 70)
                    Text("ms")
                    if let refusal = observer.refusals[key] { Text(refusal).font(.system(size: 11)).foregroundColor(Color(nsColor: Palette.live)) }
                }
            }
        }
    }
}

/// Spec 10 §11 — the Key bindings page: the table, each row an edit of the keys document.
struct KeysPage: View {
    @ObservedObject var observer: SettingsObserver

    var body: some View {
        let keys = observer.catalog?.keys ?? []
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, binding in
                HStack {
                    Text(binding.key ?? "—").font(.system(size: 12, design: .monospaced)).frame(width: 140, alignment: .leading)
                    Text(CommandText.print(binding.command) ?? binding.command.cmd)
                    Spacer()
                    if binding.device == "keyboard", let key = binding.key {
                        Button("Remove") { observer.commit("keys", SettingsEdits.removeBinding(key: key)) }
                    }
                }
            }
            let others = keys.filter { $0.device != "keyboard" }.count
            if others > 0 {
                Text("\(others) binding\(others == 1 ? "" : "s") of other devices kept as they are until v1.5.").foregroundColor(Color(nsColor: Palette.faintText))
            }
            if let refusal = observer.refusals["keys"] { Text(refusal).foregroundColor(Color(nsColor: Palette.live)) }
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
                Button("Cancel") {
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

/// Spec 10 §4 — "Settings opens on the main window's screen and moves the same way".
@MainActor
final class SettingsWindowController: NSWindowController {
    let observer: SettingsObserver

    init(model: ShowModel) {
        observer = SettingsObserver(model: model)
        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(observer: observer)))
        window.title = "Settings"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 920, height: 640))
        window.appearance = NSAppearance(named: .darkAqua)
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Opens on the screen holding `main`, centered there, on `page` when given.
    func show(on main: NSWindow?, page: SettingsPage? = nil) {
        if let page { observer.page = page }
        if let window, let screen = main?.screen ?? NSScreen.main {
            let frame = screen.visibleFrame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
