import AppKit
import CompanionCore
import SwarmeKit
import SwiftUI
import UniformTypeIdentifiers

/// The pill at the bottom: text, the model, send or stop.
///
/// ⏎ sends and ⇧⏎ is a newline, which `TextEditor` cannot tell apart, hence
/// the `NSTextView` underneath. Drafts are kept per thread for the session,
/// so switching chats does not throw away a half-written message.
struct ComposerView: View {
    let threadId: String
    /// A drop on the chat around the composer, taken here and cleared.
    @Binding var drop: ChatDrop?
    /// Files or images are being dragged over the chat (the field included).
    @Binding var dropTargeted: Bool
    @Environment(AppModel.self) private var model
    @State private var drafts: [String: String] = [:]
    @State private var attachments: [String: [ComposerAttachment]] = [:]
    /// Bots picked from the `@` list of a bot's chat, per thread: two bots may share a name.
    @State private var pickedTags: [String: Set<String>] = [:]
    /// One 20 pt line: taller, the field outgrows the bottom-aligned buttons
    /// and its first line rides above the "+".
    @State private var height: CGFloat = 20
    /// Bumped to put the caret in the text field.
    @State private var focusRequest = 0
    /// The server path being edited, for a bot on a remote engine.
    @State private var remoteFolder: String?
    /// Pastes longer than this become a chip, like the web composer.
    private let pasteChipThreshold = 1200

