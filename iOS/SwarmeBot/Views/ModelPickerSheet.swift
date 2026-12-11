// The model of a remote bot, as the Mac's picker: every engine the server
// has ready, its models, and the effort when the engine offers levels. The
// choice is saved on the engine, so the Mac and the other phones see it too.
import CompanionCore
import SwiftUI

struct ModelPickerSheet: View {
    let session: RemoteSession
    let botId: String

    @State private var filter = ""
    @State private var loading = true
    @State private var loadError: String?
    @Environment(\.dismiss) private var dismiss

    private var bot: Bot? { session.state.bot(botId) }

    /// What the Mac's picker shows: engines that answer and that the user didn't hide.
    private var instances: [Instance] {
        session.instances.filter { $0.pickerVisible != false && $0.snapshot.isAvailable }
    }

    var body: some View {
        NavigationStack {
            List {
                if let bot {
                    effortSection(bot)
                    ForEach(instances) { instance in
                        let options = instance.models.options.filter { filter.isEmpty || $0.label.localizedCaseInsensitiveContains(filter) }
                        if !options.isEmpty {
                            Section {
                                ForEach(options) { option in row(bot, instance, option) }
                            } header: {
                                Text(verbatim: Self.name(of: instance))
                            }
                        }
                    }
                }
            }
            .overlay {
                if instances.isEmpty {
                    if loading {
                        ProgressView()
                    } else {
                        ContentUnavailableView {
                            Label(tr("Nessun motore configurato"), systemImage: "cpu")
                        } description: {
                            if let loadError { Text(verbatim: loadError) }
                        }
                    }
                }
            }
            .searchable(text: $filter, prompt: Text(tr("Cerca modelli")))
            .scrollContentBackground(.hidden)
            .background(Theme.app)
            .navigationTitle(tr("Modello"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Fine")) { dismiss() } } }
            .task {
                loadError = await session.refreshInstances()
                loading = false
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ bot: Bot, _ instance: Instance, _ option: ModelOption) -> some View {
        let current = bot.modelSelection.instanceId == instance.instanceId && bot.modelSelection.model == option.id
        return Button {
            // the effort carries over when the new model accepts it
            let levels = instance.effortLevels(for: option.id)
            let effort = bot.modelSelection.effort.flatMap { levels.contains($0) ? $0 : nil }
            Task { await session.setModel(bot.id, ModelSelection(instanceId: instance.instanceId, model: option.id, effort: effort)) }
            dismiss()
        } label: {
            HStack {
                Text(verbatim: option.label).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                if current { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
            }
        }
    }

    @ViewBuilder
    private func effortSection(_ bot: Bot) -> some View {
        let selection = bot.modelSelection
        if filter.isEmpty, let instance = session.instances.first(where: { $0.instanceId == selection.instanceId }) {
            let levels = instance.effortLevels(for: selection.model)
            if !levels.isEmpty {
                Section {
                    Picker(tr("Effort"), selection: Binding(
                        get: { selection.effort ?? "" },
                        set: { level in
                            Task {
                                await session.setModel(bot.id, ModelSelection(instanceId: selection.instanceId, model: selection.model, effort: level))
                            }
                        }
                    )) {
                        ForEach(levels, id: \.self) { level in Text(verbatim: Self.effortLabel(level)).tag(level) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(tr("Effort"))
                }
            }
        }
    }

    /// The engine's name, except for the OpenAI-compatible server (as on the Mac).
    static func name(of instance: Instance) -> String {
        instance.driverKind == "localEndpoint" ? tr("Server compatibile OpenAI") : instance.displayName ?? instance.driverKind
    }

    static func effortLabel(_ level: String) -> String {
        switch level.lowercased() {
        case "xhigh": return "XHigh"
        case "max": return "Max"
        default: return level.prefix(1).uppercased() + level.dropFirst()
        }
    }
}
