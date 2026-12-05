import CompanionCore
import SwarmeKit
import SwiftUI

/// Routines (scheduled prompts) and webhooks (prompts triggered from
/// outside), in their own window: they are managed, not chatted with.
struct AutomationsView: View {
    @Environment(AppModel.self) private var model
    /// Snapshots: `SWARMEBOT_AUTOMATIONS_TAB=webhooks` opens on the first webhook.
    static let opensOnWebhooks = ProcessInfo.processInfo.environment["SWARMEBOT_AUTOMATIONS_TAB"] == "webhooks"
    @State private var tab = Self.opensOnWebhooks ? 1 : 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text(tr("Routine")).tag(0)
                Text(tr("Webhook")).tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
            .padding(12)
            Divider()
            if tab == 0 { RoutinesView() } else { WebhooksView() }
        }
        .frame(minWidth: 720, minHeight: 480)
        .background(Theme.app)
        .task { await model.refreshAutomations() }
    }
}

// MARK: - Routines

private struct RoutinesView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: RoutineDraft?

    var body: some View {
        HSplitView {
            List {
                ForEach(model.state.routines) { routine in
                    RoutineRow(routine: routine) { editing = RoutineDraft(routine) }
                }
            }
            .frame(minWidth: 380)
            .scrollContentBackground(.hidden)
            .overlay {
                if model.state.routines.isEmpty {
                    ContentUnavailableView(tr("Nessuna routine"), systemImage: "clock", description: Text(tr("Metti i bot su un ritmo: un prompt che parte a orari fissi.")))
                }
            }
            RunsList(runs: model.state.routineRuns.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) })
                .scrollContentBackground(.hidden)
                .frame(minWidth: 280)
        }
        .toolbar {
            Button {
                editing = RoutineDraft(botId: model.visibleBots.first?.id ?? "")
            } label: {
                Label(tr("Nuova routine"), systemImage: "plus")
            }
        }
        .sheet(item: $editing) { draft in RoutineEditor(draft: draft) }
    }
}