    var body: some View {
        let draft = Binding(
            get: { drafts[threadId] ?? "" },
            set: { drafts[threadId] = $0 }
        )
        VStack(alignment: .leading, spacing: 8) {
            if let candidates = mentionCandidates, !candidates.isEmpty {
                MentionList(candidates: candidates, serverName: { id in model.remoteEngines.first { $0.id == id }?.name }) {
                    if case let .target(target) = $0 { pickedTags[threadId, default: []].insert(target.id) }
                    insertMention($0.name)
                }
            }
            if let candidates = skillCandidates, !candidates.isEmpty {
                SkillSuggestionList(skills: candidates) { insertSkill($0) }
            }
            PendingApprovalSlot(threadId: threadId)
            let pluginChips = PluginHost.shared.composerChips(ChatContext.current(model))
            if !(attachments[threadId] ?? []).isEmpty || !pluginChips.isEmpty {
                AttachmentChips(items: attachments[threadId] ?? [], extra: pluginChips) { id in
                    attachments[threadId]?.removeAll { $0.id == id }
                }
            }
            // `rounded-full`, `raised/70`, 1 pt `hairline/30`, 6 / 16 / 8.
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: pickFiles) {
                    Image(systemName: "plus").font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(CircleButtonStyle(fill: .clear, hoverFill: Theme.raised, ink: Theme.secondary))
                .help(tr("Allega file o immagini (oppure trascinali qui, o incolla)"))
                ComposerTextView(
                    text: draft, height: $height, placeholder: placeholder, focusRequest: focusRequest, onSubmit: submit,
                    onPasteImage: { addImage($0, name: tr("Immagine incollata")) },
                    onPasteFiles: { $0.forEach(addFile) },
                    onDropAttachments: { files, image in
                        files.forEach(addFile)
                        if let image { addImage(image, name: tr("Immagine")) }
                    },
                    onDragTargeted: { dropTargeted = $0 },
                    onLongPaste: { text in
                        guard text.utf8.count > pasteChipThreshold else { return false }
                        add(.init(name: tr("Testo incollato"), kind: .paste(text)))
                        return true
                    }
                )
                    .frame(height: min(max(height, 20), 160))
                    // 20 + 2 × 6 = the 32 pt buttons, so one line sits on their centre
                    .padding(.vertical, 6)
                if workingHere {
                    Button {
                        Task { await model.interrupt() }
                    } label: {
                        Image(systemName: "stop.fill").font(.system(size: 12))
                    }
                    // red, so a running turn is obvious from the composer alone
                    .buttonStyle(CircleButtonStyle(fill: Theme.danger, hoverFill: Theme.danger, ink: Theme.dangerInk, brighten: true))
                    .help(tr("Interrompi (⌘.)"))
                }
                if canSend {
                    Button(action: submit) {
                        Image(systemName: busy ? "clock" : "arrow.up")
                            .font(.system(size: busy ? 14 : 15, weight: busy ? .regular : .semibold))
                    }
                    .buttonStyle(busy ? CircleButtonStyle(fill: Theme.raised, hoverFill: Theme.raisedHover, ink: Theme.secondary)
                                      : CircleButtonStyle(fill: Theme.accent, hoverFill: Theme.accent, ink: Theme.accentInk, brighten: true))
                    .help(busy ? tr("Accoda il messaggio: parte quando il turno finisce") : tr("Invia (⏎)"))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .animation(Theme.quick, value: canSend)
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(Capsule().fill(Theme.raised.opacity(0.7)))
            // a click anywhere on the pill, not only on the line of text, starts typing
            .contentShape(Capsule())
            .onTapGesture { focusRequest += 1 }
            .overlay(
                Capsule().stroke(dropTargeted ? Theme.accent : Theme.hairline.opacity(0.3), lineWidth: dropTargeted ? 2 : 1)
            )
            .contextMenu {
                Button(tr("Allega file o immagini…"), action: pickFiles)
            }
            .onChange(of: drop) { _, dropped in
                guard let dropped else { return }
                drop = nil
                take(dropped.providers)
            }
            let queued = model.visibleTranscript(threadId).filter { $0.queued == true }.count
            if queued > 0 || (busy && canSend) {
                HStack {
                    if queued > 0 { Label(tr("%@ in coda", String(queued)), systemImage: "clock").font(.system(size: 11.5)).foregroundStyle(Theme.secondary) }
                    Spacer()
                    if workingHere && canSend { Button(tr("Correggi la rotta")) { submit(steering: true) }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(Theme.accent) }
                }.padding(.horizontal, 10)
            }
            if let bot = model.selectedBot {
                ComposerActions {
                    ModelPickerButton(bot: bot)
                    let folder = workingFolder(bot)
                    // a server's folder cannot be checked, or picked, from this Mac
                    let missing = !model.isRemote && !folderExists(folder)
                    Button(action: { model.isRemote ? (remoteFolder = folder) : pickWorkingFolder(bot) }) {
                        HStack(spacing: 6) {
                            Image(systemName: missing ? "exclamationmark.triangle.fill" : "folder").font(.system(size: 12))
                            Text(chipText((folder as NSString).lastPathComponent, 28))
                                .font(.system(size: Theme.uiSize, weight: .medium))
                        }
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, 1)
                        .foregroundStyle(missing ? Theme.warning : Theme.secondary)
                    }
                    .buttonStyle(ChipButtonStyle(filled: true, size: Theme.uiSize))
                    .help(missing ? tr("La cartella %@ non esiste più: clicca per sceglierne un'altra", folder)
                          : model.isRemote ? tr("Cartella di lavoro sul server: %@", folder) : tr("Cartella di lavoro: %@", folder))
                    .popover(isPresented: Binding(get: { remoteFolder != nil }, set: { if !$0 { remoteFolder = nil } })) {
                        RemoteFolderEditor(path: remoteFolder ?? folder) { path in
                            remoteFolder = nil
                            Task { await model.setWorkingFolder(path) }
                        }
                    }
                    ForEach(Array(PluginHost.shared.composerAccessories(chat(for: bot)).enumerated()), id: \.offset) { $0.element }
                    LibraryChip(bot: bot)
                    ConnectorsChip(bot: bot)
                    SkillsChip(bot: bot)
                }
                .pluginsFollowing(chat(for: bot))
            } else if let room = model.selectedRoom {
                // a channel has no chips of its own: only what a plugin puts there (Code mode, on)
                let context = ChatContext.current(model)
                let accessories = PluginHost.shared.composerAccessories(context)
                if !accessories.isEmpty {
                    ComposerActions {
                        ForEach(Array(accessories.enumerated()), id: \.offset) { $0.element }
                    }
                    .pluginsFollowing(context)
                    .id(room.id)
                }
            }
        }
    }

