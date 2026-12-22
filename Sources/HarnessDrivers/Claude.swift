// Claude — `server/drivers/claude.ts`, ported.
//
// One `claude -p` process per turn, stream-json both ways: the prompt goes in
// over stdin (never argv: ARG_MAX, and `ps` shows argv to everyone), the turn
// completes on a real `result` frame, and the conversation continues across
// turns with `--resume <sessionId>` (the resume cursor).
//
// Anything the permission mode would silently deny becomes an Allow/Deny card
// through the PermissionBroker and the `mcp-permission` proxy; the agent also
// gets `ask_user`. In bypassPermissions nothing ever asks, so neither exists.
//
// Not ported yet (they need harness pieces the Swift engine does not have,
// docs/plans/fase-2-architettura.md §2e): the computer MCP server, images,
// and generateText. The adapter claims none of those
// capabilities, so nothing upstream offers them. Connected apps (Composio),
// the Android phone tools and dweb are out of scope and will not be ported.
import Foundation
import HarnessCore

public struct ClaudeDriver: ProviderDriver {
    public static let kind = "claudeAgent"
    public let driverKind = ClaudeDriver.kind
    public let displayName = "Claude"
    public let access = "subscription"
    public let cliDefault: String? = "claude"
    public let install: EngineInstall? = EngineInstall(
        darwinCommand: "npm install -g @anthropic-ai/claude-code",
        docsUrl: "https://claude.com/claude-code", signInCommand: "claude", needsNode: true
    )

    public init() {}

    public func create(_ input: DriverCreateInput) async throws -> ProviderInstance {
        let instance = try ClaudeInstance(input: input)
        await instance.refreshModels()
        return instance
    }
}

public struct ClaudeConfig: Equatable, Sendable {
    public enum PermissionMode: String, Sendable { case acceptEdits, auto, bypassPermissions }
    public var cli: String
    public var permissionMode: PermissionMode

    public struct Invalid: LocalizedError {
        let mode: String
        public var errorDescription: String? { "claude: invalid permissionMode \(mode)" }
    }

    public init(_ raw: JSON) throws {
        cli = raw["cli"]?.string ?? "claude"
        switch raw["permissionMode"] {
        case nil, .null?:
            permissionMode = .acceptEdits
        case let .string(mode)? where PermissionMode(rawValue: mode) != nil:
            permissionMode = PermissionMode(rawValue: mode)!
        case let other?:
            throw Invalid(mode: other.serialized())
        }
    }
}

// MARK: - Catalog

public enum ClaudeCatalog {
    public static let staticModels = ModelCatalog(default: "claude-sonnet-5-6", options: [
        ModelOption(id: "claude-fable-5-2", label: "Claude Fable 5.2"),
        ModelOption(id: "claude-opus-5-6", label: "Claude Opus 5.6"),
        ModelOption(id: "claude-sonnet-5-6", label: "Claude Sonnet 5.6"),
        ModelOption(id: "claude-haiku-5-5", label: "Claude Haiku 5.5"),
    ])