private struct RoutineRow: View {
    let routine: Routine
    let edit: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { routine.enabled }, set: { value in Task { await model.setEnabled(routine, value) } }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 3) {
                Text(routine.name).font(.system(size: 13, weight: .medium))
                Text(describe(routine.schedule)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                if let bot = model.state.bot(routine.botId) {
                    Text(verbatim: "→ \(bot.name)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                if let next = routine.nextRunAt, routine.enabled {
                    Text(tr("Prossima: %@", Date(timeIntervalSince1970: next / 1000).appFormatted(date: .abbreviated, time: .shortened)))
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Menu {
                Button(tr("Esegui ora")) { Task { await model.run(routine) } }
                Button(tr("Modifica…"), action: edit)
                Divider()
                Button(tr("Elimina"), role: .destructive) { Task { await model.delete(routine) } }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: edit)
    }

    private func describe(_ schedule: RoutineSchedule) -> String {
        if schedule.type == "once", let at = schedule.at {
            return tr("Una volta, %@", Date(timeIntervalSince1970: at / 1000).appFormatted(date: .abbreviated, time: .shortened))
        }
        if schedule.type == "interval", let every = schedule.every {
            switch schedule.unit {
            case "days": return tr("ogni %@ g", String(every))
            case "hours": return tr("ogni %@ h", String(every))
            default: return tr("ogni %@ min", String(every))
            }
        }
        let days = schedule.weekdays ?? []
        let names = tr("dom lun mar mer gio ven sab").split(separator: " ").map(String.init)
        let label = days.count == 7 ? tr("ogni giorno") : days.sorted().map { names[$0 % 7] }.joined(separator: " ")
        return tr("%@ alle %@", label, schedule.time ?? "?")
    }
}

private struct RunsList: View {
    let runs: [RoutineRun]
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section(tr("Esecuzioni recenti")) {
                ForEach(runs.prefix(80)) { run in
                    HStack(alignment: .top) {
                        Circle().fill(color(run.status)).frame(width: 7, height: 7).padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(run.routineName ?? tr("Webhook")).font(.system(size: 12.5, weight: .medium))
                            Text(label(run)).font(.system(size: 11)).foregroundStyle(.secondary)
                            if let error = run.error { Text(error).font(.system(size: 11)).foregroundStyle(Theme.danger).lineLimit(3) }
                        }
                        Spacer()
                        if run.isActive {
                            Button(tr("Annulla")) { Task { await model.cancel(run) } }.controlSize(.small)
                        } else if let threadId = run.threadId {
                            Button(tr("Apri")) { open(threadId: threadId, botId: run.botId) }.controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func open(threadId: String, botId: String) {
        model.selection = .bot(botId)
        if let task = model.state.bot(botId)?.tasks?.first(where: { $0.threadId == threadId }) {
            Task { await model.switchTask(task) }
        }
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
    }

    private func label(_ run: RoutineRun) -> String {
        let when = (run.startedAt ?? run.scheduledFor ?? run.createdAt).map {
            Date(timeIntervalSince1970: $0 / 1000).appFormatted(date: .abbreviated, time: .shortened)
        } ?? ""
        return "\(run.status) · \(when)"
    }

    private func color(_ status: String) -> Color {
        switch status {
        case "completed": return Theme.success
        case "failed", "missed": return Theme.danger
        case "cancelled": return Theme.tertiary
        default: return Theme.accent
        }
    }
}

struct RoutineDraft: Identifiable {
    var id: String
    var existingId: String?
    var name = ""
    var prompt = ""
    var botId: String
    var enabled = true
    enum Kind: Hashable { case daily, interval, once }
    var kind = Kind.daily
    var at = Date().addingTimeInterval(3600)
    var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    var weekdays: Set<Int> = [1, 2, 3, 4, 5]
    var every = 30
    /// interval: "minutes", "hours" or "days"
    var unit = "minutes"
    var duration = 30
    var sameChat = false

    /// What the engine accepts for an interval: 5 minutes to 7 days.
    var intervalIsValid: Bool {
        let minutes = every * (unit == "days" ? 24 * 60 : unit == "hours" ? 60 : 1)
        return every >= 1 && (5...7 * 24 * 60).contains(minutes)
    }

    init(botId: String) {
        id = UUID().uuidString
        self.botId = botId
    }

    init(_ routine: Routine) {
        id = routine.id
        existingId = routine.id
        name = routine.name
        prompt = routine.prompt
        botId = routine.botId
        enabled = routine.enabled
        switch routine.schedule.type {
        case "once": kind = .once
        case "interval": kind = .interval
        default: kind = .daily
        }
        every = routine.schedule.every ?? every
        unit = routine.schedule.unit ?? "minutes"
        if let at = routine.schedule.at { self.at = Date(timeIntervalSince1970: at / 1000) }
        if let hm = routine.schedule.time?.split(separator: ":"), hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]) {
            time = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? time
        }
        weekdays = Set(routine.schedule.weekdays ?? [])
        duration = routine.durationMinutes ?? 30
        sameChat = routine.sameChat ?? false
    }

    var scheduleIsComplete: Bool {
        switch kind {
        case .once: true
        case .interval: intervalIsValid
        case .daily: !weekdays.isEmpty
        }
    }

    var input: RoutineInput {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let schedule: RoutineSchedule
        switch kind {
        case .once: schedule = .once(at)
        case .interval: schedule = .interval(every: every, unit: unit)
        case .daily: schedule = .daily(String(format: "%02d:%02d", parts.hour ?? 9, parts.minute ?? 0), weekdays: weekdays.sorted())
        }
        var input = RoutineInput(name: name, prompt: prompt, botId: botId, enabled: enabled, schedule: schedule, durationMinutes: duration)
        input.sameChat = sameChat
        return input
    }
}

private struct RoutineEditor: View {
    @State var draft: RoutineDraft
    /// One letter per weekday, Sunday first (the engine's numbering).
    private static var dayLetters: [String] { tr("D L M M G V S").split(separator: " ").map(String.init) }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField(tr("Nome"), text: $draft.name)
            Picker(tr("Bot"), selection: $draft.botId) {
                ForEach(model.visibleBots) { Text($0.name).tag($0.id) }
            }
            Section(tr("Prompt")) {
                PromptEditor(text: $draft.prompt)
            }
            Section {
            Picker(tr("Quando"), selection: $draft.kind) {
                Text(tr("Ripeti")).tag(RoutineDraft.Kind.daily)
                Text(tr("A intervalli")).tag(RoutineDraft.Kind.interval)
                Text(tr("Una volta")).tag(RoutineDraft.Kind.once)
            }
            .pickerStyle(.segmented)
            switch draft.kind {
            case .once:
                DatePicker(tr("Data e ora"), selection: $draft.at)
            case .interval:
                HStack {
                    Stepper(tr("Ogni %@", String(draft.every)), value: $draft.every, in: 1...999)
                    Picker(tr("Unità"), selection: $draft.unit) {
                        Text(tr("minuti")).tag("minutes")
                        Text(tr("ore")).tag("hours")
                        Text(tr("giorni")).tag("days")
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if !draft.intervalIsValid {
                    Text(tr("Da 5 minuti a 7 giorni."))
                        .font(.system(size: 11)).foregroundStyle(Theme.danger)
                }
            case .daily:
                DatePicker(tr("Ora"), selection: $draft.time, displayedComponents: .hourAndMinute)
                HStack {
                    ForEach([1, 2, 3, 4, 5, 6, 0], id: \.self) { day in
                        Toggle(Self.dayLetters[day], isOn: Binding(
                            get: { draft.weekdays.contains(day) },
                            set: { if $0 { draft.weekdays.insert(day) } else { draft.weekdays.remove(day) } }
                        ))
                        .toggleStyle(.button)
                    }
                }
            }
            Stepper(tr("Durata massima: %@ min", String(draft.duration)), value: $draft.duration, in: 5...240, step: 5)
            Toggle(isOn: $draft.sameChat) {
                Text(tr("Output nella stessa chat"))
                Text(tr("Ogni esecuzione continua nell'ultima chat [AUTOMAZIONE] di questa automazione invece di aprirne una nuova."))
            }
            Toggle(tr("Attiva"), isOn: $draft.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 620)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(tr("Annulla")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Salva")) {
                    let input = draft.input
                    let id = draft.existingId
                    Task { await model.save(routine: input, id: id) }
                    dismiss()
                }
                .disabled(draft.name.isEmpty || draft.prompt.isEmpty || draft.botId.isEmpty || !draft.scheduleIsComplete)
            }
        }
    }
}

/// A prompt typed like a note: full width, left-aligned, wrapping lines.
private struct PromptEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 13))
            .scrollContentBackground(.hidden)
            .frame(minHeight: 140)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: Theme.smallRadius).fill(Theme.inset))
            .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius).stroke(Theme.hairline))
            .accessibilityLabel(tr("Prompt"))
    }
}