    /// What the plugins are asked about: this bot's chat, in the folder the chip above shows.
    private func chat(for bot: Bot) -> ChatContext {
        ChatContext(model: model, bot: bot, room: nil, threadId: bot.threadId, folder: workingFolder(bot), isBusy: model.isBusy(bot))
    }

    /// Busy anywhere: a message waits for the turn to end (the engine queues it).
    private var busy: Bool {
        if let bot = model.selectedBot { return model.isBusy(bot) }
        return model.selectedRoom?.busyBotId != nil
    }

    /// Busy in this conversation: only then can it be stopped or steered from here.
    private var workingHere: Bool {
        if let bot = model.selectedBot { return model.isWorkingHere(bot) }
        return model.selectedRoom?.busyBotId != nil
    }

    private var placeholder: String {
        if let bot = model.selectedBot {
            let elsewhere = model.workingElsewhere(bot)
            if elsewhere.busy, let channel = elsewhere.channel {
                return tr("%@ sta lavorando in #%@ — il messaggio parte quando ha finito", bot.name, channel)
            }
            if elsewhere.busy { return tr("%@ sta lavorando in un'altra chat — il messaggio parte quando ha finito", bot.name) }
        }
        if busy, let bot = model.selectedBot { return tr("%@ sta lavorando — invia quando il turno finisce", bot.name) }
        if let bot = model.selectedBot { return tr("Scrivi a %@ — @nome per passare la chat a un altro bot", bot.name) }
        if let room = model.selectedRoom { return tr("Scrivi in #%@ — @nome per chiamare un bot", room.name) }
        return tr("Scrivi…")
    }

