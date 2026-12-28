import Combine
import Darwin
import Foundation
import Security

/// Owns Mac discovery, selection, pairing, refreshes, and native control transport.
/// Window intent and process lifetime stay with their domain owners.
@MainActor
final class CompanionClient: NSObject, ObservableObject {
    static let pairingCodeLength = 4

    typealias Exchange = @MainActor (URLRequest) async throws -> (Data, URLResponse)
    private let exchangeOverride: Exchange?
    private let defaults: UserDefaults
    private let credentials: CompanionCredentials
    private let diagnostics: NativeDiagnostics
    private let log: AppLog
    private var diagnosticsPoll: Task<Void, Never>?
    private var sendingDiagnostics = false
    // Only repeated background reads participate. A route replacement gets its own
    // gate so a stalled old connection cannot delay a newly paired Mac.
    private final class PollRecovery {
        var retryAt: ContinuousClock.Instant?
        var delay: Duration = .milliseconds(500)
        var probe: Task<Void, Error>?

        func failed() {
            retryAt = .now + delay
            delay = min(delay * 2, .seconds(4))
        }
    }
    private struct Route: Equatable {
        let recovery = PollRecovery()
        let endpoint: URL
        let revision: UUID
        let health: CompanionHealthResponse
        let paired: Bool
        let remoteEndpoint: URL
        let transport: CompanionTransportRoute?
        let method: ConnectionMethod
        static func == (lhs: Route, rhs: Route) -> Bool { lhs.revision == rhs.revision }
    }
    private var routes: [String: Route] = [:]
    private var selection = UUID()
    private var selectedIdentity: String?
    private var currentRoute: Route? { current.flatMap { routes[$0.id] } }
    private struct ConnectionSnapshot {
        let host: String
        let identity: String?
        let method: ConnectionMethod
        let current: ConnectedHost?
        let health: HealthState
        let needsPairing: Bool
        let pairingError: String?
    }
    private var connectionSnapshot: ConnectionSnapshot?
    private var pairingAttempt: UUID?
    private var recoveryPaused = false
    private var checkCancellation: (() -> Void)?

    init(defaults: UserDefaults = .standard, credentials: CompanionCredentials? = nil, diagnostics: NativeDiagnostics? = nil, exchange: Exchange? = nil) {
        self.exchangeOverride = exchange
        let lastHost = defaults.string(forKey: "companionHostID")
        self.selectedIdentity = lastHost
        self.connectionMethod = lastHost.flatMap { defaults.string(forKey: "connectionMethod:\($0)") }.flatMap(ConnectionMethod.init(rawValue:)) ?? .localNetwork
        self.defaults = defaults
        self.credentials = credentials ?? .live
        self.diagnostics = diagnostics ?? .shared
        self.log = AppLog("network", diagnostics: self.diagnostics)
        super.init()
        browser.delegate = self
    }

    isolated deinit {
        diagnosticsPoll?.cancel()
        for route in routes.values { route.transport?.stop() }
        pendingTransport?.cancel()
        sessionPoll?.cancel()
        for task in frontendPolls.values { task.cancel() }
    }