// MARK: - Webhooks

extension WebhookTrigger {
    /// The bot or channel it speaks to, as the list and the detail name it.
    @MainActor
    func targetName(in model: AppModel) -> String {
        if let groupId {
            return model.state.rooms.first { $0.id == groupId }.map { "# \($0.name)" } ?? "?"
        }
        return botId.flatMap { model.state.bot($0)?.name } ?? "?"
    }
}

private struct WebhooksView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var creating = false

    var body: some View {
        HSplitView {
            List(selection: $selected) {
                ForEach(model.state.webhooks) { webhook in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(webhook.name).font(.system(size: 13, weight: .medium))
                        Text(tr("%@ consegne · %@", String(webhook.deliveryCount ?? 0), webhook.targetName(in: model)))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .tag(webhook.id)
                }
            }
            .frame(minWidth: 240)
            .scrollContentBackground(.hidden)
            .overlay {
                if model.state.webhooks.isEmpty {
                    ContentUnavailableView(tr("Nessun webhook"), systemImage: "link", description: Text(tr("Un URL privato che, quando riceve un POST, dà un compito a un bot o a un canale.")))
                }
            }
            Group {
                if let id = selected, let webhook = model.state.webhooks.first(where: { $0.id == id }) {
                    WebhookDetail(webhook: webhook)
                } else {
                    Text(tr("Seleziona un webhook")).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 460)
        }
        .toolbar {
            Button { creating = true } label: { Label(tr("Nuovo webhook"), systemImage: "plus") }
        }
        .safeAreaInset(edge: .bottom) {
            if let ingress = model.webhookIngress, !ingress.available {
                Text(tr("Ricezione webhook non disponibile: %@", ingress.error ?? tr("porta occupata")))
                    .font(.system(size: 11.5)).foregroundStyle(Theme.warning).padding(8)
            }
        }
        .onChange(of: model.state.webhooks.first?.id) {
            if AutomationsView.opensOnWebhooks, selected == nil { selected = model.state.webhooks.first?.id }
        }
        .onAppear {
            if AutomationsView.opensOnWebhooks, selected == nil { selected = model.state.webhooks.first?.id }
        }
        .sheet(isPresented: $creating) {
            // the detail shows the address and the key: open it on the new hook
            WebhookCreator { selected = $0 }
        }
    }
}

private struct WebhookDetail: View {
    let webhook: WebhookTrigger
    @Environment(AppModel.self) private var model