    private var canSend: Bool {
        !(drafts[threadId] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(attachments[threadId] ?? []).isEmpty
    }

    private func submit() { submit(steering: false) }

    private func submit(steering: Bool) {
        let text = drafts[threadId] ?? ""
        let pending = attachments[threadId] ?? []
        guard canSend else { return }
        if pending.contains(where: { if case .image = $0.kind { return true } else { return false } }), !model.selectedAcceptsImages {
            model.lastError = tr("Il motore di questa chat non legge immagini: rimuovile o cambia modello.")
            return
        }
        if let refused = unreadableForEndpoint(pending) {
            model.lastError = tr("Il server compatibile OpenAI riceve i file come testo: %@ non si può leggere. Allega testo, codice, CSV, JSON, Markdown, PDF o immagini.", refused)
            return
        }
        if model.selectedBot != nil && !steering {
            let tagged = BotTagging.mentioned(in: text, among: model.tagTargets, preferred: pickedTags[threadId] ?? [])
            if !tagged.isEmpty {
                if let busyTarget = tagged.first(where: model.isBusy) {
                    model.lastError = tr("%@ sta lavorando: riprova quando il turno finisce", busyTarget.bot.name)
                    return
                }
                // past every check: a plugin adds what it holds (and lets go of it) only for a message that goes
                let outgoing = PluginHost.shared.outgoingText(text, ChatContext.current(model))
                drafts[threadId] = ""
                attachments[threadId] = []
                pickedTags[threadId] = nil
                Task { await model.sendTagged(outgoing, attachments: pending, to: tagged) }
                return
            }
        }
        let outgoing = PluginHost.shared.outgoingText(text, ChatContext.current(model))
        drafts[threadId] = ""
        attachments[threadId] = []
        pickedTags[threadId] = nil
        Task {
            if steering { await model.steer(outgoing, attachments: pending) }
            else if pending.isEmpty { await model.send(outgoing) } else { await model.send(outgoing, attachments: pending) }
        }
    }

    /// An HTTP model has no filesystem: the harness inlines text and PDF
    /// text, so a folder or a binary file would arrive as a bare name.
    private func unreadableForEndpoint(_ pending: [ComposerAttachment]) -> String? {
        guard let bot = model.selectedBot, model.instance(bot.modelSelection.instanceId)?.driverKind == "localEndpoint" else { return nil }
        for attachment in pending {
            guard case let .file(path) = attachment.kind else { continue }
            if !Self.isTextLike(URL(fileURLWithPath: path)) { return attachment.name }
        }
        return nil
    }

    static func isTextLike(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
        if let type = UTType(filenameExtension: url.pathExtension) {
            if type.conforms(to: .pdf) || type.conforms(to: .text) || type.conforms(to: .sourceCode)
                || type.conforms(to: .json) || type.conforms(to: .xml) || type.conforms(to: .commaSeparatedText) { return true }
            if type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .archive)
                || type.conforms(to: .executable) { return false }
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 8192)) ?? Data()
        return !head.contains(0) && String(data: head, encoding: .utf8) != nil
    }

    private func add(_ attachment: ComposerAttachment) {
        attachments[threadId, default: []].append(attachment)
    }

    // MARK: Files

    /// Task folder, else the bot default, else the home directory.
    private func workingFolder(_ bot: Bot) -> String {
        if let cwd = bot.tasks?.first(where: { $0.threadId == bot.threadId })?.cwd, !cwd.isEmpty { return cwd }
        if let cwd = bot.cwd, !cwd.isEmpty { return cwd }
        // on a server the engine picks its own default; this Mac's home means nothing there
        return model.isRemote ? "~" : FileManager.default.homeDirectoryForCurrentUser.path
    }

    private func folderExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func pickWorkingFolder(_ bot: Bot) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = tr("Scegli")
        panel.message = tr("Cartella di lavoro")
        let current = URL(fileURLWithPath: workingFolder(bot), isDirectory: true)
        if FileManager.default.fileExists(atPath: current.path) { panel.directoryURL = current }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.setWorkingFolder(url.path) }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(addFile)
    }

    /// Images go up as attachments the engine can see; anything else is
    /// passed by path, which every engine here can open itself.
    private func addFile(_ url: URL) {
        // a plugin may take it (a file inside the repository becomes a reference, not an upload)
        if PluginHost.shared.unclaimedFiles([url], ChatContext.current(model)).isEmpty { return }
        let type = UTType(filenameExtension: url.pathExtension)
        // any image macOS reads (HEIC, TIFF…) goes up converted, so the bot sees it on a server too
        if let type, type.conforms(to: .image), let data = try? Data(contentsOf: url),
           let image = ComposerImage.normalize(data, type: type) {
            add(.init(name: url.lastPathComponent, kind: .image(image.data, mime: image.mime)))
        } else if model.isRemote {
            // a file goes by path, and this Mac's paths do not exist on the server
            model.lastError = tr("Su un server remoto si allegano solo immagini: copia %@ sul server e indica il percorso nel messaggio", url.lastPathComponent)
        } else {
            add(.init(name: url.lastPathComponent, kind: .file(url.path)))
        }
    }

    /// An image without a file (pasted, or dragged from a browser or Preview).
    private func addImage(_ data: Data, name: String) {
        guard let image = ComposerImage.normalize(data) else {
            model.lastError = tr("Immagine non leggibile o più grande di 10 MB")
            return
        }
        add(.init(name: name, kind: .image(image.data, mime: image.mime)))
    }

    /// Files first; else the image, in the first type a supported engine
    /// takes as is, or any image type to convert.
    private func take(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { addFile(url) }
                }
                continue
            }
            let types = provider.registeredTypeIdentifiers.compactMap(UTType.init).filter { $0.conforms(to: .image) }
            guard let type = types.first(where: { ComposerImage.mime($0) != nil }) ?? types.first else { continue }
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                guard let data else { return }
                DispatchQueue.main.async { addImage(data, name: tr("Immagine")) }
            }
        }
    }

    // MARK: Mentions

    /// Room members matching the `@word` being typed at the end of the draft.
    /// Members of the room, guests from servers included.
    private var mentionCandidates: [MentionCandidate]? {
        let text = drafts[threadId] ?? ""
        guard model.selectedRoom != nil || model.selectedBot != nil, let at = text.lastIndex(of: "@") else { return nil }
        if at > text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
        let partial = text[text.index(after: at)...]
        guard !partial.contains(where: \.isWhitespace) else { return nil }
        let members: [MentionCandidate]
        if let room = model.selectedRoom {
            members = room.memberIds.compactMap { model.state.bot($0) }.map(MentionCandidate.bot)
                + (room.guests ?? []).map(MentionCandidate.guest)
        } else {
            // a bot's chat: any other bot, on this Mac or a server, can be handed the conversation
            members = model.tagTargets.map(MentionCandidate.target)
        }
        return members.filter { partial.isEmpty || $0.name.localizedCaseInsensitiveContains(partial) }
    }

    private func insertMention(_ name: String) {
        var text = drafts[threadId] ?? ""
        guard let at = text.lastIndex(of: "@") else { return }
        text.replaceSubrange(at..., with: "@\(name) ")
        drafts[threadId] = text
    }
}