    @Published private(set) var connectionMethod: ConnectionMethod
    @Published var host = ""
    @Published var pairingCode = ""
    @Published private(set) var current: ConnectedHost?
    @Published private(set) var needsPairing = false
    @Published private(set) var isPairing = false
    @Published private(set) var pairingError: String?
    @Published private(set) var healthState: HealthState = .idle
    @Published private(set) var companions: [DiscoveredCompanion] = []
    @Published private(set) var discoveryError: String?
    @Published private(set) var establishedHostID: String?
    @Published private var reconnectingCheck = false
    @Published private var recoveryProbe: UUID?
    @Published private var sessionSnapshots: Set<String> = []
    @Published private var sessionErrors: [String: String] = [:]
    @Published private var frontendCatalogs: [String: FrontendCatalog] = [:]
    var onRouteRetiring: ((String) -> Void)?
    var onConnected: ((ConnectedHost) -> Void)?
    var onFrontendSnapshot: ((String) -> Void)?
    var onSessionSnapshot: ((HostSessionsResponse, ConnectedHost) async -> Void)?
    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]
    private var sessionPoll: Task<Void, Never>?
    private var frontendPolls: [String: Task<Void, Never>] = [:]
    private var refreshingFrontends: [String: UUID] = [:]
    private var connecting = false
    private var pendingTransport: Task<CompanionTransportRoute, Error>?
    private var retryAfter = Date.distantPast
    private var retryDelay: TimeInterval = 1
    private var refreshingSessions: [String: (route: UUID, request: UUID)] = [:]
    private var pendingHosts: [String] = []
    private var selectedHostID: String? { selectedIdentity }
    var hasWorkspace: Bool { establishedHostID != nil || defaults.string(forKey: "companionHostID") != nil }
    var isChecking: Bool { if case .checking = healthState { return true }; return false }
    func isConnecting(to hostID: String) -> Bool { isChecking && selectedHostID == hostID }
    var isActivelyReconnecting: Bool { reconnectingCheck || (healthState.isReconnecting && recoveryProbe != nil) }
    var macName: String {
        if let name = health?.displayName { return name }
        if let name = companions.first(where: { $0.candidateHosts.contains(normalizedHost) })?.name { return name }
        return currentRoute?.remoteEndpoint.host ?? establishedHostID.flatMap { routes[$0]?.remoteEndpoint.host }
            ?? Self.baseURL(host: normalizedHost)?.host ?? "your Mac"
    }
    var launcherConnectionLabel: String {
        if isReady { return macName }
        if needsPairing { return "Pairing required" }
        if isActivelyReconnecting { return "Reconnecting to \(macName)…" }
        if isChecking { return "Connecting…" }
        if healthState.connectionError != nil { return "Connection interrupted" }
        return "Mac disconnected"
    }
    var connectionDescription: String {
        isReady ? "Connected via \(currentRoute?.method.title ?? connectionMethod.title)" : "\(connectionMethod.title) · Not connected"
    }
    var normalizedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    var health: CompanionHealthResponse? { currentRoute?.health }
    var catalogEndpoint: URL? { currentRoute?.remoteEndpoint }
    func pairedHost(_ id: String) -> ConnectedHost? {
        guard let route = routes[id], route.paired else { return nil }
        return ConnectedHost(id: id, revision: route.revision)
    }

    var knownHostIDs: Set<String> { Set(routes.keys) }
    var pairedHostIDs: Set<String> { Set(routes.filter { $0.value.paired }.keys) }

    func recoveryAddress(for hostID: String) -> String? {
        recoveryAddresses(for: hostID).first
    }

    private func recoveryAddresses(for hostID: String) -> [String] {
        let saved = defaults.string(forKey: "companionAddress:\(hostID)")
        let candidates = [saved].compactMap { $0 } + companions.flatMap(\.candidateHosts)
        return candidates.filter { address in
            Self.baseURL(host: address).flatMap { credentials.hostID(for: $0) } == hostID
        }
    }

    func reconnectWindowHost(_ hostID: String) async {
        await select(addresses: recoveryAddresses(for: hostID), expectedHostID: hostID)
    }

    // URL access is limited to content adapters; control callers address the host.
    func endpoint(for hostID: String) throws -> URL { try route(for: hostID).endpoint }
    func destinationName(for hostID: String) -> String {
        guard let route = routes[hostID] else { return hostID }
        if let name = route.health.displayName { return name }
        let endpoint = route.remoteEndpoint
        return endpoint.host(percentEncoded: false).map { host in endpoint.port.map { "\(host):\($0)" } ?? host } ?? hostID
    }
    func previewHostname(for hostID: String) throws -> String {
        guard let host = try route(for: hostID).remoteEndpoint.host else { throw URLError(.badURL) }
        return host.contains(":") ? "[\(host)]" : host
    }
    func frontendOpenError(id: String, hostID: String) -> String? {
        guard let route = routes[hostID], route.paired, current?.id != hostID || isReady else {
            return "Reconnect to this Mac before opening a preview."
        }
        if id.hasPrefix("window:") {
            guard let catalog = frontendCatalogs[hostID]?.windows else { return "Refresh the Mac window list." }
            if !catalog.presentation.available { return catalog.presentation.message ?? "Mac window sharing unavailable." }
            return catalog.sources.contains(where: { $0.id == id }) ? nil : "This source window is no longer available. Select its current window from the launcher."
        }
        guard let frontend = frontendCatalogs[hostID]?.frontends.first(where: { $0.id == id }) else {
            return "Wait for this connection’s frontend list to refresh."
        }
        if let result = frontend.presentation { return result.available ? nil : result.message ?? "Preview unavailable on this connection." }
        // Explicit compatibility for older LAN companions only. Unknown new
        // capability combinations must not turn a stale catalog into permission.
        guard route.method == .localNetwork, route.health.transport?.version != 1 else {
            return "Update the Mac companion and headset app together to open previews."
        }
        return frontend.status == "stopped" ? "Start this app on your Mac first." : nil
    }
    private func route(for hostID: String) throws -> Route {
        guard let route = routes[hostID] else { throw URLError(.cannotFindHost) }
        return route
    }
    var isReady: Bool {
        if case .success = healthState { return !needsPairing }
        return false
    }

    // App lifetime: any restored scene can start discovery and recovery.
    func start() {
        guard sessionPoll == nil else { return }
        host = defaults.string(forKey: "companionHost") ?? ""
        if connectionMethod == .localNetwork { browser.searchForServices(ofType: CompanionHealthResponse.bonjourType, inDomain: "local.") }
        sessionPoll = poll { client in
            guard !client.recoveryPaused, !client.isChecking, !client.isPairing else { return }
            if client.current == nil { await client.maybeAutoConnect(candidateHosts: []) }
            else { await client.refreshSessions() }
        }
        for hostID in knownHostIDs { startFrontendPoll(hostID: hostID) }
    }

    private func poll(_ action: @escaping @MainActor (CompanionClient) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                if let self { await action(self) } else { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func startFrontendPoll(hostID: String) {
        frontendPolls[hostID]?.cancel()
        frontendPolls[hostID] = poll { await $0.refreshFrontends(hostID: hostID) }
    }

    func accept(_ health: CompanionHealthResponse, endpoint: URL, authenticated: Bool,
                remoteEndpoint: URL? = nil, transport: CompanionTransportRoute? = nil, revision: UUID = UUID()) throws {
        guard (health.devBuild != nil) == CompanionHealthResponse.isDev else {
            throw CompanionError(message: CompanionHealthResponse.isDev
                ? "Connect to SlopZooka Dev on your Mac." : "Open SlopZooka Dev to use this Mac companion.")
        }
        guard health.protocolVersion == 1 else {
            throw CompanionError(message: "Update the companion and headset app together")
        }
        sessionSnapshots.remove(health.hostId)
        sessionErrors[health.hostId] = nil
        frontendCatalogs.removeValue(forKey: health.hostId)
        refreshingFrontends.removeValue(forKey: health.hostId)
        selection = UUID()
        routes[health.hostId]?.transport?.stop()
        let route = Route(endpoint: endpoint, revision: revision, health: health, paired: authenticated,
            remoteEndpoint: remoteEndpoint ?? endpoint, transport: transport, method: connectionMethod)
        routes[health.hostId] = route
        let target = ConnectedHost(id: health.hostId, revision: route.revision)
        current = target
        if authenticated {
            establishedHostID = health.hostId
            defaults.set(route.remoteEndpoint.absoluteString, forKey: "companionAddress:\(health.hostId)")
        }
        selectedIdentity = health.hostId
        needsPairing = !authenticated
        healthState = .success
        diagnostics.bind(to: health.hostId)
        log.info("connection.accepted", ["hostId": health.hostId, "paired": String(authenticated), "connectionMethod": connectionMethod.rawValue, "routeRevision": revision.uuidString])
        if authenticated && health.diagnosticsVersion == 1 && diagnosticsPoll == nil {
            diagnosticsPoll = poll { await $0.flushDiagnostics() }
        }
        onConnected?(target)
        if sessionPoll != nil { startFrontendPoll(hostID: health.hostId) }
    }

    func setConnectionMethod(_ method: ConnectionMethod) async {
        guard method != connectionMethod else { return }
        rememberConnection()
        recoveryPaused = false
        let id = selectedHostID
        log.info("connection.method.changed", ["hostId": id ?? "unpaired", "from": connectionMethod.rawValue, "to": method.rawValue])
        connectionMethod = method
        if let id, credentials.read("host:\(id)") != nil { defaults.set(method.rawValue, forKey: "connectionMethod:\(id)") }
        selection = UUID()
        pendingTransport?.cancel()
        retryAfter = .distantPast
        retryDelay = 1
        pendingHosts.removeAll()
        browser.stop()
        for service in services.values { service.stop() }
        services.removeAll()
        companions.removeAll()
        if let id {
            onRouteRetiring?(id)
            if let route = routes.removeValue(forKey: id) {
                log.info("connection.retired", ["hostId": id, "routeRevision": route.revision.uuidString, "connectionMethod": route.method.rawValue])
                route.transport?.stop()
            }
            sessionSnapshots.remove(id)
            sessionErrors[id] = nil
            frontendCatalogs.removeValue(forKey: id)
            refreshingFrontends.removeValue(forKey: id)
            frontendPolls.removeValue(forKey: id)?.cancel()
        }
        current = nil
        needsPairing = false
        if method == .localNetwork { browser.searchForServices(ofType: CompanionHealthResponse.bonjourType, inDomain: "local.") }
        await connect()
    }

    func select(_ address: String) async {
        await select(addresses: [address])
    }

    func select(_ companion: DiscoveredCompanion) async {
        await select(addresses: companion.candidateHosts)
    }

    private func select(addresses: [String], expectedHostID: String? = nil) async {
        guard !addresses.isEmpty else { return }
        rememberConnection()
        let initial = connectionSnapshot
        for address in addresses {
            connectionSnapshot = initial
            if let url = Self.baseURL(host: address), let id = credentials.hostID(for: url), id != selectedHostID {
                current = nil
                selectedIdentity = id
                connectionMethod = defaults.string(forKey: "connectionMethod:\(id)").flatMap(ConnectionMethod.init(rawValue:)) ?? .localNetwork
                browser.stop()
                if connectionMethod == .localNetwork { retryDiscovery() }
            }
            host = address
            pairingCode = ""
            pairingError = nil
            let attempt = UUID()
            let accepted = await checkConnection(expectedHostID: expectedHostID, attempt: attempt)
            if accepted || selection != attempt || Task.isCancelled || connectionMethod == .direct { return }
        }
    }

    func retryDiscovery() {
        guard connectionMethod == .localNetwork else { return }
        browser.stop()
        discoveryError = nil
        browser.searchForServices(ofType: CompanionHealthResponse.bonjourType, inDomain: "local.")
    }

    private func rememberConnection() {
        if connectionSnapshot == nil {
            connectionSnapshot = ConnectionSnapshot(host: host, identity: selectedIdentity, method: connectionMethod,
                current: current, health: healthState, needsPairing: needsPairing, pairingError: pairingError)
        }
    }

    func cancelConnection() async {
        if isPairing, !isChecking {
            pairingAttempt = nil
            checkCancellation?()
            checkCancellation = nil
            isPairing = false
            pairingCode = ""
            return
        }
        guard let restoreHostID = restoreCancelledConnection() else { return }
        await connect(expectedHostID: restoreHostID)
    }

    /// Invalidates the operation before restoring intent. A retired transport must
    /// be recreated by the normal connection path.
    private func restoreCancelledConnection() -> String? {
        guard isChecking, let previous = connectionSnapshot else { return nil }
        selection = UUID()
        checkCancellation?()
        checkCancellation = nil
        pendingTransport?.cancel()
        pendingTransport = nil
        pendingHosts.removeAll()
        pairingAttempt = nil
        isPairing = false
        reconnectingCheck = false
        recoveryProbe = nil
        connectionSnapshot = nil
        recoveryPaused = true
        let changedMethod = connectionMethod != previous.method
        connectionMethod = previous.method
        if changedMethod {
            if let id = previous.identity, credentials.read("host:\(id)") != nil {
                defaults.set(previous.method.rawValue, forKey: "connectionMethod:\(id)")
            }
            browser.stop()
            for service in services.values { service.stop() }
            services.removeAll()
            companions.removeAll()
            retryDiscovery()
        }
        host = previous.host
        selectedIdentity = previous.identity
        needsPairing = previous.needsPairing
        pairingCode = ""
        pairingError = previous.pairingError
        if let prior = previous.current, routes[prior.id]?.revision != prior.revision {
            current = nil
            healthState = .reconnecting("Restoring the previous connection.")
            recoveryPaused = false
            return prior.id
        } else {
            current = previous.current
            healthState = previous.health
            if case .idle = healthState, hasWorkspace {
                healthState = .reconnecting("Connection cancelled.")
            }
            if isReady { recoveryPaused = false }
            return nil
        }
    }

    func maybeAutoConnect(candidateHosts: [String]) async {
        guard !recoveryPaused, Date() >= retryAfter else { return }
        if connectionMethod == .direct {
            guard !connecting else { return }
            connecting = true
            defer { connecting = false }
            await connect()
            return
        }
        let candidates = connecting ? candidateHosts : [normalizedHost] + candidateHosts
        for candidate in candidates where !candidate.isEmpty && !pendingHosts.contains(candidate) {
            if connecting && candidate == normalizedHost { continue }
            pendingHosts.append(candidate)
        }
        guard !connecting else { return }
        connecting = true
        defer { connecting = false }
        while !pendingHosts.isEmpty {
            let candidate = pendingHosts.removeFirst()
            if current != nil {
                pendingHosts.removeAll()
                return
            }
            host = candidate
            if await connect(expectedHostID: defaults.string(forKey: "companionHostID")) || host != candidate {
                pendingHosts.removeAll()
                return
            }
        }
    }

    @discardableResult
    func connect(expectedHostID: String? = nil) async -> Bool {
        await checkConnection(expectedHostID: expectedHostID, attempt: UUID())
    }

    private func checkConnection(expectedHostID: String?, attempt: UUID) async -> Bool {
        await DiagnosticContext.$actionID.withValue(DiagnosticContext.actionID ?? UUID().uuidString) {
            await connectAttempt(expectedHostID: expectedHostID, attempt: attempt)
        }
    }

    private func connectAttempt(expectedHostID: String?, attempt: UUID) async -> Bool {
        rememberConnection()
        recoveryPaused = false
        checkCancellation?()
        checkCancellation = nil
        pairingAttempt = nil
        isPairing = false
        pendingTransport?.cancel()
        selection = attempt
        defer {
            if selection == attempt {
                if Task.isCancelled { _ = restoreCancelledConnection() }
                connectionSnapshot = nil
                checkCancellation = nil
                pendingTransport = nil
                reconnectingCheck = false
            }
        }
        let started = ProcessInfo.processInfo.systemUptime
        var fields = ["connectionMethod": connectionMethod.rawValue, "routeRevision": attempt.uuidString, "actionId": DiagnosticContext.actionID ?? attempt.uuidString]
        fields["hostId"] = selectedHostID
        let attemptLog = AppLog("transport", fields: fields, diagnostics: diagnostics)
        attemptLog.info("connection.started")
        var outcome = "cancelled"
        defer { attemptLog.info("connection.\(outcome)", ["durationMs": String(Int((ProcessInfo.processInfo.systemUptime - started) * 1000))]) }
        let observe: StreamObservation.Sink = { observation in
            Task { @MainActor in
                if observation.event.hasSuffix("failed") { attemptLog.warn(observation.event, observation.fields) }
                else { attemptLog.info(observation.event, observation.fields) }
            }
        }
        guard let remote = Self.baseURL(host: normalizedHost) else {
            outcome = "invalidAddress"
            healthState = .failure(connectionMethod == .direct
                ? "Pair over Local Network before using Direct to Mac."
                : "Enter a valid companion host")
            return false
        }
        needsPairing = false
        pairingError = nil
        healthState = .checking
        let previousHost = connectionSnapshot?.host.trimmingCharacters(in: .whitespacesAndNewlines)
        reconnectingCheck = hasWorkspace && (previousHost == normalizedHost || expectedHostID != nil)
        var transport: CompanionTransportRoute?
        var acceptedTransport = false
        defer { if !acceptedTransport { transport?.stop() } }
        do {
            let expectedHost = selectedHostID
            let method = connectionMethod
            let directToken = expectedHost.flatMap { credentials.read("host:\($0)") }
            let authority = expectedHost.flatMap { credentials.read("transportCA:\($0)") }.flatMap { Data(base64Encoded: $0) }
            if method == .direct, expectedHost == nil || directToken == nil || authority == nil {
                throw CompanionError(message: "Reconnect using Local Network with an updated Mac companion first to prepare Direct to Mac.")
            }
            if exchangeOverride == nil {
                let localToken = credentials.token(for: remote)
                let task = Task {
                    switch method {
                    case .localNetwork: return try await CompanionTransportRoute.localNetwork(remote, token: localToken, observe: observe)
                    case .direct:
                        guard let expectedHost, let directToken, let authority else { throw URLError(.userAuthenticationRequired) }
                        return try await CompanionTransportRoute.direct(hostID: expectedHost, authority: authority, token: directToken, observe: observe)
                    }
                }
                pendingTransport = task
                transport = try await task.value
            }
            guard selection == attempt, !Task.isCancelled else { return false }
            var base = transport?.endpoint ?? remote
            let address = base
            let route = transport
            let timeout: TimeInterval = connectionMethod == .direct ? 15 : 4
            let check = Task<CompanionHealthResponse, Error> {
                try await request(base: address, transport: route, path: "/health", timeout: timeout)
            }
            checkCancellation = { check.cancel() }
            let health = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
            guard !Task.isCancelled, selection == attempt else { return false }
            if (connectionMethod == .direct && health.hostId != expectedHost) || (expectedHostID != nil && health.hostId != expectedHostID) {
                throw CompanionError(message: "The connection did not authenticate the selected Mac.")
            }
            if connectionMethod == .direct {
                guard health.transport?.version == 1 else {
                    throw CompanionError(message: "Update the Mac companion and headset app together to use Direct to Mac.")
                }
                guard health.paired else {
                    throw CompanionError(message: "Pair again using Local Network before using Direct to Mac.", statusCode: 401)
                }
            }
            let authenticated = health.paired && (CompanionTransportRoute.token(for: base) ?? credentials.token(for: remote)) != nil
            if authenticated, connectionMethod == .localNetwork {
                try credentials.migrate(remote, hostID: health.hostId)
                if let support = health.transport, support.version == 1, let authority = support.certificateAuthority {
                    try credentials.write("transportCA:\(health.hostId)", authority)
                }
            }
            if exchangeOverride == nil, method == .localNetwork, health.transport?.version != 1 {
                // Older companions derive preview certificates from Host and do
                // not understand gatewayHostname. Preserve their LAN URL path.
                transport?.stop()
                transport = CompanionTransportRoute.legacyLocalNetwork(remote, token: credentials.token(for: remote))
                base = remote
            }
            try accept(health, endpoint: base, authenticated: authenticated, remoteEndpoint: remote, transport: transport, revision: attempt)
            connectionSnapshot = nil
            checkCancellation = nil
            reconnectingCheck = false
            outcome = "ready"
            acceptedTransport = true
            pendingTransport = nil
            retryDelay = 1
            retryAfter = .distantPast
            if authenticated {
                defaults.set(health.hostId, forKey: "companionHostID")
                defaults.set(connectionMethod.rawValue, forKey: "connectionMethod:\(health.hostId)")
            }
            let accepted = current
            defaults.set(normalizedHost, forKey: "companionHost")
            if !needsPairing {
                async let sessions: Void = refreshSessions()
                await refreshFrontends(hostID: health.hostId)
                await sessions
            }
            return current == accepted
        } catch {
            guard !Task.isCancelled, selection == attempt else { return false }
            outcome = "unavailable"
            attemptLog.warn("connection.failed", ["errorType": String(describing: type(of: error)), "errorCode": String((error as NSError).code), "retryDelaySeconds": String(retryDelay)])
            retryAfter = Date().addingTimeInterval(retryDelay)
            retryDelay = min(30, retryDelay * 2)
            let message = "\(connectionMethod.title): \(error.localizedDescription)"
            healthState = currentRoute?.remoteEndpoint == remote ? .reconnecting(message) : .failure(message)
            return false
        }
    }

    func pair() async {
        guard !isPairing, needsPairing, pairingCode.count == Self.pairingCodeLength,
            pairingCode.allSatisfy({ $0 >= "0" && $0 <= "9" }),
            let base = currentRoute?.endpoint else { return }
        let attempt = selection
        let pairing = UUID()
        pairingAttempt = pairing
        isPairing = true
        pairingError = nil
        defer {
            if pairingAttempt == pairing {
                pairingAttempt = nil
                isPairing = false
            }
        }
        do {
            struct PairResponse: Decodable {
                let token: String
                let hostId: String
            }
            let route = currentRoute?.transport
            let code = pairingCode
            let check = Task<PairResponse, Error> {
                try await request(base: base, transport: route, path: "/api/pair", method: "POST",
                    body: Self.json(["code": code]))
            }
            checkCancellation = { check.cancel() }
            let response = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
            guard !Task.isCancelled, pairingAttempt == pairing, selection == attempt else { return }
            checkCancellation = nil
            guard let remote = currentRoute?.remoteEndpoint else { return }
            guard response.hostId == current?.id else { throw CompanionError(message: "The pairing reply came from a different Mac.") }
            try credentials.pair(remote, hostID: response.hostId, token: response.token)
            await select(remote.absoluteString)
        } catch {
            guard !Task.isCancelled, pairingAttempt == pairing, selection == attempt else { return }
            checkCancellation = nil
            pairingCode = ""
            pairingError = "\(currentRoute?.remoteEndpoint.absoluteString ?? base.absoluteString)\n\(error.localizedDescription)"
        }
    }

    func captureBugReport(hostID: String, around: String) async throws -> String {
        await flushDiagnostics()
        struct Capture: Decodable { let reportId: String }
        let result: Capture = try await request(hostID: hostID, path: "/api/diagnostics/capture", method: "POST",
            body: Self.json(["around": around]), timeout: 30)
        return result.reportId
    }

    func prepareBugReport(hostID: String, title: String, description: String, around: String, reportID: String?) async throws -> BugReportDraft {
        var body = ["title": title, "description": description, "around": around]
        if let reportID { body["reportId"] = reportID }
        let draft: BugReportDraft = try await request(hostID: hostID, path: "/api/diagnostics/bug-report/prepare", method: "POST",
            body: Self.json(body), timeout: 30)
        if let url = draft.browserURL, !BugReportDraft.isComposer(url) { throw URLError(.badURL) }
        return draft
    }

    func submitBugReport(hostID: String, draftID: String) async throws -> URL {
        struct Issue: Decodable { let url: URL }
        let result: Issue = try await request(hostID: hostID, path: "/api/diagnostics/bug-report/submit", method: "POST",
            body: Self.json(["draftId": draftID]), timeout: 40)
        guard result.url.absoluteString.range(of: #"^https://github\.com/sragss/slopzooka/issues/[0-9]+$"#, options: .regularExpression) != nil
        else { throw URLError(.badURL) }
        return result.url
    }

    func showConnectionCode() async {
        guard needsPairing, let base = currentRoute?.endpoint else { return }
        // Optional convenience: older companions still expose their code in the menu.
        let _: APIAcknowledgement? = try? await request(base: base, transport: currentRoute?.transport, path: "/api/pair/display", method: "POST", timeout: 4)
    }

    func refreshSessions(hostID: String? = nil, force: Bool = false) async {
        guard let id = hostID ?? current?.id, let route = routes[id], route.paired,
            current?.id != id || !needsPairing,
            force || refreshingSessions[id]?.route != route.revision else { return }
        let target = ConnectedHost(id: id, revision: route.revision)
        let attempt = selection, request = UUID()
        refreshingSessions[id] = (target.revision, request)
        if current?.id == id && healthState.isReconnecting { recoveryProbe = request }
        defer {
            if refreshingSessions[id]?.request == request { refreshingSessions[id] = nil }
            if recoveryProbe == request { recoveryProbe = nil }
        }
        do {
            let sessions = try await sessions(hostID: id)
            guard !Task.isCancelled, routes[id]?.revision == target.revision,
                hostID != nil || (current == target && selection == attempt),
                refreshingSessions[id]?.request == request else { return }
            await onSessionSnapshot?(sessions, target)
            guard routes[id]?.revision == target.revision, refreshingSessions[id]?.request == request else { return }
            if sessionErrors[id] != nil { sessionErrors[id] = nil }
            if !sessionSnapshots.contains(id) { sessionSnapshots.insert(id) }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), (error as? URLError)?.code != .cancelled,
                  routes[id]?.revision == target.revision, refreshingSessions[id]?.request == request,
                  hostID != nil || (current == target && selection == attempt) else { return }
            if sessionErrors[id] != error.localizedDescription { sessionErrors[id] = error.localizedDescription }
        }
    }

    func sessionLoadError(for hostID: String) -> String? { sessionErrors[hostID] }
    func hasSessionSnapshot(for hostID: String) -> Bool { sessionSnapshots.contains(hostID) }

    func hasFrontendCatalog(for hostID: String?) -> Bool {
        hostID.flatMap { frontendCatalogs[$0] } != nil
    }

    func frontends(for hostID: String?) -> FrontendCatalog {
        hostID.flatMap { frontendCatalogs[$0] } ?? FrontendCatalog(frontends: [], warning: nil)
    }

    // All views of one Mac share its catalog. Mutations supersede an older read.
    func refreshFrontends(hostID: String, force: Bool = false) async {
        guard !Task.isCancelled, let route = routes[hostID], route.paired,
            current?.id != hostID || !needsPairing,
            force || refreshingFrontends[hostID] == nil else { return }
        let requestID = UUID()
        refreshingFrontends[hostID] = requestID
        defer { if refreshingFrontends[hostID] == requestID { refreshingFrontends.removeValue(forKey: hostID) } }
        do {
            let catalog: FrontendCatalog = try await pollRead(hostID: hostID, path: "/api/frontends")
            guard !Task.isCancelled, routes[hostID] == route, refreshingFrontends[hostID] == requestID else { return }
            if frontendCatalogs[hostID] != catalog { frontendCatalogs[hostID] = catalog }
            // Recovery still runs on unchanged catalogs; a prior resolve may
            // have failed even when the source list itself did not change.
            onFrontendSnapshot?(hostID)
        } catch {
            guard !Task.isCancelled, routes[hostID] == route, refreshingFrontends[hostID] == requestID else { return }
            let previous = frontends(for: hostID)
            let failed = FrontendCatalog(windows: previous.windows, frontends: previous.frontends, warning: error.localizedDescription)
            if frontendCatalogs[hostID] != failed { frontendCatalogs[hostID] = failed }
        }
    }

    func sessions(hostID: String) async throws -> HostSessionsResponse {
        try await pollRead(hostID: hostID, path: "/api/sessions")
    }
    func repositories(hostID: String) async throws -> RecentReposResponse {
        try await request(hostID: hostID, path: "/api/repos/recent?limit=30")
    }
    func repositoryAvatar(hostID: String, owner: String) async throws -> Data {
        struct AvatarResponse: Decodable { let image: Data }
        guard owner.range(of: "^[a-zA-Z0-9][a-zA-Z0-9-]{0,38}$", options: .regularExpression) != nil else {
            throw URLError(.badURL)
        }
        let route = try route(for: hostID)
        guard route.paired else { throw CompanionError(message: "Pair with this Mac first", statusCode: 401) }
        let result: AvatarResponse = try await request(base: route.endpoint, transport: route.transport,
            path: "/api/repo-avatar?owner=\(owner)", hostID: hostID, timeout: 10)
        guard routes[hostID] == route else { throw URLError(.cancelled) }
        return result.image
    }
    func threadCatalog(hostID: String) async throws -> ThreadCatalog {
        try await request(hostID: hostID, path: "/api/threads", timeout: 30)
    }
    func createThread(hostID: String, workspaceID: String, requestID: String) async throws -> ThreadCreated {
        try await request(hostID: hostID, path: "/api/threads/codex", method: "POST",
            body: Self.json(["workspaceId": workspaceID, "requestId": requestID]))
    }
    func branchThread(_ source: ThreadWindowTarget, requestID: String, worktree: Bool = false) async throws -> ThreadCreated {
        try await request(hostID: source.hostID, path: source.apiPath + (worktree ? "/branch-worktree" : "/branch"), method: "POST",
            body: Self.json(["requestId": requestID]), timeout: 40)
    }
    func attachThreadWriter(_ target: ThreadWindowTarget, viewerID: UUID) async throws {
        let _: ThreadActionReply = try await request(hostID: target.hostID, path: target.apiPath + "/attach", method: "POST",
            body: Self.json(["viewerId": viewerID.uuidString]), timeout: 35)
    }
    func endThreadSession(_ target: ThreadWindowTarget) async throws {
        let _: ThreadActionReply = try await request(hostID: target.hostID, path: target.apiPath + "/end", method: "POST", timeout: 50)
    }
    func threadUpdate(_ target: ThreadWindowTarget, after: String, viewerID: UUID) async throws -> ThreadUpdate {
        var components = URLComponents()
        components.path = target.apiPath
        var query = [URLQueryItem(name: "viewer", value: viewerID.uuidString)]
        if !after.isEmpty { query.append(URLQueryItem(name: "after", value: after)) }
        components.queryItems = query
        guard let path = components.string else { throw URLError(.badURL) }
        return try await pollRead(hostID: target.hostID, path: path, timeout: 30)
    }
    func renameThread(_ target: ThreadWindowTarget, name: String) async throws -> ThreadRenameResponse {
        try await request(hostID: target.hostID, path: target.apiPath + "/rename", method: "POST",
            body: Self.json(["name": name]))
    }
    func threadHistory(_ target: ThreadWindowTarget, cursor: String) async throws -> ThreadHistoryPage {
        var components = URLComponents()
        components.path = target.apiPath + "/history"
        if !cursor.isEmpty { components.queryItems = [URLQueryItem(name: "cursor", value: cursor)] }
        guard let path = components.string else { throw URLError(.badURL) }
        return try await request(hostID: target.hostID, path: path, timeout: 35)
    }
    func answerThreadQuestion(_ target: ThreadWindowTarget, viewerID: UUID, questionID: String,
                              requestID: String, answers: [ThreadQuestionAnswer]) async throws {
        let _: ThreadActionReply = try await request(hostID: target.hostID, path: target.apiPath + "/questions", method: "POST",
            body: Self.json(["viewerId": viewerID.uuidString, "questionId": questionID, "requestId": requestID,
                             "answers": answers.map { ["id": $0.id, "answer": $0.answer] }]), timeout: 40)
    }
    func closeThreadViewer(_ target: ThreadWindowTarget, viewerID: UUID) async throws {
        let _: ThreadActionReply = try await request(hostID: target.hostID, path: target.apiPath + "/viewer-close", method: "POST",
            body: Self.json(["viewerId": viewerID.uuidString]))
    }
    struct ThreadModels: Codable {
        struct Model: Codable {
            let id: String
            let label: String
            let isDefault: Bool
            let efforts: [String]
            let defaultEffort: String?
        }
        let models: [Model]
    }
    func threadModels(hostID: String) async throws -> ThreadModels {
        try await request(hostID: hostID, path: "/api/threads/models", timeout: 22)
    }
    struct ThreadImageReceipt: Codable { let id: String }

    func uploadThreadImage(_ target: ThreadWindowTarget, name: String, data: Data) async throws -> ThreadImageReceipt {
        var components = URLComponents()
        components.path = target.apiPath + "/images"
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        guard let path = components.string else { throw URLError(.badURL) }
        return try await request(hostID: target.hostID, path: path, method: "POST", body: data,
            timeout: 35, contentType: "application/octet-stream")
    }

    func sendThreadMessage(
        _ target: ThreadWindowTarget, requestID: String, text: String, model: String? = nil, effort: String? = nil, images: [String] = [],
        viewerID: UUID, allowSteering: Bool = false
    ) async throws -> ThreadActionReply {
        try await request(hostID: target.hostID, path: target.apiPath + "/turns", method: "POST",
            body: Self.json(["requestId": requestID, "text": text, "model": model, "effort": effort, "images": images,
                "viewerId": viewerID.uuidString, "allowSteering": allowSteering ? true : nil]),
            timeout: 60)
    }
    struct ThreadContext: Codable {
        struct Repository: Codable {
            struct Changes: Codable { let added: Int; let removed: Int; let files: Int }
            let name: String
            let branch: String
            let changes: Changes?
        }
        let repository: Repository?
    }
    func threadContext(_ target: ThreadWindowTarget) async throws -> ThreadContext {
        try await request(hostID: target.hostID, path: target.apiPath + "/context")
    }
    struct ThreadIconImages: Codable {
        let light: String?
        let dark: String?
    }
    func threadIcon(_ target: ThreadWindowTarget, kind: String, id: String) async throws -> ThreadIconImages {
        try await request(hostID: target.hostID, path: "/api/threads/icon/\(kind)/\(id)")
    }
    struct ThreadArtifact: Codable {
        struct Sheet: Codable {
            struct Cell: Codable { let address: String; let text: String; let editable: Bool }
            let name: String
            let rows: [[Cell]]
        }
        let name: String
        let type: String
        let text: String?
        let base64: String?
        let pages: [String]?
        let pageCount: Int?
        let sheets: [Sheet]?
    }
    func threadArtifact(_ target: ThreadWindowTarget, payload: Data) async throws -> ThreadArtifact {
        try await request(hostID: target.hostID, path: target.apiPath + "/artifact", method: "POST", body: payload, timeout: 55)
    }
    func interruptThread(_ target: ThreadWindowTarget, turnID: String) async throws {
        let _: ThreadActionReply = try await request(hostID: target.hostID, path: target.apiPath + "/interrupt", method: "POST",
            body: Self.json(["turnId": turnID]))
    }
    func resolveThreadApproval(_ target: ThreadWindowTarget, approvalID: String, decision: String) async throws {
        let _: ThreadActionReply = try await request(hostID: target.hostID, path: target.apiPath + "/approvals", method: "POST",
            body: Self.json(["approvalId": approvalID, "decision": decision]))
    }
    func resumeThreadTerminal(_ target: ThreadWindowTarget, sessionID: String) async throws -> CreatedSessionResponse {
        try await request(hostID: target.hostID, path: target.apiPath + "/resume", method: "POST",
            body: Self.json(["sessionId": sessionID]), timeout: 30)
    }
    struct ThreadActionReply: Codable {
        let ok: Bool
    }

    func workspaces(hostID: String) async throws -> RecentWorkspacesResponse {
        try await request(hostID: hostID, path: "/api/workspaces?limit=100&all=1&refresh=1")
    }
    func owners(hostID: String) async throws -> AvailableOwnersResponse {
        try await request(hostID: hostID, path: "/api/owners")
    }
    func createSharedWorktree(hostID: String, workspaceID: String, requestID: String) async throws -> LaunchWorkspaceResponse {
        try await request(hostID: hostID, path: "/api/workspaces/\(workspaceID)/shared-worktree", method: "POST",
            body: Self.json(["requestId": requestID]))
    }
    func launchWorkspace(hostID: String, nameWithOwner: String, profile: String?, requestID: String) async throws -> LaunchWorkspaceResponse {
        try await request(hostID: hostID, path: "/api/workspaces/launch", method: "POST",
            body: Self.json(["nameWithOwner": nameWithOwner, "profile": profile, "requestId": requestID]), timeout: 300)
    }
    func createRepository(hostID: String, owner: String?, name: String, isPrivate: Bool, profile: String?, requestID: String) async throws -> LaunchWorkspaceResponse {
        guard let owner else {
            return try await request(hostID: hostID, path: "/api/repos/local", method: "POST",
                body: Self.json(["repoName": name, "profile": profile, "requestId": requestID]))
        }
        return try await request(hostID: hostID, path: "/api/repos/create-and-launch", method: "POST",
            body: Self.json(["owner": owner, "repoName": name, "visibility": isPrivate ? "private" : "public", "profile": profile, "requestId": requestID]), timeout: 300)
    }
    func reopenWorkspace(hostID: String, id: String, profile: String?) async throws -> LaunchWorkspaceResponse {
        try await request(hostID: hostID, path: "/api/workspaces/\(id)/reopen", method: "POST",
            body: Self.json(["profile": profile as Any? ?? NSNull()]))
    }
    func archiveWorkspace(hostID: String, id: String) async throws {
        let _: ArchiveWorkspaceResponse = try await request(hostID: hostID, path: "/api/workspaces/\(id)/archive", method: "POST")
    }
    func pruneMissingWorkspaces(hostID: String) async throws -> PruneMissingWorkspacesResponse {
        try await request(hostID: hostID, path: "/api/workspaces/prune-missing", method: "POST")
    }
    func launchSession(hostID: String, workspaceID: String, sessionID: String, profile: String?,
                       codexWorktree: Bool = false) async throws -> CreatedSessionResponse {
        let action = codexWorktree ? "codex-worktree" : "sessions"
        return try await request(hostID: hostID, path: "/api/workspaces/\(workspaceID)/\(action)", method: "POST",
            body: Self.json(["sessionId": sessionID, "profile": profile as Any? ?? NSNull()]))
    }
    func renameWorkspace(hostID: String, id: String, name: String) async throws {
        let _: ArchiveWorkspaceResponse = try await request(hostID: hostID, path: "/api/workspaces/\(id)", method: "PATCH",
            body: Self.json(["name": name]))
    }
    func renameSession(hostID: String, id: String, name: String, codexThreadID: String?) async throws -> CreatedSessionResponse {
        try await request(hostID: hostID, path: "/api/sessions/\(id)", method: "PATCH",
            body: Self.json(["name": name, "codexThreadId": codexThreadID as Any? ?? NSNull()]))
    }
    func endSession(hostID: String, id: String) async throws {
        let _: APIAcknowledgement = try await request(hostID: hostID, path: "/api/sessions/\(id)", method: "DELETE")
    }
    func submitInput(hostID: String, sessionID: String, commandID: String, text: String) async throws {
        log.info("voice.dispatch", ["hostId": hostID, "sessionId": sessionID, "commandId": commandID, "destination": "terminal"])
        // The gateway may retry an unacknowledged command. Use an interactive
        // timeout so a silent connection doesn't hold the draft for two default timeouts.
        let _: APIAcknowledgement = try await request(hostID: hostID, path: "/api/sessions/\(sessionID)/input", method: "POST",
            body: Self.json(["commandId": commandID, "text": text, "sendReturn": true]), timeout: 4)
    }
    func windowLayout(hostID: String) async throws -> WindowLayout {
        try await request(hostID: hostID, path: "/api/window-layout")
    }
    func noteWindowFocus(_ reference: WindowReference) async {
        // A lost focus observation should never block input, trigger a retry or change the layout.
        let _: APIAcknowledgement? = try? await request(hostID: reference.hostID, path: "/api/window-layout/focus",
            method: "POST", body: Self.json(["kind": reference.window.kind.rawValue, "targetID": reference.window.targetID]), timeout: 3)
    }
    func answerPresentationProbe(hostID: String, probe: String, available: Bool) async throws {
        let _: APIAcknowledgement = try await request(hostID: hostID, path: "/api/window-layout/availability", method: "POST",
            body: Self.json(["probe": probe, "available": available, "previewReloadAvailable": true]), timeout: 4)
    }
    func saveWindowLayout(hostID: String, layout: WindowLayout) async throws -> WindowLayout {
        try await request(hostID: hostID, path: "/api/window-layout", method: "PUT", body: JSONEncoder().encode(layout))
    }
    func openFrontend(hostID: String, id: String) async throws -> OpenFrontendResponse {
        try await request(hostID: hostID, path: "/api/frontends/open", method: "POST",
            body: Self.json(["id": id, "gatewayHostname": try previewHostname(for: hostID)]))
    }
    func openWindowPreview(hostID: String, id: String) async throws -> NativeWindowPayload {
        let route = try route(for: hostID)
        let result: OpenWindowPreviewResponse = try await request(hostID: hostID, path: "/api/window-previews/open", method: "POST", body: Self.json(["id": id]))
        guard routes[hostID] == route else { throw URLError(.cancelled) }
        guard let transport = route.transport else { throw URLError(.notConnectedToInternet) }
        return NativeWindowPayload(source: result.source, route: transport)
    }
    func windowPermission(hostID: String, settings: Bool) async throws -> WindowPermissionReply {
        try await request(hostID: hostID, path: "/api/window-previews/permission", method: "POST", body: Self.json(["settings": settings]))
    }
    func addFrontend(hostID: String, url: String) async throws {
        let _: OpenFrontendResponse = try await request(hostID: hostID, path: "/api/frontends", method: "POST",
            body: Self.json(["url": url]))
        await refreshFrontends(hostID: hostID, force: true)
    }
    func removeFrontend(hostID: String, id: String) async throws {
        let _: APIAcknowledgement = try await request(hostID: hostID, path: "/api/frontends/\(id)", method: "DELETE")
        await refreshFrontends(hostID: hostID, force: true)
    }

    private static func json(_ values: [String: Any?]) throws -> Data {
        try JSONSerialization.data(withJSONObject: values.compactMapValues { $0 }, options: .sortedKeys)
    }

    func coordinatorStatus(hostID: String) async throws -> CoordinatorSnapshot {
        try await request(hostID: hostID, path: "/api/coordinator")
    }
    func coordinatorSubmit(hostID: String, requestID: String, text: String, workspaceID: String?, sessionID: String?, launcherNames: [String]) async throws -> CoordinatorSnapshot {
        log.info("voice.dispatch", ["hostId": hostID, "sessionId": sessionID ?? "", "workspaceId": workspaceID ?? "", "commandId": requestID, "destination": "coordinator"])
        var body: [String: Any] = ["requestId": requestID, "text": text, "launcherNames": launcherNames]
        body["workspaceId"] = workspaceID
        body["sessionId"] = sessionID
        return try await request(hostID: hostID, path: "/api/coordinator", method: "POST", body: JSONSerialization.data(withJSONObject: body, options: .sortedKeys))
    }
    func coordinatorStop(hostID: String, requestID: String, agentWork: Bool) async throws -> CoordinatorSnapshot {
        let path = agentWork ? "/api/coordinator/stop-agent" : "/api/coordinator/stop-coordinator"
        return try await request(hostID: hostID, path: path, method: "POST", body: Self.json(["requestId": requestID]))
    }
    func coordinatorAnswer(hostID: String, sessionID: String, questionID: String, accept: Bool) async throws -> CoordinatorSnapshot {
        try await request(hostID: hostID, path: "/api/coordinator/answer", method: "POST",
            body: Self.json(["sessionId": sessionID, "questionId": questionID, "accept": accept]))
    }

    private static let clientID: String = {
        let key = "companionClientID"
        if let saved = UserDefaults.standard.string(forKey: key), UUID(uuidString: saved) != nil { return saved }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    private static func baseURL(host: String) -> URL? {
        let value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value.contains("://") ? value : "http://\(value)"),
            url.host != nil, url.scheme == "http" || url.scheme == "https"
        else { return nil }
        return url
    }

    static func authorized(_ request: URLRequest) -> URLRequest { authorized(request, credentials: .live) }
    private static func authorized(_ request: URLRequest, credentials: CompanionCredentials) -> URLRequest {
        var request = request
        request.setValue(clientID, forHTTPHeaderField: "X-SlopZooka-Client-ID")
        if let url = request.url, let token = CompanionTransportRoute.token(for: url) ?? credentials.token(for: url) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// After a transport outage, one lightweight check admits every waiting
    /// thread and launcher poll. Never queue or replay a mutation here.
    private func pollRead<T: Decodable>(hostID: String, path: String, timeout: TimeInterval = 20) async throws -> T {
        let route = try route(for: hostID)
        let recovery = route.recovery
        if let retryAt = recovery.retryAt {
            if recovery.probe == nil {
                recovery.probe = Task {
                    defer { recovery.probe = nil }
                    do {
                        try await Task.sleep(until: retryAt, clock: .continuous)
                        guard routes[hostID] == route else { throw URLError(.cancelled) }
                        let health: CompanionHealthResponse = try await request(
                            base: route.endpoint, transport: route.transport, path: "/health", hostID: hostID, timeout: 4)
                        guard routes[hostID] == route else { throw URLError(.cancelled) }
                        guard health.hostId == hostID, health.protocolVersion == route.health.protocolVersion,
                              (health.devBuild != nil) == (route.health.devBuild != nil) else {
                            throw CompanionError(message: "Reconnect to the selected Mac.")
                        }
                        recovery.retryAt = nil
                        recovery.delay = .milliseconds(500)
                    } catch {
                        recovery.failed()
                        throw error
                    }
                }
            }
            try await recovery.probe?.value
        }
        try Task.checkCancellation()
        guard routes[hostID] == route else { throw URLError(.cancelled) }
        do {
            return try await request(hostID: hostID, path: path, timeout: timeout)
        } catch let error as URLError {
            if error.code != .cancelled, !Task.isCancelled, recovery.retryAt == nil { recovery.failed() }
            throw error
        }
    }

    private func request<T: Decodable>(
        hostID: String, path: String, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 20,
        contentType: String = "application/json"
    ) async throws -> T {
        let route = try route(for: hostID)
        let attempt = selection
        guard route.paired else { throw CompanionError(message: "Pair with this Mac first", statusCode: 401) }
        do {
            let result: T = try await request(base: route.endpoint, transport: route.transport, path: path, hostID: hostID, method: method, body: body, timeout: timeout, contentType: contentType)
            guard routes[hostID] == route else { throw URLError(.cancelled) }
            if current?.id == hostID, selection == attempt, !needsPairing, !isChecking, !recoveryPaused {
                if case .reconnecting = healthState { healthState = .success }
            }
            return result
        } catch {
            guard routes[hostID] == route else { throw URLError(.cancelled) }
            if current?.id == hostID, selection == attempt, !isChecking, !recoveryPaused {
                if (error as? CompanionError)?.statusCode == 401 { needsPairing = true }
                else if let network = error as? URLError, network.code != .cancelled {
                    healthState = .reconnecting(network.localizedDescription)
                }
            }
            throw error
        }
    }

    private func request<T: Decodable>(
        base: URL, transport: CompanionTransportRoute? = nil, path: String, hostID: String? = nil, method: String = "GET", body: Data? = nil, timeout: TimeInterval = 20,
        contentType: String = "application/json"
    ) async throws -> T {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        var trace = DiagnosticRequest(method: method, path: path, hostID: hostID, diagnostics: diagnostics)
        request.setValue(trace.actionID, forHTTPHeaderField: "X-SlopZooka-Action-ID")
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        do {
            let (data, response) = try await send(request, over: transport)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            trace.completed(response)
            guard (200..<300).contains(response.statusCode) else {
                let error = try? JSONDecoder().decode(APIErrorResponse.self, from: data)
                throw CompanionError(
                    message: "\(method) \(path) — HTTP \(response.statusCode): \(error?.error ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode))",
                    statusCode: response.statusCode)
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            trace.failed(error)
            throw error
        }
    }

    // One route-owned send path for control, pairing, and diagnostic delivery.
    // Tracing stays above it so uploading logs cannot recursively log the upload.
    private func send(_ request: URLRequest, over transport: CompanionTransportRoute?) async throws -> (Data, URLResponse) {
        let authorized = Self.authorized(request, credentials: credentials)
        if let exchangeOverride { return try await exchangeOverride(authorized) }
        guard let transport else { throw URLError(.cancelled) }
        return try await transport.exchange(authorized)
    }

    /// Best-effort diagnostics never use the control request wrapper or change
    /// connection state. A failed upload must not generate another upload error.
    func flushDiagnostics() async {
        guard !sendingDiagnostics else { return }
        sendingDiagnostics = true
        defer { sendingDiagnostics = false }
        for (hostID, route) in routes where route.paired && route.health.diagnosticsVersion == 1 {
            let batch = diagnostics.batch(for: hostID)
            guard !batch.isEmpty, let url = URL(string: "/api/diagnostics/events", relativeTo: route.endpoint)?.absoluteURL else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"; request.timeoutInterval = 4
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(hostID, forHTTPHeaderField: "X-SlopZooka-Host-ID")
            request.httpBody = diagnostics.body(for: batch)
            do {
                let (_, response) = try await send(request, over: route.transport)
                if let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) { diagnostics.acknowledge(batch) }
            } catch { /* Retain the bounded outbox until reconnect. */ }
        }
    }

}

/// A request's timing/correlation state; it never owns decoding or connection state.
@MainActor
private struct DiagnosticRequest {
    let actionID = DiagnosticContext.actionID ?? UUID().uuidString
    private let diagnostics: NativeDiagnostics
    private let log: AppLog
    private let method: String
    private let hostID: String?
    private let started = ProcessInfo.processInfo.systemUptime
    private var responseStatus: Int?

    init(method: String, path: String, hostID: String?, diagnostics: NativeDiagnostics) {
        self.method = method
        self.hostID = hostID
        self.diagnostics = diagnostics
        var fields = ["actionId": actionID, "route": String(path.split(separator: "?", maxSplits: 1).first ?? ""), "method": method]
        if let hostID { fields["hostId"] = hostID }
        self.log = AppLog("network", fields: fields, diagnostics: diagnostics)
        if method != "GET" { log.info("http.started") }
    }

    private var durationMs: Double { (ProcessInfo.processInfo.systemUptime - started) * 1000 }

    mutating func completed(_ response: HTTPURLResponse) {
        responseStatus = response.statusCode
        if let hostID {
            diagnostics.calibrate(hostID: hostID, serverTime: response.value(forHTTPHeaderField: "X-SlopZooka-Time"), durationMs: durationMs)
        }
        var fields = ["status": String(response.statusCode), "durationMs": String(durationMs)]
        fields["requestId"] = response.value(forHTTPHeaderField: "X-SlopZooka-Request-ID")
        if response.statusCode >= 400 { log.warn("http.completed", fields) }
        else if method != "GET" { log.info("http.completed", fields) }
    }

    func failed(_ error: Error) {
        guard (responseStatus ?? 0) < 400 else { return } // The HTTP failure was already recorded.
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            log.info("http.cancelled", ["durationMs": String(durationMs)])
            return
        }
        // Server bodies remain with the caller; diagnostics only retain error type/code.
        log.warn("http.failed", ["errorType": String(describing: type(of: error)), "code": String((error as NSError).code), "durationMs": String(durationMs)])
    }
}

struct ConnectedHost: Equatable {
    let id: String
    var revision = UUID()
}

// Foundation delivers these delegate calls on the main run loop used by start().
extension CompanionClient: @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private func key(_ service: NetService) -> String { "\(service.name)|\(service.type)|\(service.domain)" }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        services[key(service)] = service
        service.resolve(withTimeout: 5)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeValue(forKey: key(service))?.stop()
        companions.removeAll { $0.id == key(service) }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        discoveryError = "Bonjour search failed: \(errorDict)"
        slzLog(discoveryError!)
    }
    func netServiceDidResolveAddress(_ service: NetService) {
        guard connectionMethod == .localNetwork else { return }
        guard services[key(service)] === service, service.port > 0,
            let name = service.hostName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
        let hostname = name.hasSuffix(".") ? String(name.dropLast()) : name
        let addresses = (service.addresses ?? []).compactMap { data -> String? in
            data.withUnsafeBytes { bytes in
                guard let address = bytes.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return nil }
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(data.count), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0
                    else { return nil }
                let ip = String(cString: buffer)
                return ip.contains(":") ? "[\(ip)]:\(service.port)" : "\(ip):\(service.port)"
            }
        }
        var seen = Set<String>()
        let candidates = (["\(hostname):\(service.port)"] + addresses).filter { seen.insert($0).inserted }
        discoveryError = nil
        companions.removeAll { $0.id == key(service) }
        let computerName = service.txtRecordData()
            .flatMap { NetService.dictionary(fromTXTRecord: $0)["computerName"] }
            .flatMap { String(data: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        companions.append(DiscoveredCompanion(id: key(service),
            name: computerName.flatMap { $0.isEmpty ? nil : $0 } ?? service.name, candidateHosts: candidates))
        companions.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        slzLog("bonjour resolved service name=\(service.name) host=\(candidates[0])")
        if defaults.string(forKey: "companionHost") != nil {
            Task { [weak self] in await self?.maybeAutoConnect(candidateHosts: candidates) }
        }
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard services[key(sender)] === sender else { return }
        services.removeValue(forKey: key(sender))
        slzLog("bonjour resolve failed name=\(sender.name): \(errorDict)")
    }
}