    var body: some View {
        let attempts = model.state.webhookAttempts.filter { $0.webhookId == webhook.id }.sorted { $0.receivedAt > $1.receivedAt }
        Form {
            Section {
                Toggle(tr("Attivo"), isOn: Binding(get: { webhook.enabled }, set: { v in Task { await model.update(webhook, ["enabled": v]) } }))
                LabeledContent(webhook.groupId == nil ? tr("Bot") : tr("Canale"), value: webhook.targetName(in: model))
                LabeledContent(tr("Prompt")) { Text(webhook.prompt).textSelection(.enabled) }
                if let types = webhook.eventTypes, !types.isEmpty {
                    LabeledContent(tr("Tipi di evento")) { Text(verbatim: types.joined(separator: ", ")).textSelection(.enabled) }
                }
                if webhook.verificationPending == true {
                    Text(tr("In attesa del primo evento di verifica.")).foregroundStyle(Theme.warning)
                }
            }
            WebhookCallSection(webhook: webhook)
            Section {
                HStack {
                    Button(tr("Invia test")) { Task { await model.test(webhook) } }
                    Button(tr("Ruota chiave")) { Task { _ = await model.rotate(webhook) } }
                    Spacer()
                    Button(tr("Elimina"), role: .destructive) { Task { await model.delete(webhook) } }
                }
            }
            Section(tr("Consegne recenti")) {
                if attempts.isEmpty { Text(tr("Nessuna")).foregroundStyle(.secondary) }
                ForEach(attempts.prefix(30)) { attempt in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(attempt.outcome).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(attempt.outcome == "rejected" ? Theme.danger : Theme.ink)
                            Text(attempt.eventName ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            Text(Date(timeIntervalSince1970: attempt.receivedAt / 1000).appFormatted(date: .omitted, time: .shortened))
                                .font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                        if let preview = attempt.preview ?? attempt.reason {
                            Text(preview).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// How to call the hook: where it lives, its URL, its API key and a sample
/// request. Read from the engine, which keeps the secret (0600) for this page.
private struct WebhookCallSection: View {
    let webhook: WebhookTrigger
    @Environment(AppModel.self) private var model
    @State private var info: WebhookCredentialInfo?
    @State private var loaded = false
    @State private var revealed = false

    var body: some View {
        Section {
            if let info, let endpoint = info.credential?.endpointUrl {
                let secret = info.credential?.secret
                LabeledContent(tr("Dove")) { Text(location(info.ingress)).multilineTextAlignment(.trailing) }
                if let warning = warning(info.ingress) {
                    Text(warning).font(.system(size: 11.5)).foregroundStyle(Theme.warning)
                }
                CopyRow(label: tr("URL"), shown: endpoint, value: endpoint)
                if let secret {
                    CopyRow(label: tr("API key"), shown: revealed ? secret : masked(secret), value: secret) {
                        Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                            .help(revealed ? tr("Nascondi") : tr("Mostra"))
                    }
                    Text(tr("Mandala nell'header Authorization: Bearer <API key> (o X-Swarme-Secret). In alternativa, l'URL privato la contiene già:"))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if let url = info.credential?.url {
                        CopyRow(label: tr("URL privato"), shown: revealed ? url : endpoint + "/" + masked(secret), value: url)
                    }
                } else {
                    LabeledContent(tr("API key")) {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(tr("Non disponibile: questo webhook è stato creato prima che il motore conservasse la chiave."))
                                .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            Button(tr("Genera una nuova chiave")) { Task { _ = await model.rotate(webhook) } }.controlSize(.small)
                        }
                    }
                }
                CodeBlock(title: tr("Payload di esempio"), code: WebhookExample.payload(webhook))
                CodeBlock(title: tr("Richiesta di esempio"),
                          code: WebhookExample.curl(webhook, endpointUrl: endpoint, secret: revealed ? secret : secret.map(masked)),
                          copy: WebhookExample.curl(webhook, endpointUrl: endpoint, secret: secret))
                Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
            } else if loaded {
                Text(tr("Non riesco a leggere l'indirizzo del webhook da %@.", model.engineName)).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        } header: {
            Text(tr("Come chiamarlo"))
        }
        // a rotation changes updatedAt (frame `webhook`): read the new key
        .task(id: "\(webhook.id)-\(webhook.updatedAt ?? 0)") {
            info = await model.credential(of: webhook)
            loaded = true
        }
        .onChange(of: webhook.id) { revealed = false }
    }

    private var hint: String {
        var text = tr("Il corpo può essere qualunque JSON: il bot lo riceve come dati, sotto il compito configurato.")
        if webhook.eventTypes?.isEmpty == false {
            text += " " + tr("Questo webhook accetta solo i tipi di evento elencati, letti dall'header X-Webhook-Event (o X-GitHub-Event).")
        }
        text += " " + tr("Un header Idempotency-Key univoco evita di eseguire due volte la stessa consegna.")
        return text
    }

    private func masked(_ secret: String) -> String { String(secret.prefix(9)) + String(repeating: "•", count: 12) }

    private func location(_ ingress: WebhookIngress?) -> String {
        if model.isRemote { return tr("Server SwarmeBot %@", model.engineName) }
        return tr("Questo Mac (solo in locale)")
    }

    private func warning(_ ingress: WebhookIngress?) -> String? {
        if let ingress, !ingress.available { return tr("Ricezione webhook non disponibile: %@", ingress.error ?? tr("porta occupata")) }
        if ingress?.baseUrl?.hasPrefix("unix:") == true {
            return tr("%@ non ha un indirizzo pubblico per i webhook: configuralo, poi rigenera il segreto dal pannello Automazioni.", model.engineName)
        }
        if !model.isRemote {
            return tr("L'indirizzo risponde solo su questo Mac: per riceverlo da fuori serve un tunnel, oppure crea il webhook su un server SwarmeBot.")
        }
        return nil
    }
}

/// A label, a monospaced value and a copy button (plus any extra control).
private struct CopyRow<Extra: View>: View {
    let label: String
    let shown: String
    let value: String
    @ViewBuilder var extra: () -> Extra

    init(label: String, shown: String, value: String, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
        self.label = label
        self.shown = shown
        self.value = value
        self.extra = extra
    }

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                Text(verbatim: shown).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(2).truncationMode(.middle).multilineTextAlignment(.trailing)
                extra()
                CopyButton(value: value)
            }
        }
    }
}

private struct CopyButton: View {
    let value: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .help(tr("Copia"))
    }
}

/// A titled block of monospaced text with a copy button.
private struct CodeBlock: View {
    let title: String
    let code: String
    /// What the button copies, when it differs from what is shown (a masked key).
    var copy: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                CopyButton(value: copy ?? code)
            }
            Text(verbatim: code)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: Theme.smallRadius).fill(Theme.inset))
                .overlay(RoundedRectangle(cornerRadius: Theme.smallRadius).stroke(Theme.hairline))
        }
    }
}