// MARK: Skills

extension ComposerView {
    /// The bot's skills matching the `/word` being typed at the end of the
    /// draft. A `/` inside a path (`/tmp/x`) is not a call and offers nothing.
    var skillCandidates: [Skill]? {
        guard let bot = model.selectedBot else { return nil }
        let text = drafts[threadId] ?? ""
        guard let slash = text.lastIndex(of: "/") else { return nil }
        if slash > text.startIndex, !text[text.index(before: slash)].isWhitespace, text[text.index(before: slash)] != "(" { return nil }
        let partial = text[text.index(after: slash)...]
        guard !partial.contains(where: { $0.isWhitespace || $0 == "/" }) else { return nil }
        let skills = model.assignedSkills(bot).filter { partial.isEmpty || $0.id.hasPrefix(partial.lowercased()) }
        // a finished name needs no list
        return skills.count == 1 && skills[0].id == partial ? nil : skills
    }

    func insertSkill(_ skill: Skill) {
        var text = drafts[threadId] ?? ""
        guard let slash = text.lastIndex(of: "/") else { return }
        text.replaceSubrange(slash..., with: "/\(skill.id) ")
        drafts[threadId] = text
    }
}

private struct SkillSuggestionList: View {
    let skills: [Skill]
    let pick: (Skill) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(skills.prefix(6)) { skill in
                Button {
                    pick(skill)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: skill.hasScripts ? "terminal" : "wand.and.stars")
                            .font(.system(size: 12)).foregroundStyle(Theme.secondary).frame(width: 20)
                        Text(verbatim: "/\(skill.id)").font(.system(size: 13.5, weight: .medium, design: .monospaced)).foregroundStyle(Theme.ink)
                        Text(skill.description).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .hoverHighlight(radius: 6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .frame(maxWidth: 520, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairline.opacity(0.4)))
        .shadow(color: Theme.shadow.opacity(0.35), radius: 12, y: 8)
    }
}

/// Someone an `@` can call in a room: one of its bots, or a guest from a server.
private enum MentionCandidate: Identifiable {
    case bot(Bot)
    case guest(RoomGuest)
    /// From a bot's chat: a bot to hand the conversation to.
    case target(TagTarget)

    var id: String {
        switch self {
        case let .bot(bot): return bot.id
        case let .guest(guest): return guest.memberId
        case let .target(target): return target.id
        }
    }

    var name: String {
        switch self {
        case let .bot(bot): return bot.name
        case let .guest(guest): return guest.name
        case let .target(target): return target.bot.name
        }
    }
}