/// A host credential is reusable only on routes explicitly paired with that host.
/// An unauthenticated health response never grants a new route access to its token.
@MainActor
struct CompanionCredentials {
    let read: (String) -> String?
    let write: (String, String) throws -> Void

    static let live = CompanionCredentials(read: { key in
        var query = keychainQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }, write: { key, value in
        let query = keychainQuery(key)
        let data = Data(value.utf8)
        let updated = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw CompanionError(message: "Could not save pairing in Keychain") }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw CompanionError(message: "Could not save pairing in Keychain")
        }
    })

    func hostID(for url: URL) -> String? { read("route:\(Self.origin(url))") }
    func token(for url: URL) -> String? {
        let origin = Self.origin(url)
        if let hostID = read("route:\(origin)") { return read("host:\(hostID)") }
        // Preserve the exact origin spelling used by the old Keychain format.
        let legacy = "\(url.scheme ?? "http")://\(url.host ?? ""):\(url.port ?? (url.scheme == "https" ? 443 : 80))"
        return read(legacy) ?? read(origin)
    }
    func migrate(_ url: URL, hostID: String) throws {
        let origin = Self.origin(url)
        if let bound = read("route:\(origin)"), bound != hostID {
            throw CompanionError(message: "This address belongs to a different Mac. Pair it again.")
        }
        guard let token = token(for: url) else { return }
        if read("host:\(hostID)") == nil { try write("host:\(hostID)", token) }
        try write("route:\(origin)", hostID)
    }
    func pair(_ url: URL, hostID: String, token: String) throws {
        try write("host:\(hostID)", token)
        try write("route:\(Self.origin(url))", hostID)
    }
    private static func origin(_ url: URL) -> String {
        "\(url.scheme?.lowercased() ?? "http")://\(url.host?.lowercased() ?? ""):\(url.port ?? (url.scheme == "https" ? 443 : 80))"
    }
    private static func keychainQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "SlopZooka.Companion", kSecAttrAccount as String: key]
    }
}