private struct WebhookCreator: View {
    let created: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var prompt = ""
    @State private var toChannel = false
    @State private var botId = ""
    @State private var groupId = ""
    @State private var events = ""

    /// Channels that live on this engine: a mirror is written where it lives, a bot⇄bot channel has no human.
    private var channels: [Room] { model.state.rooms.filter { $0.guest == nil && $0.dm != true } }

    var body: some View {
        Form {
            TextField(tr("Nome"), text: $name)
            Picker(tr("Destinazione"), selection: $toChannel) {
                Text(tr("Bot")).tag(false)
                Text(tr("Canale")).tag(true)
            }
            .pickerStyle(.segmented)
            if toChannel {
                if channels.isEmpty {
                    Text(tr("Nessun canale su %@: creane uno dalla barra laterale.", model.engineName)).foregroundStyle(.secondary)
                } else {
                    Picker(tr("Canale"), selection: $groupId) { ForEach(channels) { Text(verbatim: "# \($0.name)").tag($0.id) } }
                }
                Text(tr("La consegna arriva nel canale come un messaggio: rispondono i membri nominati con @ nel compito, altrimenti chi risponde di solito nel canale (tutti, se il canale risponde solo alle menzioni)."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Picker(tr("Bot"), selection: $botId) { ForEach(model.visibleBots) { Text($0.name).tag($0.id) } }
            }
            Section {
                PromptEditor(text: $prompt)
            } header: {
                Text(tr("Compito (il payload ricevuto viene aggiunto sotto)"))
            }
            Section {
                TextField(tr("Tipi di evento (facoltativo, separati da virgola)"), text: $events)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 540)
        .onAppear {
            botId = model.visibleBots.first?.id ?? ""
            groupId = channels.first?.id ?? ""
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(tr("Annulla")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Crea")) {
                    let types = events.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    var input = WebhookInput(name: name, prompt: prompt, botId: toChannel ? "" : botId, enabled: true, eventTypes: types)
                    if toChannel { input.groupId = groupId }
                    Task {
                        if let webhook = await model.create(webhook: input) { created(webhook.id) }
                    }
                    dismiss()
                }
                .disabled(name.isEmpty || prompt.isEmpty || (toChannel ? groupId.isEmpty : botId.isEmpty))
            }
        }
    }
}