private struct MentionList: View {
    let candidates: [MentionCandidate]
    /// A guest's server, by id.
    let serverName: (String) -> String?
    let pick: (MentionCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(candidates.prefix(6)) { candidate in
                Button {
                    pick(candidate)
                } label: {
                    HStack(spacing: 8) {
                        switch candidate {
                        case let .bot(bot):
                            BotAvatar(bot: bot, size: 24, animated: false)
                            Text(bot.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                            Text(bot.title.isEmpty ? tr("Agente") : bot.title).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        case let .guest(guest):
                            SwarmeAvatar(color: guest.color, size: 24, state: .idle, animated: false)
                            Text(guest.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                            Text(serverName(guest.peerId) ?? tr("server")).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        case let .target(target):
                            BotAvatar(bot: target.bot, size: 24, animated: false)
                            Text(target.bot.name).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                            Text(target.bot.title.isEmpty ? target.engineName : "\(target.bot.title) · \(target.engineName)")
                                .font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .hoverHighlight(radius: 6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .frame(width: 288)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.hairline.opacity(0.4)))
        .shadow(color: Theme.shadow.opacity(0.35), radius: 12, y: 8)
    }
}

private struct AttachmentChips: View {
    let items: [ComposerAttachment]
    /// What plugins put in the same row (the files a message refers to).
    var extra: [PluginView] = []
    let remove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(extra.enumerated()), id: \.offset) { $0.element }
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        preview(item)
                        Text(item.name).font(.system(size: 11.5)).foregroundStyle(Theme.ink).lineLimit(1)
                        Button { remove(item.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.inset))
                }
            }
            .padding(.horizontal, 10)
        }
    }

    @ViewBuilder
    private func preview(_ item: ComposerAttachment) -> some View {
        switch item.kind {
        case let .image(data, _):
            if let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        case .file:
            Image(systemName: "doc").foregroundStyle(Theme.secondary)
        case .paste:
            Image(systemName: "text.alignleft").foregroundStyle(Theme.secondary)
        }
    }
}

/// 32 pt circle: send (accent, white arrow, `brightness-110` on hover),
/// queued (raised + clock), stop (clear, raised on hover).
private struct CircleButtonStyle: ButtonStyle {
    let fill: Color
    let hoverFill: Color
    let ink: Color
    var brighten = false

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, style: self)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        let style: CircleButtonStyle
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(style.ink)
                .frame(width: 32, height: 32)
                .background(Circle().fill(hovering ? style.hoverFill : style.fill))
                .brightness(style.brighten && hovering ? 0.1 : 0)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
        }
    }
}

/// Its own view so that only it, not the whole composer, re-reads the
/// transcript when a message lands.
private struct PendingApprovalSlot: View {
    let threadId: String
    @Environment(AppModel.self) private var model

    var body: some View {
        let pending = model.visibleTranscript(threadId).suffix(60).compactMap { message -> OptionCard? in
            guard message.kind == .options, let card = message.card, card.isPermission, card.isPending else { return nil }
            return card
        }
        if let last = pending.last {
            PendingApprovalPanel(card: last, count: pending.count, threadId: threadId)
        }
    }
}

/// `PendingApproval.tsx`: the live permission request, answered here.
/// ⏎ allows once, ⎋ denies — the same keys as the web app.
private struct PendingApprovalPanel: View {
    let card: OptionCard
    let count: Int
    let threadId: String
    @Environment(AppModel.self) private var model
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(tr("RICHIESTA IN ATTESA"))
                        .font(.system(size: 11))
                        .tracking(1.98)
                        .foregroundStyle(Theme.secondary)
                    if count > 1 {
                        Text(verbatim: "\(count)")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(Theme.raised))
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(card.title).font(.system(size: 13)).foregroundStyle(Theme.ink).lineLimit(2)
                    if let tool = card.tool {
                        Text(tool).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.secondary)
                    }
                }
                if !card.subtitle.isEmpty {
                    ScrollView {
                        Text(card.subtitle)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.raised.opacity(0.4))
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline.opacity(0.5)).frame(height: 1) }
            HStack(spacing: 8) {
                Spacer()
                Button(tr("Interrompi turno")) { Task { await model.interrupt() } }
                    .buttonStyle(ApprovalButtonStyle(kind: .plain))
                Button(tr("Nega")) { answer("Deny") }
                    .buttonStyle(ApprovalButtonStyle(kind: .danger))
                    .keyboardShortcut(.escape, modifiers: [])
                if card.allowKey != nil {
                    Button(tr("Consenti sempre")) {
                        sending = true
                        Task {
                            await model.alwaysAllow(threadId: threadId, card: card)
                            sending = false
                        }
                    }
                    .buttonStyle(ApprovalButtonStyle(kind: .outline))
                    .help(card.allowKey ?? "")
                }
                Button(tr("Consenti una volta")) { answer("Allow") }
                    .buttonStyle(ApprovalButtonStyle(kind: .primary))
                    .keyboardShortcut(.return, modifiers: [])
            }
            .padding(8)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous).stroke(Theme.accent.opacity(0.4)))
        .disabled(sending)
    }

    private func answer(_ choice: String) {
        sending = true
        Task {
            await model.answer(threadId: threadId, card: card, choice: choice)
            sending = false
        }
    }
}