    static func isModelId(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9._:/-]*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func configDir(_ env: [String: String]) -> URL {
        if let dir = env["CLAUDE_CONFIG_DIR"], !dir.isEmpty { return URL(fileURLWithPath: dir) }
        return URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory()).appendingPathComponent(".claude")
    }

    static func extras(_ value: JSON?) -> [ModelOption] {
        (value?.array ?? []).compactMap { item in
            if let id = item.string { return isModelId(id) ? ModelOption(id: id, label: id) : nil }
            guard item.object != nil else { return nil }
            guard let id = [item["id"], item["model"], item["slug"]].lazy.compactMap({ $0?.string }).first, isModelId(id) else { return nil }
            let label = [item["name"], item["displayName"], item["label"]].lazy.compactMap({ $0?.string }).first
            var option = ModelOption(id: id, label: (label?.isEmpty == false ? label! : id))
            if let levels = item["effortLevels"]?.array {
                let strings = levels.compactMap(\.string)
                if strings.count == levels.count, strings.allSatisfy(isEffortLevel) { option.effortLevels = strings }
            }
            return option
        }
    }

    /// `readClaudeModelCatalog`: extra ids from ~/.claude/settings.json.
    public static func fromSettings(_ env: [String: String]) -> ModelCatalog {
        guard let data = try? Data(contentsOf: configDir(env).appendingPathComponent("settings.json")),
              let settings = try? JSON.parse(data), settings.object != nil else { return staticModels }
        var found = extras(settings["availableModels"]) + extras(settings["customModels"]) + extras(settings["extraModels"])
        if let model = (settings["env"]?["ANTHROPIC_MODEL"] ?? env["ANTHROPIC_MODEL"].map(JSON.string))?.string {
            found += extras([.string(model)])
        }
        if let model = settings["model"]?.string { found += extras([.string(model)]) }
        var options = staticModels.options
        for extra in found where !options.contains(where: { $0.id == extra.id }) {
            var row = extra
            row.custom = true
            options.append(row)
        }
        return ModelCatalog(default: staticModels.default, options: options)
    }

    /// The `models` of the CLI's `initialize` reply: what this account may
    /// pick, verified-only models (Mythos) included. Current models lead, then
    /// Mythos, then the older ones the CLI marks `overflow`.
    static func fromInitialize(_ rows: [JSON]) -> ModelCatalog? {
        var ranked: [[ModelOption]] = [[], [], []]
        var seen = Set<String>()
        var preferred: String?
        for row in rows {
            let value = row["value"]?.string
            // "default" only repeats another row
            guard value != "default", let resolved = row["resolvedModel"]?.string ?? value, resolved.hasPrefix("claude-"), isModelId(resolved) else { continue }
            // dated snapshots answer to the short id bots already store
            let id = resolved.replacingOccurrences(of: #"-\d{8}$"#, with: "", options: .regularExpression)
            guard seen.insert(id).inserted else { continue }
            let name = row["displayName"]?.string?.trimmingCharacters(in: .whitespaces) ?? ""
            var option = ModelOption(id: id, label: name.isEmpty ? id : name.hasPrefix("Claude") ? name : "Claude \(name)")
            // absent: the driver's levels stay, so an effort already saved on a bot is not refused
            if let levels = row["supportedEffortLevels"]?.array?.compactMap(\.string).filter({ isEffortLevel($0) }), !levels.isEmpty {
                option.effortLevels = levels
            }
            if value == "sonnet" { preferred = id }
            ranked[id.contains("mythos") ? 1 : row["overflow"]?.bool == true ? 2 : 0].append(option)
        }
        let options = ranked.flatMap { $0 }
        guard let first = options.first else { return nil }
        return ModelCatalog(default: preferred ?? first.id, options: options)
    }

    /// Asks the installed CLI for its models over stream-json, as the Agent SDK
    /// does. No prompt is sent, so nothing is billed; no settings are loaded,
    /// so the user's hooks do not run.
    @MainActor
    static func fromControl(cli: String, env: [String: String], timeout: TimeInterval = 5) async -> ModelCatalog? {
        let args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                    "--strict-mcp-config", "--setting-sources", ""]
        guard let process = try? CLIProcess(cli: cli, args: args, cwd: NSHomeDirectory(), environment: env) else { return nil }
        return await withCheckedContinuation { continuation in
            var finished = false
            let finish: (ModelCatalog?) -> Void = { catalog in
                guard !finished else { return }
                finished = true
                process.killTree()
                continuation.resume(returning: catalog)
            }
            process.onLine = { line in
                guard !finished, let message = try? JSON.parse(line), message["type"]?.string == "control_response" else { return }
                finish(fromInitialize(message["response"]?["response"]?["models"]?.array ?? []))
            }
            process.onClose = { _ in finish(nil) }
            process.start()
            process.write(#"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"# + "\n")
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                finish(nil)
            }
        }
    }

    static let families = ["fable", "opus", "sonnet", "haiku"]

    static func family(ofKey key: String) -> String? {
        guard !key.contains("MYTHOS"), key.hasSuffix("_ID") else { return nil }
        for family in families where key.contains(family.uppercased()) { return family }
        return nil
    }

    static func version(_ id: String) -> [Int] {
        let tail = id.replacingOccurrences(of: #"^claude-(?:fable|opus|sonnet|haiku)-"#, with: "", options: .regularExpression)
        let parts = tail.split(separator: "-", omittingEmptySubsequences: false).map { part in
            part.allSatisfy(\.isNumber) && !part.isEmpty ? Int(part) ?? -1 : -1
        }
        return parts.isEmpty ? [-1] : parts
    }

    static func newer(_ a: [Int], than b: [Int]) -> Bool {
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    /// `readLatestClaudeModelsFromBinary`: the newest first-party row per
    /// family, from the catalog baked into the installed `claude` binary.
    /// Only for CLIs that do not list their models over `initialize`: newer
    /// builds compile the catalog to bytecode and nothing is found here.
    public static func fromBinary(_ data: Data) -> [ModelOption]? {
        guard let at = data.range(of: Data(#"FABLE_ID:"claude-"#.utf8)) else { return nil }
        let slice = String(decoding: data[at.lowerBound..<min(at.lowerBound + 1500, data.endIndex)], as: UTF8.self)
        var fields: [String: String] = [:]
        let pattern = try! NSRegularExpression(pattern: #"([A-Z_]+):"([^"]*)""#)
        for match in pattern.matches(in: slice, range: NSRange(slice.startIndex..., in: slice)) {
            guard let key = Range(match.range(at: 1), in: slice), let value = Range(match.range(at: 2), in: slice) else { continue }
            fields[String(slice[key])] = String(slice[value])
        }
        var best: [String: (id: String, label: String, version: [Int])] = [:]
        for (key, id) in fields.sorted(by: { $0.key < $1.key }) {
            guard let family = family(ofKey: key), isModelId(id) else { continue }
            let name = fields[String(key.dropLast(3)) + "_NAME"]
            let label = name?.isEmpty == false ? name! : id
            let candidate = version(id)
            if let current = best[family], !newer(candidate, than: current.version) { continue }
            best[family] = (id, label, candidate)
        }
        let options = families.compactMap { best[$0].map { ModelOption(id: $0.id, label: $0.label) } }
        return options.isEmpty ? nil : options
    }

    nonisolated(unsafe) private static var binaryCache: [String: (modified: Date, options: [ModelOption]?)] = [:]
    private static let cacheLock = NSLock()

    /// The installed CLI's catalog, cached on the binary's mtime.
    public static func fromInstalledCli(_ cli: String) -> [ModelOption]? {
        guard let head = EnvPath.split(cli).first, let found = EnvPath.which(head) else { return nil }
        let binary = URL(fileURLWithPath: found).resolvingSymlinksInPath().path
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: binary))?[.modificationDate] as? Date else { return nil }
        cacheLock.lock()
        if let cached = binaryCache[binary], cached.modified == modified { cacheLock.unlock(); return cached.options }
        cacheLock.unlock()
        let options = (try? Data(contentsOf: URL(fileURLWithPath: binary), options: .alwaysMapped)).flatMap(fromBinary)
        cacheLock.lock()
        binaryCache[binary] = (modified, options)
        cacheLock.unlock()
        return options
    }

    /// `withCliModels`: the CLI's own rows lead; custom extras follow.
    public static func withCliModels(_ catalog: ModelCatalog, _ cliModels: [ModelOption]?, default preferred: String? = nil) -> ModelCatalog {
        guard let cliModels, !cliModels.isEmpty else { return catalog }
        let seen = Set(cliModels.map(\.id))
        let options = cliModels + catalog.options.filter { $0.custom == true && !seen.contains($0.id) }
        let fallback = preferred ?? catalog.default
        return ModelCatalog(default: options.contains { $0.id == fallback } ? fallback : options[0].id, options: options)
    }
}

// MARK: - Instance

@MainActor
final class ClaudeInstance: ProviderInstance, ProviderAdapter {
    let instanceId: InstanceID
    let driverKind = ClaudeDriver.kind
    let displayName: String?
    let enabled: Bool
    private(set) var models = ClaudeCatalog.staticModels
    var adapter: ProviderAdapter { self }
    let provider = ClaudeDriver.kind
    var capabilities: AdapterCapabilities {
        var capabilities = AdapterCapabilities()
        capabilities.effortLevels = ["low", "medium", "high", "xhigh", "max"]
        capabilities.agentsMcp = true
        capabilities.computerMcp = true
        capabilities.localComputerMcp = config.permissionMode != .bypassPermissions
        capabilities.connectors = .mcp
        capabilities.images = true
        return capabilities
    }

    let config: ClaudeConfig
    private let environment: [String: String]
    private let events = EventEmitter()
    private let dataDir: URL

    private struct Turn {
        var turnId: String
        var process: CLIProcess
        var broker: PermissionBroker?
        var stop: () -> Void
    }
    private var active: [ThreadID: Turn] = [:]
    private var cliCatalog: (catalog: ModelCatalog?, readAt: Date)?

    init(input: DriverCreateInput) throws {
        instanceId = input.instanceId
        displayName = input.displayName
        enabled = input.enabled
        config = try ClaudeConfig(input.config)
        environment = input.environment
        // broker sockets live in the data dir, like the Node engine's
        dataDir = DataPaths.fromEnvironment(input.environment).root
    }

    /// `claudeEnvironment`: the env shared by auth probes and real turns, so
    /// setup never claims a login the turn would then strip. Subscription
    /// users must not be billed through a leaked API key, and a nested CLI
    /// must not inherit this session's identity.
    nonisolated static func environment(model: String?, source: [String: String]) -> [String: String] {
        var env = source
        env["PATH"] = EnvPath.augmented(source)
        env["NPM_CONFIG_LOGLEVEL"] = "error"
        env["CLAUDECODE"] = nil
        env["CLAUDE_CODE_ENTRYPOINT"] = nil
        WorkspaceCredentials.strip(&env)
        if !LocalHosts.applyClaudeInject(&env, modelId: model).injected { env["ANTHROPIC_API_KEY"] = nil }
        return env
    }

    // MARK: Catalog and health

    func refreshModels() async {
        // every opening of a picker asks: one CLI launch a minute is enough,
        // and a new login still shows up quickly
        if cliCatalog.map({ Date().timeIntervalSince($0.readAt) > 60 }) ?? true {
            let live = await ClaudeCatalog.fromControl(cli: config.cli, env: Self.environment(model: nil, source: environment))
            cliCatalog = (live, Date())
        }
        let live = cliCatalog?.catalog
        let resolved = ClaudeCatalog.withCliModels(ClaudeCatalog.fromSettings(environment),
                                                   live?.options ?? ClaudeCatalog.fromInstalledCli(config.cli), default: live?.default)
        if !resolved.options.isEmpty { models = resolved }
    }

    func snapshot() async -> ProviderSnapshot {
        let env = Self.environment(model: nil, source: environment)
        guard let version = await CLIProcess.run(config.cli, ["--version"], environment: env, timeout: 8),
              version.ok else { return .unavailable("`\(config.cli)` CLI not found") }
        let authenticated = await Self.signedIn(cli: config.cli, environment: env)
        // turns run on the CLI's own login (the API key is stripped), so the
        // cost it reports is what the call would bill, not a charge
        return ProviderSnapshot(state: "available", reason: nil, authenticated: authenticated,
                                version: version.stdout.trimmingCharacters(in: .whitespacesAndNewlines), billing: "subscription",
                                versionFirst: true)
    }

    /// `claudeSignedIn`: the CLI's own machine-readable status is the only
    /// source of truth — Keychain, files and future backends alike.
    static func signedIn(cli: String, environment: [String: String]) async -> Bool {
        guard let output = await CLIProcess.run(cli, ["auth", "status", "--json"], environment: environment, timeout: 8),
              let status = try? JSON.parse(output.stdout) else { return false }
        return status["loggedIn"]?.bool == true
    }

    func dispose() async {
        await stopAll()
        events.removeAll()
    }

    // MARK: Turns

    private func emit(_ threadId: String, _ turnId: String, itemId: String? = nil, requestId: String? = nil,
                      input: String? = nil, output: String? = nil, subagent: SubagentState? = nil, context: RuntimeEvent.Context? = nil, _ body: RuntimeEvent.Body) {
        var event = RuntimeEvent(provider: provider, threadId: threadId, turnId: turnId, itemId: itemId, requestId: requestId, body)
        event.toolInput = input
        event.toolOutput = output
        event.subagent = subagent
        event.context = context
        events.emit(event)
    }

    /// The five-hour window of a `rate_limit_event`: `unifiedWindows.five_hour`,
    /// else the top-level fields when they are about that window. Utilization
    /// is a fraction (0.1 = 10%).
    static func sessionWindow(_ info: JSON?) -> (utilization: Double, resetsAt: Double?)? {
        guard let info else { return nil }
        if let window = info["unifiedWindows"]?["five_hour"], let utilization = window["utilization"]?.double {
            return (utilization, window["resetsAt"]?.double)
        }
        if info["rateLimitType"]?.string == "five_hour", let utilization = info["utilization"]?.double {
            return (utilization, info["resetsAt"]?.double)
        }
        return nil
    }

    struct TurnError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func contextWindow(_ result: JSON, model: String?) -> Double? {
        let models = result["modelUsage"]?.object
        let usage = model.flatMap { models?[$0] } ?? (models?.count == 1 ? models?.keys.first.flatMap { models?[$0] } : nil)
        guard let window = usage?["contextWindow"]?.double, window.isFinite, window > 0 else { return nil }
        return window
    }

    func sendTurn(_ turn: SendTurnInput) async throws -> String {
        let threadId = turn.threadId
        guard active[threadId] == nil else { throw TurnError(message: "a turn is already running on this thread") }
        let turnId = newId()
        let sessionId = turn.resumeCursor?.string
        var args = [
            "-p",
            "--output-format", "stream-json",
            "--input-format", "stream-json",
            "--verbose", // required by stream-json output
            // token-level streaming: deltas between the whole-message frames
            "--include-partial-messages",
            "--permission-mode", config.permissionMode == .auto ? "acceptEdits" : config.permissionMode.rawValue,
        ]
        if let sessionId { args += ["--resume", sessionId] } else { args += ["--session-id", newId()] }
        var probe = environment
        if let model = LocalHosts.applyClaudeInject(&probe, modelId: turn.model).model { args += ["--model", model] }
        if let effort = turn.effort { args += ["--effort", effort] }
        if let system = turn.system { args += ["--append-system-prompt", system] }
        // linked read-only (a project's other repositories): readable from here, and no edit there.
        // `//path` is the CLI's way to write an absolute path in a rule.
        if !turn.readOnlyFolders.isEmpty {
            for folder in turn.readOnlyFolders { args += ["--add-dir", folder] }
            args += ["--disallowedTools", turn.readOnlyFolders.map { "Edit(/\($0)/**)" }.joined(separator: ",")]
        }

        // integrations become MCP servers, their tools pre-allowed (a headless
        // acceptEdits run silently denies anything unlisted). For agents it
        // matters doubly: the CLI's own ListAgents look-alike would shadow it.
        if turn.computerScope == "local-computer", config.permissionMode == .bypassPermissions {
            throw TurnError(message: "local computer control requires the interactive approval broker")
        }
        var mcpServers = JSONObject()
        var allowed: [String] = []
        if let computer = turn.computer {
            mcpServers["computer"] = computer.json
            if turn.computerScope != "local-computer" { allowed.append("mcp__computer") }
        }
        if let agents = turn.agents {
            mcpServers["agents"] = agents.json
            allowed.append("mcp__agents")
        }
        // the vault's commands run without asking: the user gave this bot those secrets
        if let secrets = turn.secrets {
            mcpServers[VaultTool.serverName] = secrets.json
            allowed.append("mcp__\(VaultTool.serverName)")
        }
        // connectors run without asking: the user chose them for this bot (plan D7)
        for connector in turn.connectors {
            mcpServers[connector.name] = connector.server.json
            allowed.append("mcp__\(connector.name)")
        }
        var broker: PermissionBroker?
        if config.permissionMode != .bypassPermissions {
            let socketPath = PermissionBroker.socketPath(dataDir: dataDir, threadId: threadId)
            broker = PermissionBroker(
                socketPath: socketPath,
                onAsk: { [weak self] ask in
                    let choices = ask.input["choices"]?.array.map { Array($0.compactMap(\.string).prefix(5)) }
                    self?.emit(threadId, turnId, requestId: ask.id, .requestOpened(
                        requestType: ask.kind.rawValue, tool: ask.tool, summary: PermissionBroker.summary(ask),
                        choices: choices, multiSelect: nil, approvalScope: nil
                    ))
                },
                onResolve: { [weak self] ask, behavior, source in
                    self?.emit(threadId, turnId, requestId: ask.id, .requestResolved(behavior: behavior, source: source, approvalScope: nil))
                }
            )
            args += ["--permission-prompt-tool", "mcp__ogb__approve"]
            mcpServers["ogb"] = ["command": .string(HelperCommand.executable), "args": ["mcp-permission", .string(socketPath)], "env": [:]]
            allowed.append("mcp__ogb")
        }
        // the MCP config can carry credentials: a 0600 file, never argv, gone with the turn
        var mcpDir: URL?
        if !mcpServers.isEmpty {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omb-mcp-\(newId().prefix(8))")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = dir.appendingPathComponent("mcp.json")
            FileManager.default.createFile(atPath: file.path, contents: JSON.object(["mcpServers": .object(mcpServers)]).data,
                                           attributes: [.posixPermissions: 0o600])
            mcpDir = dir
            args += ["--mcp-config", file.path, "--allowedTools", allowed.joined(separator: ",")]
        }

        var env = Self.environment(model: turn.model, source: environment)
        // The CLI reports when a background completion still owes the parent
        // another turn. stdin must outlive that turn and its approval requests.
        env["CLAUDE_CODE_SDK_READS_SESSION_STATE"] = "1"
        for (key, value) in turn.turnEnvironment { env[key] = value }
        // a download or a build through the vault may take long: Claude's default would cut it
        if turn.secrets != nil { env["MCP_TOOL_TIMEOUT"] = String(VaultTool.maxSeconds * 1000 + 60_000) }
        let process: CLIProcess
        do {
            process = try CLIProcess(cli: config.cli, args: args, cwd: turn.cwd ?? NSHomeDirectory(), environment: env)
        } catch let failure as SpawnFailure {
            // Node reports a failed spawn as events, after turn.started
            broker?.shutdown()
            if let mcpDir { try? FileManager.default.removeItem(at: mcpDir) }
            emit(threadId, turnId, .turnStarted)
            emit(threadId, turnId, .runtimeError(message: failure.message, setup: failure.setup))
            emit(threadId, turnId, .turnCompleted(ok: false, stopReason: "spawn_error", cost: nil, denials: nil, usage: nil))
            return turnId
        }

        var settled = false
        let subtasks = SubagentLedger()
        subtasks.onChange = { [weak self] task, isNew in
            self?.emit(threadId, turnId, itemId: "subagent:\(task.id)", subagent: task,
                       isNew ? .itemStarted(itemType: "tool", title: "Subagent: \(task.title)") : .itemUpdated(itemType: "tool", tokens: nil))
        }
        let settle: (Bool, String?, Double?, RuntimeEvent.TokenUsage?) -> Void = { [weak self] ok, stopReason, cost, usage in
            guard let self, !settled else { return }
            settled = true
            subtasks.finishRunning("interrupted", reason: stopReason ?? "The parent run ended")
            // closing first answers every open ask before anyone sees the turn gone
            broker?.close()
            // a backgrounded MCP grandchild can keep a one-shot `-p` alive (#211)
            process.killTree()
            if let mcpDir { try? FileManager.default.removeItem(at: mcpDir) }
            self.active[threadId] = nil
            self.emit(threadId, turnId, .turnCompleted(ok: ok, stopReason: stopReason, cost: cost, denials: nil, usage: usage))
        }

        // true while partial messages are streaming the current block, so the
        // whole-message frame does not repeat it as one big delta
        var sawStreamDelta = false
        var pendingResult: JSON?
        var lastContext: RuntimeEvent.Context?
        var sessionModel: String?
        var sessionState: String?
        let finishResult: (JSON) -> Void = { [weak self] o in
            guard let self else { return }
            // Result usage is cumulative billing; only its model metadata gives
            // the window. Keep the latest request's token count as the numerator.
            if var context = lastContext, let window = Self.contextWindow(o, model: sessionModel ?? turn.model) {
                context.window = window
                self.emit(threadId, turnId, context: context, .itemUpdated(itemType: "context", tokens: nil))
            }
            let usage = o["usage"].flatMap { u -> RuntimeEvent.TokenUsage? in
                guard u.object != nil else { return nil }
                return .init(input: (u["input_tokens"]?.double ?? 0) + (u["cache_read_input_tokens"]?.double ?? 0)
                             + (u["cache_creation_input_tokens"]?.double ?? 0), output: u["output_tokens"]?.double ?? 0)
            }
            settle(o["is_error"]?.bool != true, o["stop_reason"]?.string ?? o["terminal_reason"]?.string,
                   o["total_cost_usd"]?.double, usage)
        }
        process.onLine = { [weak self] line in
            guard let self, !settled, !line.trimmingCharacters(in: .whitespaces).isEmpty, let o = try? JSON.parse(line) else { return }
            NativeLog.append(threadId: threadId, dir: "in", source: "claude.sdk.message", msg: o)
            if subtasks.claude(o, parentId: turnId) { return }
            if subtasks.claudeText(o) { return }
            switch o["type"]?.string {
            case "system":
                if o["subtype"]?.string == "init" {
                    sessionModel = o["model"]?.string
                    self.emit(threadId, turnId, .sessionStarted(sessionId: o["session_id"]?.string, model: o["model"]?.string, resumeCursor: nil))
                } else if o["subtype"]?.string == "thinking_tokens" {
                    self.emit(threadId, turnId, .itemUpdated(itemType: "reasoning", tokens: o["estimated_tokens"]))
                } else if o["subtype"]?.string == "session_state_changed" {
                    sessionState = o["state"]?.string
                    if sessionState == "idle", subtasks.pending.isEmpty, let result = pendingResult { finishResult(result) }
                }
            case "stream_event":
                pendingResult = nil
                guard o["event"]?["type"]?.string == "content_block_delta", let delta = o["event"]?["delta"] else { break }
                if delta["type"]?.string == "text_delta", let text = delta["text"]?.string, !text.isEmpty {
                    sawStreamDelta = true
                    self.emit(threadId, turnId, .contentDelta(streamKind: "assistant_text", delta: text))
                } else if delta["type"]?.string == "thinking_delta", let text = delta["thinking"]?.string, !text.isEmpty {
                    self.emit(threadId, turnId, .contentDelta(streamKind: "reasoning_text", delta: text))
                }
            case "assistant":
                pendingResult = nil
                let message = o["message"] ?? .null
                let text = Self.firstText(message["content"])
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // fallback delta for paths that never streamed the block
                    if !sawStreamDelta { self.emit(threadId, turnId, .contentDelta(streamKind: "assistant_text", delta: text)) }
                    sawStreamDelta = false
                    self.emit(threadId, turnId, .textCompleted(text: text))
                }
                for block in message["content"]?.array ?? [] where block["type"]?.string == "tool_use" {
                    self.emit(threadId, turnId, itemId: block["id"]?.string, input: ToolText.from(block["input"]),
                              .itemStarted(itemType: "tool", title: block["name"]?.string))
                }
                if let usage = message["usage"], usage.object != nil {
                    let used = (usage["input_tokens"]?.double ?? 0) + (usage["cache_creation_input_tokens"]?.double ?? 0)
                        + (usage["cache_read_input_tokens"]?.double ?? 0) + (usage["output_tokens"]?.double ?? 0)
                    lastContext = .init(used: used)
                    self.emit(threadId, turnId, context: lastContext, .tokenUsage(
                        input: (usage["input_tokens"]?.double ?? 0) + (usage["cache_read_input_tokens"]?.double ?? 0),
                        output: usage["output_tokens"]?.double ?? 0
                    ))
                }
            case "rate_limit_event":
                if let limit = Self.sessionWindow(o["rate_limit_info"]) {
                    self.emit(threadId, turnId, .usageLimit(window: "five_hour", utilization: limit.utilization, resetsAt: limit.resetsAt))
                }
            case "user":
                for block in o["message"]?["content"]?.array ?? [] where block["type"]?.string == "tool_result" {
                    self.emit(threadId, turnId, itemId: block["tool_use_id"]?.string, output: ToolText.from(block["content"]),
                              .toolCompleted(ok: block["is_error"]?.truthy != true))
                }
            case "result":
                pendingResult = o
                if o["is_error"]?.bool == true || (subtasks.pending.isEmpty && (sessionState == nil || sessionState == "idle")) {
                    finishResult(o)
                }
            default:
                break
            }
        }
        var stderr = ""
        process.onStderr = { chunk in
            stderr += chunk
            if stderr.count > 8192 { stderr = String(stderr.suffix(8192)) }
        }
        process.onClose = { [weak self] code in
            broker?.shutdown()
            guard let self, !settled else { return }
            let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = tail.isEmpty ? "" : ": \(String(tail.suffix(300)))"
            self.emit(threadId, turnId, .runtimeError(message: "claude exited \(code.map(String.init) ?? "null") before result\(detail)", setup: nil))
            settle(false, "exit_before_result", nil, nil)
        }

        active[threadId] = Turn(turnId: turnId, process: process, broker: broker,
                                stop: { settle(false, "interrupted", nil, nil) })
        emit(threadId, turnId, .turnStarted)
        process.start()
        let prompt: JSON = ["type": "user", "message": ["role": "user", "content": .string(turn.text)]]
        process.write(prompt.serialized() + "\n")
        // EOF here makes background agents lose their parent/control channel.
        // settle closes the whole process only after the run has become idle.
        NativeLog.append(threadId: threadId, dir: "out", source: "claude.sdk.message", msg: prompt)
        return turnId
    }

    static func firstText(_ content: JSON?) -> String {
        if let text = content?.string { return text }
        return (content?.array ?? [])
            .filter { $0["type"]?.string == "text" && ($0["text"]?.string.map { !$0.isEmpty } ?? false) }
            .compactMap { $0["text"]?.string }
            .joined()
    }

    func interruptTurn(threadId: ThreadID) async {
        active[threadId]?.stop()
    }

    /// Fail-closed: no broker, or an ask that already timed out or settled,
    /// is `unavailable` and the caller denies.
    func respond(threadId: ThreadID, requestId: String, decision: RequestDecision) async -> RequestOutcome {
        guard let broker = active[threadId]?.broker else { return .unavailable }
        guard broker.answer(requestId, behavior: decision.behavior, message: decision.message) else { return .unavailable }
        switch decision.behavior {
        case "allow": return .allowedOnce
        case "answer": return .answered
        default: return .rejected
        }
    }

    func hasSession(threadId: ThreadID) -> Bool { active[threadId] != nil }

    func stopAll() async {
        for turn in Array(active.values) { turn.stop() }
    }

    @discardableResult
    func onEvent(_ listener: @escaping RuntimeEventListener) -> () -> Void { events.add(listener) }
}