struct ApprovalButtonStyle: ButtonStyle {
    enum Kind { case plain, danger, outline, primary }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration, kind: kind)
    }

    private struct StyleBody: View {
        let configuration: Configuration
        let kind: Kind
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 13.5, weight: kind == .primary ? .medium : .regular))
                .foregroundStyle(ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Capsule().fill(fill))
                .overlay(Capsule().stroke(stroke, lineWidth: 1))
                .brightness(kind == .primary && hovering ? 0.1 : 0)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
        }

        private var ink: Color {
            switch kind {
            case .plain: return hovering ? Theme.ink : Theme.secondary
            case .danger: return Theme.danger
            case .outline: return Theme.ink
            case .primary: return Theme.accentInk
            }
        }
        private var fill: Color {
            switch kind {
            case .plain, .outline: return hovering ? Theme.raised : .clear
            case .danger: return hovering ? Theme.danger.opacity(0.1) : .clear
            case .primary: return Theme.accent
            }
        }
        private var stroke: Color {
            switch kind {
            case .plain, .primary: return .clear
            case .danger: return Theme.danger.opacity(0.4)
            case .outline: return Theme.hairline.opacity(0.5)
            }
        }
    }
}

/// An `NSTextView` that sends on ⏎ and breaks the line on ⇧⏎, growing with
/// its content up to the cap the caller sets.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let placeholder: String
    /// A new value puts the caret in the field.
    var focusRequest = 0
    let onSubmit: () -> Void
    /// Image bytes as pasted; the caller converts them.
    var onPasteImage: ((Data) -> Void)? = nil
    /// Files copied in the Finder.
    var onPasteFiles: (([URL]) -> Void)? = nil
    /// Files or an image dropped on the field itself, which would otherwise
    /// type their path into the text.
    var onDropAttachments: (([URL], Data?) -> Void)? = nil
    var onDragTargeted: ((Bool) -> Void)? = nil
    /// Return true to take the paste out of the text field (a chip instead).
    var onLongPaste: ((String) -> Bool)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        let field = PlaceholderTextView(frame: textView.frame, textContainer: textView.textContainer)
        // as tall as the visible area at least: clicks under a short line
        // used to land on the clip view and never reach the text
        field.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.placeholder = placeholder
        field.delegate = context.coordinator
        field.drawsBackground = false
        field.isRichText = false
        field.allowsUndo = true
        field.font = .systemFont(ofSize: Theme.bodySize)
        field.defaultParagraphStyle = PlaceholderTextView.paragraph
        field.typingAttributes = [
            .font: NSFont.systemFont(ofSize: Theme.bodySize),
            .foregroundColor: Theme.nsInk,
            .paragraphStyle: PlaceholderTextView.paragraph,
            .baselineOffset: PlaceholderTextView.baselineOffset,
        ]
        field.textColor = Theme.nsInk
        field.insertionPointColor = Theme.nsAccent
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.autoresizingMask = [.width]
        scroll.documentView = field
        context.coordinator.focusRequest = focusRequest
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let field = scroll.documentView as? PlaceholderTextView else { return }
        context.coordinator.parent = self
        let clip = scroll.contentSize.height
        if abs(field.minSize.height - clip) > 0.5 { field.minSize.height = clip }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
        // Closures capture the current thread. Setting them only in
        // makeNSView left every later chat pasting into the first bot.
        field.onPasteImage = onPasteImage
        field.onPasteFiles = onPasteFiles
        field.onDropAttachments = onDropAttachments
        field.onDragTargeted = onDragTargeted
        field.onLongPaste = onLongPaste
        if field.string != text {
            field.string = text
            context.coordinator.measure(field)
        }
        if field.placeholder != placeholder {
            field.placeholder = placeholder
            field.needsDisplay = true
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        var focusRequest = 0

        init(_ parent: ComposerTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextView else { return }
            parent.text = field.string
            measure(field)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            // an IME composition owns ⏎ until it is committed
            if textView.hasMarkedText() { return false }
            parent.onSubmit()
            return true
        }

        func measure(_ field: NSTextView) {
            guard let container = field.textContainer, let layout = field.layoutManager else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            let next = max(used, 20)
            if abs(next - parent.height) > 0.5 {
                DispatchQueue.main.async { self.parent.height = next }
            }
        }
    }
}

final class PlaceholderTextView: NSTextView {
    /// 14 pt text on a 20 pt line, the same rhythm as Grok Bot's composer.
    static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 20
        style.maximumLineHeight = 20
        return style
    }()
    /// TextKit puts a line's extra height above the glyphs; this lifts them
    /// until the capitals sit on the line's middle, level with the "+".
    /// The placeholder needs it too, or it sits low.
    static let baselineOffset: CGFloat = 2

    var placeholder = ""
    var onPasteImage: ((Data) -> Void)?
    var onPasteFiles: (([URL]) -> Void)?
    var onDropAttachments: (([URL], Data?) -> Void)?
    var onDragTargeted: ((Bool) -> Void)?
    var onLongPaste: ((String) -> Bool)?

    /// Files copied in the Finder and images on the pasteboard become
    /// attachments; very long text becomes a chip; everything else pastes
    /// as plain text.
    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if let found = ComposerImage.attachments(on: board) {
            if !found.files.isEmpty, let onPasteFiles {
                onPasteFiles(found.files)
                return
            }
            // text copied from a web page may carry an image too: the text wins
            if let image = found.image, let onPasteImage, board.string(forType: .string) == nil {
                onPasteImage(image)
                return
            }
        }
        if let text = board.string(forType: .string), onLongPaste?(text) == true { return }
        pasteAsPlainText(sender)
    }

    /// A plain-text view enables Paste only for types it can insert as text,
    /// so with just an image on the pasteboard (a screenshot) ⌘V beeped and
    /// never reached `paste(_:)`.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable, Self.canPasteImage(from: .general, handler: onPasteImage) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    static func canPasteImage(from board: NSPasteboard, handler: ((Data) -> Void)?) -> Bool {
        handler != nil && ComposerImage.attachments(on: board)?.image != nil
    }

    // MARK: Drops on the field

    /// A drag carrying files or an image is the composer's, not text to insert.
    private func carriesAttachments(_ info: NSDraggingInfo) -> Bool {
        onDropAttachments != nil && ComposerImage.attachments(on: info.draggingPasteboard) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard carriesAttachments(sender) else { return super.draggingEntered(sender) }
        onDragTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        carriesAttachments(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragTargeted?(false)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        carriesAttachments(sender) ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard carriesAttachments(sender), let found = ComposerImage.attachments(on: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        onDragTargeted?(false)
        onDropAttachments?(found.files, found.image)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, carriesAttachments(sender) { return }
        super.concludeDragOperation(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: Theme.bodySize),
            .foregroundColor: Theme.nsSecondary,
            .paragraphStyle: Self.paragraph,
            .baselineOffset: Self.baselineOffset,
        ]
        // drawn like the first line of text: same rect, so the same baseline
        let line = NSRect(x: textContainerInset.width, y: textContainerInset.height,
                          width: max(bounds.width - textContainerInset.width * 2, 0), height: 20)
        (placeholder as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

/// A folder on the server, typed: there is no Finder for it on this Mac.
private struct RemoteFolderEditor: View {
    @State var path: String
    let save: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Cartella di lavoro sul server")).font(.headline)
            TextField(tr("/home/utente/progetto"), text: $path)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .onSubmit { save(path) }
            Text(tr("Un percorso del server, non di questo Mac.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(tr("Usa")) { save(path) }.keyboardShortcut(.defaultAction)
                    .disabled(path.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
    }
}

