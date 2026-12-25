import VayuSetuCore
import Foundation
import Combine
import NetworkExtension
import Network
import OSLog
import UserNotifications
#if os(macOS)
import AppKit
#endif

@MainActor final class TunnelController: ObservableObject {
    @Published var stage: ConnectionStage = .disconnected
    @Published var evidence: [Evidence] = []
    @Published var history: [SessionRecord] = []
    @Published var checkingHealth = false
    private var statsRecordedAt: Date?
    @Published var autoReconnect = true
    @Published var notificationsEnabled = false
    private var notificationPermissionRequestID = UUID()
    @Published var usageBudgetMB = 0 { didSet { StorageContext.defaults.set(usageBudgetMB, forKey: "usage-budget-mb") } }
    private var usageAlerted = false
    @Published var allowLAN = false
    /// The backup encrypted resolver for the next connection, set by the store; nil means none.
    var fallbackDNS: (endpoint: String, bootstrap: [String])?
    @Published var retryAttempt = 0
    private let logger = Logger(subsystem: "app.vayusetu.ios.preview", category: "connection")
    private let pathMonitor = NWPathMonitor()
    private var wantedConnection = false
    private var retryTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var sampleTask: Task<Void, Never>?
    private var lifecycleID = UUID()
    private var sessionID: UUID?
    private var sessionStart: Date?
    private var sessionStartedAt: ContinuousClock.Instant?
    private var sessionElapsedOffset: Int64 = 0
    @Published var retryLimit = 3 { didSet { StorageContext.defaults.set(retryLimit, forKey: "retry-limit") } }
    @Published var connectionTimeout = 30 { didSet { StorageContext.defaults.set(connectionTimeout, forKey: "connection-timeout") } }
    private var retryPolicy: RetryPolicy { RetryPolicy(maximumAttempts: retryLimit) }
    private var pathAvailable = true
    private var pathSignature = ""
    @Published var statusObservedAt: Date?
    @Published var status: NEVPNStatus = .invalid {
        didSet {
            // Each time a tunnel comes up it is a new session, so evidence from an earlier one is never attributed to this one.
            if status == .connected, oldValue != .connected { sessionGeneration += 1; resolverSamples = [] }
            if status == .disconnected || status == .invalid { resolverSamples = [] }
        }
    }
    /// Counts tunnel sessions since the app started. It changes when a tunnel connects, never in between.
    private(set) var sessionGeneration = 0
    @Published var busy = false
    @Published var ready = false
    @Published var message = ""
    @Published var stats: TunnelStats? { didSet { noteResolverSample(); ensureRulesDelivered() } }
    /// Readings of the tunnel's resolver counters, newest last, for the current session only.
    private(set) var resolverSamples: [ResolverSample] = []
    /// Whether the running tunnel was started with DNS filtering on (a tunnel started without it holds no rules by design). Learned from
    /// the saved tunnel secret, so it is also right for a tunnel that was already running when the app was opened or updated.
    private var filteringKnown: Bool?
    private func filteringRequested() -> Bool {
        if let known = filteringKnown { return known }
        let secret = (try? Vault.get("active-tunnel")).flatMap { try? JSONDecoder().decode(TunnelSecret.self, from: $0) }
        let value = secret?.filtering == true
        filteringKnown = value
        return value
    }
    #if os(macOS)
    private var rulesResendAt = Date.distantPast
    private var rulesResends = 0
    /// How many rules the app last handed the tunnel, and the identity (a short hash) of that exact set. A tunnel that reports a different
    /// number or a different identity did not take them (an older component cannot read a newer rules file, or still holds a previous set
    /// of the same size).
    private var rulesSent = 0
    private var rulesSentIdentity = ""
    private var rulesSentAny = false
    private var identityNoted = false
    private var unreadableNoted = false
    /// The Mac tunnel cannot read the app's rules file, so the app hands it the rules in a message, once when it connects and once more three
    /// seconds later. If neither arrived (the message is sent without any reply), the tunnel answers every lookup unfiltered and DNS never
    /// verifies. The tunnel reports how many rules it holds and a short identity of them, so when they differ from what the app sent (or, after an empty
    /// set was sent, it still holds rules), send again, five seconds apart and at most eight times, and write each try in the connection log.
    private func ensureRulesDelivered() {
        guard status == .connected, filteringRequested(), let counters = stats?.dnsCounters else { return }
        // The count alone cannot tell two different snapshots apart, so the tunnel also reports an identity for what it holds. A tunnel
        // from before that field existed reports none: with the same count that is noted once (its component may be older) and not resent.
        let state = counters.rulesDelivery(count: rulesSent, identity: rulesSentIdentity, sentAny: rulesSentAny)
        if state == .identityUnknown, !identityNoted {
            identityNoted = true
            record("The tunnel holds \(rulesSent) DNS filter rules, the number the app sent, but its component is older and cannot say whether they are the same rules. Switching protection off and on again lets macOS replace it.", severity: .warning, category: "dns")
        }
        if state == .held || state == .identityUnknown { rulesResends = 0; rulesFailureLogged = false; return }
        if rulesResends >= 8 { noteRulesNotDelivered(); return }
        // An unreadable rules file cannot be sent again; reloadDNSRules says so once and sends nothing, so no "try n of 8" is counted for it.
        guard DNSRuleStore.loadIfReadable() != nil else { reloadDNSRules(); return }
        // With nothing to send there is normally nothing to resend, except an empty set the tunnel did not take (it still holds the old rules).
        let clearing = rulesSentAny && rulesSent == 0 && state == .different
        guard Date().timeIntervalSince(rulesResendAt) > 5, DNSRuleStore.hasRules || clearing else { return }
        rulesResendAt = Date(); rulesResends += 1
        let held = Int(counters.rules)
        record(held == 0 ? "The tunnel holds no DNS filter rules; sending them again (try \(rulesResends) of 8)." : clearing ? "The tunnel still holds \(held) DNS filter rules after the app turned filtering lists off; sending the empty set again (try \(rulesResends) of 8)." : "The tunnel holds \(held) DNS filter rules, not the \(rulesSent) rules the app sent (or a different set of them); sending them again (try \(rulesResends) of 8).", severity: .warning, category: "dns")
        reloadDNSRules()
    }
    private func noteRulesNotDelivered() {
        guard rulesResends >= 8, !rulesFailureLogged else { return }
        rulesFailureLogged = true
        record(rulesSent == 0 ? (Int(stats?.dnsCounters?.rules ?? 0) > 0 ? "The tunnel still holds DNS filter rules after the app turned its lists off." : "The tunnel holds no DNS filter rules and the app has none to send.") : "The tunnel still does not hold the app's DNS filter rules. Its component may be older than the app: switching protection off and on again lets macOS replace it.", severity: .error, category: "dns")
    }
    private var rulesFailureLogged = false
    #else
    private func ensureRulesDelivered() {}
    #endif
    private func noteResolverSample() {
        guard let wire = stats?.dnsCounters?.upstream, status == .connected else { return }
        let rtt = wire.rtt.map { Int(clamping: $0) }
        resolverSamples = ResolverWindow.appending(resolverSamples, ResolverSample(date: Date(), answered: Int(clamping: wire.answered), timeouts: Int(clamping: wire.timeouts), errors: Int(clamping: wire.errors),
                                                                                    cacheHits: Int(clamping: wire.cacheHits), rtt: rtt, generation: Int(clamping: wire.generation)))
    }
    /// What the tunnel's resolver did over the last ten minutes, or nil when the tunnel does not report it (an older tunnel, or no tunnel).
    func resolverHealth(now: Date = Date()) -> ResolverHealth? {
        ResolverWindow.health(resolverSamples, now: now, blockedLocally: Int(clamping: stats?.dnsCounters?.blocked ?? 0))
    }
    /// Monotonic sample number used by DNS activity ingestion. The counters are cumulative,
    /// so observing only their value can be coalesced by SwiftUI when a sample is unchanged.
    @Published private(set) var statsSampleRevision = 0
    @Published var configuredProfile: UUID?
    @Published var activeMode: RoutingMode?
    @Published var events: [String] = []
    @Published var structuredEvents: [ConnectionEvent] = []
    @Published var trafficPoints: [TrafficPoint] = []
    private var logWritable = true
    @Published private(set) var rateSampleAvailable = false
    /// Seconds since the tunnel last reported statistics, or nil when it has not.
    var statsAge: TimeInterval? { statsRecordedAt.map { Date().timeIntervalSince($0) } }
    var uptimeSeconds: Double? { sessionStartedAt.map { Double($0.duration(to: .now).components.seconds) } }
    var ratesAvailable: Bool { rateSampleAvailable && status == .connected && statsRecordedAt.map { Date().timeIntervalSince($0) < 10 } == true }
    @Published var receivedPerSecond: Double = 0
    @Published var sentPerSecond: Double = 0
    private var lastSample: (ContinuousClock.Instant, TunnelStats)?
    private var statusRevision: UInt64 = 0
    private var statsPending = false
    private var manager: NEVPNManager?
    @Published private(set) var protocolName = "WireGuard"
    private var observer: NSObjectProtocol?
    #if os(macOS)
    private var workspaceObservers: [NSObjectProtocol] = []
    private var savedPreferencesSanitized = false
    #endif
    /// Read once: whether this copy is signed to run a VPN cannot change while it runs, and views ask on every update.
    static var available: Bool { cachedAvailable }
    private static let cachedAvailable: Bool = {
        #if VPN_ENABLED
        #if os(macOS)
        // Unsigned host builds must not attempt activation or mutate VPN preferences.
        return EmbeddedMacProfile.present(in: Bundle.main.bundleURL)
        #else
        return true
        #endif
        #else
        return false
        #endif
    }()
    var running: Bool { [.connected, .connecting, .reasserting, .disconnecting].contains(status) }
    var statusText: String {
        guard Self.available else { return "Preview build" }
        return stage.title
    }

    private var providerID: String { (Bundle.main.bundleIdentifier ?? "app.vayusetu.ios") + ".tunnel" }
    init() {
        restoreHistory()
        usageBudgetMB = max(0, min(100_000, StorageContext.defaults.integer(forKey: "usage-budget-mb")))
        retryLimit = max(1, min(10, StorageContext.defaults.object(forKey: "retry-limit") as? Int ?? 3))
        connectionTimeout = max(10, min(120, StorageContext.defaults.object(forKey: "connection-timeout") as? Int ?? 30))
        let logURL = LocalFiles.url("connection-events.json")
        if FileManager.default.fileExists(atPath: logURL.path) {
            do {
                structuredEvents = Array(try JSONDecoder().decode([ConnectionEvent].self, from: LocalFiles.read(logURL, maximum: 256_000)).prefix(500))
                events = Array(structuredEvents.prefix(100).map(\.display))
            } catch { logWritable = false; message = "Stored logs could not be read; the original file has been preserved." }
        }
        notificationsEnabled = StorageContext.defaults.bool(forKey: "connection-notifications")
        autoReconnect = StorageContext.defaults.object(forKey: "auto-reconnect") as? Bool ?? true
        allowLAN = StorageContext.defaults.bool(forKey: "allow-lan")
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let signature = "\(available)-\(path.usesInterfaceType(.wifi))-\(path.usesInterfaceType(.cellular))-\(path.usesInterfaceType(.wiredEthernet))-\(path.supportsIPv4)-\(path.supportsIPv6)"
            Task { @MainActor in
                guard let self else { return }
                // The first callback only establishes the baseline; it is not a network change.
                let changed = !self.pathSignature.isEmpty && self.pathSignature != signature; self.pathSignature = signature
                let wasAvailable = self.pathAvailable; self.pathAvailable = available
                if changed {
                    self.evidence = []; self.healthTask?.cancel(); self.checkingHealth = false
                    if self.status == .connected { self.stage = .tunnelEstablished }
                    if !available && self.wantedConnection { self.stage = .suspended }
                    else if available && self.wantedConnection && self.status == .disconnected { self.scheduleRetry() }
                    // Wi-Fi/cellular flaps change the path without losing the network; say what happened, and do not repeat it within 30 s.
                    let text = available == wasAvailable ? "Network path changed; verification reset" : available ? "Network availability restored; verification reset" : "Network unavailable; verification reset"
                    if !(self.structuredEvents.first.map { $0.message == text && Date().timeIntervalSince($0.timestamp) < 30 } ?? false) { self.record(text) }
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "VayuSetu.ConnectionPath"))
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshStatus() }
        }
        #if os(macOS)
        let notifications = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            notifications.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.healthTask?.cancel(); self.checkingHealth = false; self.evidence = []
                    if self.wantedConnection { self.stage = .suspended }
                    self.record("System sleep; verification invalidated")
                }
            },
            notifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.evidence = []; self.refreshStatus()
                    if self.wantedConnection && self.status == .disconnected { self.scheduleRetry() }
                    self.record("System wake; connection requires verification")
                }
            }
        ]
        #endif
        Task { await load() }
    }
    deinit {
        #if os(macOS)
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        #endif
        pathMonitor.cancel(); retryTask?.cancel(); watchdog?.cancel(); healthTask?.cancel(); sampleTask?.cancel(); if let observer { NotificationCenter.default.removeObserver(observer) } }
    func record(_ text: String, severity: ConnectionEvent.Severity = .info, category: String = "connection") {
        // Callers supply fixed, sanitized messages; raw errors and configuration text never enter this store.
        let event = ConnectionEvent(id: UUID(), timestamp: Date(), session: sessionID, severity: severity, category: category, message: text)
        structuredEvents.insert(event, at: 0); structuredEvents = Array(structuredEvents.prefix(500))
        events = Array(structuredEvents.prefix(100).map(\.display))
        if logWritable {
            do { try LocalFiles.write(JSONEncoder().encode(structuredEvents), to: LocalFiles.url("connection-events.json")) }
            catch { logWritable = false; message = "Local log storage is unavailable. Events remain in memory." }
        }
        switch severity {
        case .info: logger.info("\(text, privacy: .public)")
        case .warning: logger.warning("\(text, privacy: .public)")
        case .error: logger.error("\(text, privacy: .public)")
        }
    }
    func clearLogs() {
        do {
            let url = LocalFiles.url("connection-events.json")
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            events = []; structuredEvents = []; logWritable = true
        } catch { message = "Could not remove saved connection logs." }
    }
    var logReport: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(structuredEvents)).flatMap { String(data: $0, encoding: .utf8) } ?? "Report unavailable."
    }
    /// A saved WireGuard or local-DNS entry that belongs to this run. A UI-test run sees only the entries it made itself,
    /// and a normal run never sees (or removes) those, so the installed app's own VPN entries are untouchable from a test.
    private func sharesProvider(_ manager: NETunnelProviderManager) -> Bool {
        (manager.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == providerID
    }
    /// In a UI-test run: another entry of this app is on, so starting a test tunnel would make iOS switch it off.
    private func displacesInstalledTunnel(_ all: [NETunnelProviderManager]) async -> Bool {
        guard StorageContext.isActive else { return false }
        let packet = all.contains { item in
            guard sharesProvider(item), !ours(item) else { return false }
            return item.isEnabled || item.isOnDemandEnabled || [.connected, .connecting, .reasserting].contains(item.connection.status)
        }
        if packet { return true }
        // The installed app's native IKEv2 entry is switched off by iOS and macOS too when another VPN starts.
        let native = NEVPNManager.shared(); try? await native.loadFromPreferences()
        return native.isEnabled || native.isOnDemandEnabled || [.connected, .connecting, .reasserting].contains(native.connection.status)
    }
    private func ours(_ manager: NETunnelProviderManager) -> Bool {
        guard sharesProvider(manager), let proto = manager.protocolConfiguration as? NETunnelProviderProtocol else { return false }
        return StorageContext.owns(proto.providerConfiguration)
    }
    #if DEBUG
    private static var entryPrefix: String { StorageContext.isActive ? "VayuSetu UITest · " : "VayuSetu · " }
    #else
    private static var entryPrefix: String { "VayuSetu · " }
    #endif
    /// True once the saved tunnel state has been read, or false if that takes longer than `timeout`.
    func waitUntilReady(timeout: TimeInterval = 5) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while !ready && Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
        return ready
    }
    func load() async {
        defer { ready = true }
        guard Self.available else { return }
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            #if os(macOS)
            // Remove secrets written by older builds before an unattended restart can reuse them.
            for owned in all where ours(owned) {
                guard let saved = owned.protocolConfiguration as? NETunnelProviderProtocol else { continue }
                var configuration = saved.providerConfiguration ?? [:]
                let legacyValue = configuration.removeValue(forKey: "secret")
                let hadSecret = legacyValue != nil
                if hadSecret || owned.isOnDemandEnabled {
                    if let legacySecret = legacyValue as? String, try Vault.get("active-tunnel") == nil {
                        guard let data = Data(base64Encoded: legacySecret), data.count <= 128_000,
                              (try? JSONDecoder().decode(TunnelSecret.self, from: data)) != nil else {
                            throw AppIssue(message: "Saved VPN credentials could not be migrated.")
                        }
                        try Vault.put(data, account: "active-tunnel")
                    }
                    saved.providerConfiguration = configuration
                    owned.protocolConfiguration = saved
                    owned.isOnDemandEnabled = false
                    owned.onDemandRules = []
                    try await owned.saveToPreferences()
                    try await owned.loadFromPreferences()
                    guard (owned.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["secret"] == nil,
                          !owned.isOnDemandEnabled else { throw AppIssue(message: "Saved VPN credentials could not be removed.") }
                }
            }
            savedPreferencesSanitized = true
            #endif
            let wireguard = all.first { ours($0) }
            let native = NEVPNManager.shared()
            try? await native.loadFromPreferences()
            let ownedNative = !StorageContext.isActive && native.localizedDescription?.hasPrefix("VayuSetu IKEv2 · ") == true && native.protocolConfiguration is NEVPNProtocolIKEv2
            let nativeRunning = [.connected, .connecting, .reasserting, .disconnecting].contains(native.connection.status)
            let wireguardRunning = wireguard.map { [.connected, .connecting, .reasserting, .disconnecting].contains($0.connection.status) } ?? false
            manager = ownedNative && nativeRunning ? native : wireguardRunning ? wireguard : ownedNative && StorageContext.defaults.string(forKey: "last-vpn-adapter") == "IKEv2" ? native : wireguard
            protocolName = manager?.protocolConfiguration is NEVPNProtocolIKEv2 ? "IKEv2" : "WireGuard"
            if protocolName == "IKEv2" {
                configuredProfile = native.localizedDescription?.components(separatedBy: " · ").last.flatMap(UUID.init(uuidString:))
                activeMode = nil
            }
            if let config = (manager?.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration {
                configuredProfile = (config["profileID"] as? String).flatMap(UUID.init(uuidString:))
                activeMode = (config["mode"] as? String).flatMap(RoutingMode.init(rawValue:))
                if config["runtime"] as? String == "dnsOnly" { protocolName = "Local DNS" }
            }
            if activeMode == .dnsFirst, let manager {
                manager.isOnDemandEnabled = false
                try await manager.saveToPreferences()
                manager.connection.stopVPNTunnel()
                message = RoutingMode.directDNSUnavailable
                record("Unsupported saved direct-DNS configuration disabled")
            }
            refreshStatus()
        } catch { message = "Could not load VPN preferences. Check Network Extension signing and try again." }
    }
    func refreshStatus() {
        if Self.available { statusObservedAt = Date() }
        let previous = status
        let finalCounters = stats ?? lastSample?.1
        let next = manager?.connection.status ?? .invalid
        if next == .disconnected, [.connecting, .connected, .reasserting].contains(previous) {
            manager?.connection.fetchLastDisconnectError { [weak self] error in
                guard let error else { return }
                TunnelStartupEvent.record(.systemDisconnect, error: error)
                let code = (error as NSError).code
                let domain = TunnelStartupEvent.sanitizedDomain((error as NSError).domain)
                Task { @MainActor in
                    self?.message = code == 1
                        ? "The system stopped the tunnel before WireGuard completed. Disconnect other VPNs or filters, then verify the server profile and credentials."
                        : "The tunnel stopped (system error \(code)). Check the server profile, resolver, and extension signing, then reconnect."
                    self?.record("System VPN disconnect · " + domain + ":" + String(code), severity: .error)
                }
            }
        }
        if next != status { statusRevision &+= 1; status = next; lastSample = nil; rateSampleAvailable = false; receivedPerSecond = 0; sentPerSecond = 0 }
        if status != .connected { stats = nil; healthTask?.cancel(); checkingHealth = false; evidence = [] }
        if next != previous {
            switch next {
            case .connected:
                stage = .tunnelEstablished; retryAttempt = 0; watchdog?.cancel(); trafficPoints = []; usageAlerted = false
                if sessionID == nil { sessionID = UUID(); let began = manager?.connection.connectedDate ?? Date(); sessionStart = began; sessionElapsedOffset = Int64(max(0, Date().timeIntervalSince(began))); sessionStartedAt = .now }
                startSampling()
                if lookupsOn { Task { try? await Task.sleep(for: .seconds(2)); self.pushLookupSetting() } }
                if domainCounting { Task { try? await Task.sleep(for: .seconds(2)); self.pushDomainSetting() } }
                #if os(macOS)
                rulesResends = 0; rulesResendAt = Date(); filteringKnown = nil; rulesSentAny = false; identityNoted = false; rulesFailureLogged = false
                reloadDNSRules()   // the root tunnel cannot read this user's App Group file, so hand it the rules
                Task { try? await Task.sleep(for: .seconds(3)); self.reloadDNSRules() }   // once more: the tunnel may not have been ready for the first message
                #endif
            case .connecting: stage = .connecting
            case .reasserting: stage = .reconnecting
            case .disconnecting: stage = .disconnecting
            case .disconnected, .invalid:
                finishSession(totals: finalCounters); sampleTask?.cancel()
                stage = .disconnected
                if wantedConnection {
                    // This start attempt is over, so its deadline is too: left running it would report a missed deadline long after the real
                    // outcome and under the wrong cause.
                    watchdog?.cancel()
                    scheduleRetry()
                    if case .failed(let reason) = StartAttempt.outcome(wasStarting: previous == .connecting || previous == .reasserting, connectionWanted: wantedConnection,
                                                                      retryScheduled: retryTask != nil, autoReconnect: autoReconnect) { failStartAttempt(reason) }
                }
            default: break
            }
            // The first read after launch is the baseline, not a transition worth logging.
            if !(previous == .invalid && next == .disconnected) { record(statusText) }
            if next == .connected || next == .disconnected { notifyStatusChange() }
        }
    }
    func setNotifications(_ enabled: Bool) {
        let requestID = UUID()
        notificationPermissionRequestID = requestID
        if !enabled {
            notificationsEnabled = false
            StorageContext.defaults.set(false, forKey: "connection-notifications")
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["connection-status"])
            center.removeDeliveredNotifications(withIdentifiers: ["connection-status"])
            return
        }
        Task {
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                // Disabling notifications while the OS prompt is open must win
                // over its delayed completion.
                guard notificationPermissionRequestID == requestID else { return }
                notificationsEnabled = granted
                StorageContext.defaults.set(notificationsEnabled, forKey: "connection-notifications")
                if !notificationsEnabled { message = "Connection notifications are disabled. Allow them in system notification settings." }
            } catch {
                guard notificationPermissionRequestID == requestID else { return }
                notificationsEnabled = false
                message = "Could not enable notifications. Check system notification settings."
            }
        }
    }
    private func notifyStatusChange() {
        guard notificationsEnabled else { return }
        // refreshStatus invokes this only on a state change. Throttling opposite
        // states leaves a stale disconnection warning after a successful reconnect.
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["connection-status"])
        center.removeDeliveredNotifications(withIdentifiers: ["connection-status"])
        let content = UNMutableNotificationContent()
        content.title = "VayuSetu"
        content.body = status == .connected ? "VPN tunnel established. Routing and DNS protection still need verification." : "VPN disconnected. Check the connection before continuing."
        let request = UNNotificationRequest(identifier: "connection-status", content: content, trigger: nil)
        center.add(request) { _ in }
    }
    func connect(profile: SavedProfile, configuration: Data, resolver: String, mode: RoutingMode, onDemand: Bool, strictRouting: Bool, requireNativeIPv6: Bool = false, bootstrapAddresses: [String] = [], filtering: Bool = false, dnsUpstreamDirect: Bool = false, applyResolver: Bool = true) async {
        #if os(macOS)
        guard savedPreferencesSanitized else { message = "Saved VPN preferences could not be secured. Reopen VayuSetu after unlocking this Mac."; return }
        #endif
        guard ready, !busy, !running else { return }
        guard mode.supported else { stage = .blocked; message = RoutingMode.directDNSUnavailable; return }
        guard Self.available else { message = "Use the VayuSetuVPN scheme with a developer team that supports Network Extensions. This preview build cannot create a VPN."; return }
        if requireNativeIPv6 {
            guard profile.fullTunnel, profile.addresses.contains(where: { ProfileParser.ipFamily(String($0.split(separator: "/")[0])) == 6 }) else { stage = .blocked; message = "This policy requires a native IPv6 interface and full IPv6 default route. Choose a dual-stack profile."; return }
        }
        busy = true; defer { busy = false }
        stage = .validating; lifecycleID = UUID(); evidence = []
        retryTask?.cancel(); retryTask = nil; watchdog?.cancel(); wantedConnection = true; retryAttempt = 0
        var oldSecret: Data?
        var secretRead = false
        var setupStep = "load-wireguard-preferences"
        let operationID = lifecycleID
        let mgr: NETunnelProviderManager
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            // Only one tunnel of this app can be on, so a test connection would switch off the installed app's own one.
            if await displacesInstalledTunnel(all) { wantedConnection = false; stage = .blocked; message = "A VPN of the installed app is on. UI tests do not connect while it is."; return }
            let owned = all.filter { ours($0) }
            mgr = owned.first(where: { ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration?["profileID"] as? String == profile.id.uuidString }) ?? owned.first ?? NETunnelProviderManager()
        } catch { wantedConnection = false; stage = .failed; message = "Could not load the saved WireGuard configuration. Retry after unlocking the device."; return }
        let oldProtocol = mgr.protocolConfiguration?.copy() as? NEVPNProtocol
        let oldRules = mgr.onDemandRules; let oldOnDemand = mgr.isOnDemandEnabled; let oldEnabled = mgr.isEnabled
        do {
            oldSecret = try Vault.get("active-tunnel"); secretRead = true
            setupStep = "load-native-preferences"
            let native = NEVPNManager.shared(); try await native.loadFromPreferences()
            if !StorageContext.isActive, native.localizedDescription?.hasPrefix("VayuSetu IKEv2 · ") == true {
                guard ![NEVPNStatus.connected, .connecting, .reasserting, .disconnecting].contains(native.connection.status) else { throw AppIssue(message: "The native VPN is still active. Disconnect it first.") }
                if native.isOnDemandEnabled || native.isEnabled {
                    setupStep = "disable-native-adapter"
                    native.isOnDemandEnabled = false; native.isEnabled = false
                    try await native.saveToPreferences()
                    try await native.loadFromPreferences()
                    guard !native.isOnDemandEnabled, !native.isEnabled else {
                        throw AppIssue(message: "The previous IKEv2 adapter could not be disabled. WireGuard was not started.")
                    }
                }
            }
            #if os(macOS)
            // Only one packet tunnel can reliably own the default route. A
            // competing provider otherwise makes this tunnel stop with a
            // generic system error (for example while Surfshark is active).
            let activeForeign = try await NETunnelProviderManager.loadAllFromPreferences().first { item in
                guard let proto = item.protocolConfiguration as? NETunnelProviderProtocol,
                      proto.providerBundleIdentifier != self.providerID else { return false }
                return [.connected, .connecting, .reasserting, .disconnecting].contains(item.connection.status)
            }
            if activeForeign != nil {
                throw AppIssue(message: "Another VPN tunnel is active. Disconnect it before starting VayuSetu.")
            }
            #endif
            guard mode.supported else { throw AppIssue(message: RoutingMode.directDNSUnavailable) }
            guard let text = String(data: configuration, encoding: .utf8) else { throw AppIssue(message: "Invalid profile encoding.") }
            try ProfileParser.validateTunnel(ProfileParser.parse(text)); if applyResolver { _ = try DNSService.endpoint(resolver) }
            #if os(macOS)
            // The tunnel looks up the server's name just as it starts, while the system's DNS may still point at a tunnel that is being
            // replaced; that lookup then stalls and the start never finishes. Looking the name up here, now, avoids it.
            let pinned = await Self.pinningEndpoints(in: text)
            #else
            let pinned = text
            #endif
            filteringKnown = filtering; let secret = try JSONEncoder().encode(TunnelSecret(wireguard: pinned, resolver: resolver, mode: mode, requireNativeIPv6: requireNativeIPv6, resolverBootstrapAddresses: bootstrapAddresses.isEmpty ? nil : try ResolverBootstrap.validated(bootstrapAddresses), requireStrictRouting: strictRouting, filtering: filtering ? true : nil, dnsUpstreamDirect: dnsUpstreamDirect ? true : nil, applyResolver: applyResolver ? nil : false, fallbackResolver: fallbackDNS?.endpoint, fallbackBootstrapAddresses: (fallbackDNS?.bootstrap.isEmpty ?? true) ? nil : fallbackDNS?.bootstrap))
            stage = .preparing
            if mgr.isOnDemandEnabled {
                mgr.isOnDemandEnabled = false
                try await mgr.saveToPreferences()
                guard ![NEVPNStatus.connected, .connecting, .reasserting, .disconnecting].contains(mgr.connection.status) else { throw AppIssue(message: "Disconnect before changing the active configuration.") }
            }
            guard lifecycleID == operationID, wantedConnection else { throw CancellationError() }
            try Vault.put(secret, account: "active-tunnel")
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = providerID; proto.serverAddress = profile.endpoints.first ?? "WireGuard"
            proto.passwordReference = try Vault.reference("active-tunnel")
            proto.providerConfiguration = StorageContext.tagged(["profileID": profile.id.uuidString, "mode": mode.rawValue])
            proto.disconnectOnSleep = false
            // Strict routing requests iOS capture during tunnel reassertion; documented OS exceptions remain.
            proto.includeAllNetworks = mode == .vpnFirst && strictRouting
            RoutingSecurityPolicy.apply(to: proto, strict: strictRouting, allowLAN: allowLAN)
            StorageContext.defaults.set(allowLAN, forKey: "allow-lan")
            StorageContext.defaults.set(autoReconnect, forKey: "auto-reconnect")
            mgr.protocolConfiguration = proto; mgr.localizedDescription = Self.entryPrefix + profile.name
            #if os(macOS)
            let effectiveOnDemand = false // On-demand starts have no in-memory secret.
            mgr.isEnabled = true; mgr.isOnDemandEnabled = false; mgr.onDemandRules = []
            #else
            let effectiveOnDemand = onDemand || strictRouting
            mgr.isEnabled = true; mgr.isOnDemandEnabled = effectiveOnDemand
            if effectiveOnDemand { mgr.onDemandRules = TrustedNetworks.rules(strict: strictRouting) }
            else { mgr.onDemandRules = [] }
            #endif
            setupStep = "save-wireguard-preferences"
            try await mgr.saveToPreferences()
            setupStep = "read-back-wireguard-preferences"
            try await mgr.loadFromPreferences()
            guard lifecycleID == operationID, wantedConnection else { throw CancellationError() }
            guard let saved = mgr.protocolConfiguration as? NETunnelProviderProtocol,
                  saved.includeAllNetworks == (mode == .vpnFirst && strictRouting),
                  RoutingSecurityPolicy.matches(saved, strict: strictRouting, allowLAN: allowLAN),
                  mgr.isEnabled, mgr.isOnDemandEnabled == effectiveOnDemand,
                  RoutingSecurityPolicy.matchesOnDemand(mgr.onDemandRules, enabled: effectiveOnDemand, trusted: TrustedNetworks.active(strict: strictRouting)) else {
                throw AppIssue(message: "Saved routing policy differs from the requested policy.")
            }
            manager = mgr; configuredProfile = profile.id; activeMode = mode; protocolName = "WireGuard"; StorageContext.defaults.set("WireGuard", forKey: "last-vpn-adapter")
            setupStep = "start-wireguard-tunnel"
            try await startRegisteredTunnel(mgr, operation: operationID, secret: secret) {
                guard let saved = mgr.protocolConfiguration as? NETunnelProviderProtocol else { return false }
                return saved.providerBundleIdentifier == self.providerID && saved.passwordReference == proto.passwordReference &&
                    saved.providerConfiguration?["profileID"] as? String == profile.id.uuidString &&
                    saved.providerConfiguration?["secret"] == nil &&
                    saved.includeAllNetworks == proto.includeAllNetworks &&
                    RoutingSecurityPolicy.matches(saved, strict: strictRouting, allowLAN: self.allowLAN) &&
                    mgr.isOnDemandEnabled == effectiveOnDemand &&
                    RoutingSecurityPolicy.matchesOnDemand(mgr.onDemandRules, enabled: effectiveOnDemand, trusted: TrustedNetworks.active(strict: strictRouting))
            }
            record("Connection requested · \(mode.title)")
            refreshStatus(); armWatchdog(); message = ""
        } catch {
            let ns = error as NSError
            let failure = (error as? AppIssue)?.message ?? TunnelStartupEvent.sanitizedDomain(ns.domain) + ":" + String(ns.code)
            record("WireGuard setup failed at " + setupStep + " · " + failure, severity: .error)
            wantedConnection = false; stage = .failed
            guard secretRead else { message = "Could not access active credentials. Unlock the device and retry."; return }
            mgr.protocolConfiguration = oldProtocol; mgr.onDemandRules = oldRules
            mgr.isOnDemandEnabled = oldOnDemand; mgr.isEnabled = oldEnabled
            do {
                if let oldSecret { try Vault.put(oldSecret, account: "active-tunnel") } else { try Vault.delete("active-tunnel") }
                if oldProtocol != nil { try await mgr.saveToPreferences() }
                else { try await mgr.removeFromPreferences() }
                record("Connection setup failed; previous configuration restored", severity: .error)
            } catch { let ns = error as NSError; record("Configuration rollback failed · " + TunnelStartupEvent.sanitizedDomain(ns.domain) + ":" + String(ns.code), severity: .error); message = "Rollback failed. Remove the saved VPN configuration in system VPN settings before retrying."; return }
            message = "VPN setup failed. Check provisioning, the VPN permission prompt, profile and resolver."
        }
    }
    var localDNSRunning: Bool { running && protocolName == "Local DNS" }

    /// Replaces each `Endpoint = name:port` with the address the name resolves to now (IPv4 first). A name that does not resolve in a few
    /// seconds is left as it is, so the tunnel can still try on its own. The saved profile is not changed.
    nonisolated static func pinningEndpoints(in text: String) async -> String {
        await Task.detached(priority: .userInitiated) { () -> String in
            var out: [String] = []
            for line in text.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.lowercased().hasPrefix("endpoint"), let equals = trimmed.firstIndex(of: "=") else { out.append(line); continue }
                let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
                guard let colon = value.lastIndex(of: ":"), !value.hasPrefix("[") else { out.append(line); continue }
                let host = String(value[..<colon]), port = String(value[value.index(after: colon)...])
                guard ProfileParser.ipFamily(host) == nil, !host.isEmpty, UInt16(port) != nil,
                      let found = try? ResolverBootstrap.resolve(host: host, timeout: 4),
                      let address = found.first(where: { ProfileParser.ipFamily($0) == 4 }) ?? found.first else { out.append(line); continue }
                out.append("Endpoint = " + (address.contains(":") ? "[" + address + "]" : address) + ":" + port)
            }
            return out.joined(separator: "\n")
        }.value
    }

    // MARK: Recent lookups (local DNS tunnel only; kept in the tunnel's memory, never saved)
    @Published private(set) var lookups: [DNSQueryEntry] = []
    @Published private(set) var lookupsOn = StorageContext.defaults.bool(forKey: "dns-lookups-on")
    private var lookupTask: Task<Void, Never>?
    var lookupsAvailable: Bool { localDNSRunning && status == .connected }
    func setLookups(_ on: Bool) {
        lookupsOn = on; StorageContext.defaults.set(on, forKey: "dns-lookups-on")
        if !on { lookups = [] }
        pushLookupSetting()
    }
    /// Tells the tunnel whether to keep the list, and starts or stops asking for it.
    func pushLookupSetting() {
        lookupTask?.cancel(); lookupTask = nil
        guard lookupsAvailable, let session = manager?.connection as? NETunnelProviderSession else { return }
        try? session.sendProviderMessage(TunnelDiagnosticRequest.lookups(on: lookupsOn)) { _ in }
        guard lookupsOn else { return }
        lookupTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await self?.fetchLookups()
            }
        }
    }
    private func fetchLookups() async {
        guard lookupsAvailable, let session = manager?.connection as? NETunnelProviderSession else { return }
        let after = lookups.last?.id ?? 0
        let data: Data? = await withCheckedContinuation { continuation in
            do { try session.sendProviderMessage(TunnelDiagnosticRequest.lookupsAfter(after)) { continuation.resume(returning: $0) } } catch { continuation.resume(returning: nil) }
        }
        guard let data, let new = try? JSONDecoder().decode([DNSQueryEntry].self, from: data), !new.isEmpty else { return }
        lookups = Array((lookups + new).suffix(400))
    }
    // MARK: Optional domain history (counts per domain, collected from the tunnel and kept by the app)
    @Published private(set) var domainHistoryOn = StorageContext.defaults.bool(forKey: "domain-history-on")
    /// The live "tunnel gate" view also needs the tunnel's per-domain counts, but keeps nothing: it only draws them.
    @Published private(set) var liveGateOn = StorageContext.defaults.bool(forKey: "live-gate-on")
    var domainCounting: Bool { domainHistoryOn || liveGateOn }
    func setLiveGate(_ on: Bool) { liveGateOn = on; StorageContext.defaults.set(on, forKey: "live-gate-on"); pushDomainSetting() }
    /// True while a tunnel that filters DNS is connected: the local DNS tunnel, or a WireGuard tunnel that hosts the DNS filter.
    var domainsAvailable: Bool { status == .connected && (localDNSRunning || (protocolName == "WireGuard" && stats?.dnsCounters != nil)) }
    func setDomainHistory(_ on: Bool) { domainHistoryOn = on; StorageContext.defaults.set(on, forKey: "domain-history-on"); pushDomainSetting() }
    /// Tells the tunnel to start or stop counting per domain. The tunnel forgets this when it restarts, so it is sent again on every connect.
    func pushDomainSetting() {
        guard domainsAvailable, let session = manager?.connection as? NETunnelProviderSession else { return }
        try? session.sendProviderMessage(TunnelDiagnosticRequest.domains(on: domainCounting)) { _ in }
    }
    /// The counts since the last call (the tunnel empties its tally), or nil when the tunnel cannot be asked.
    func takeDomains() async -> [DomainCount]? {
        guard domainCounting, domainsAvailable, let session = manager?.connection as? NETunnelProviderSession else { return nil }
        let data: Data? = await withCheckedContinuation { continuation in
            do { try session.sendProviderMessage(TunnelDiagnosticRequest.domainsTake) { continuation.resume(returning: $0) } } catch { continuation.resume(returning: nil) }
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode([DomainCount].self, from: data)
    }
    /// ADR-011 spike: starts the local DNS-only tunnel. No WireGuard profile or remote server is involved,
    /// and only the virtual DNS address is routed into the tunnel. "Tunnel established" is not DNS evidence:
    /// the extension's query counters are the observation.
    /// Tells a running local DNS tunnel to reload the compiled filter snapshot.
    func reloadDNSRules() {
        // Any packet tunnel that hosts the filter (local DNS tunnel or WireGuard) reloads; others ignore the message.
        guard running, protocolName != "IKEv2", status == .connected, let session = manager?.connection as? NETunnelProviderSession else { return }
        #if os(macOS)
        // A root system extension has its own App Group container, so the snapshot travels in the message.
        // An unreadable rules file is not "no rules": sending an empty set would switch the tunnel's filtering off without a word.
        guard let snapshot = DNSRuleStore.loadIfReadable() else {
            if !unreadableNoted { unreadableNoted = true; record("The app could not read its DNS filter rules file, so it did not send anything to the tunnel (which keeps the rules it already holds).", severity: .error, category: "dns") }
            return
        }
        unreadableNoted = false
        let encoded = snapshot.encoded(); let identity = snapshot.count > 0 ? DNSRuleSnapshot.identity(ofEncoded: encoded) : ""
        if identity != rulesSentIdentity || snapshot.count != rulesSent { rulesResends = 0; rulesFailureLogged = false }   // new content gets its own tries
        rulesSent = snapshot.count; rulesSentIdentity = identity; rulesSentAny = true; rulesResendAt = Date()   // a statistics reply already in flight still carries the old count
        try? session.sendProviderMessage(TunnelDiagnosticRequest.rulesMessage(encoded: encoded)) { _ in }
        #else
        try? session.sendProviderMessage(TunnelDiagnosticRequest.reloadRules) { _ in }
        #endif
    }
    func connectDNSOnly(resolver: String, bootstrapAddresses: [String] = [], filtering: Bool = false) async {
        #if os(macOS)
        guard savedPreferencesSanitized else { message = "Saved VPN preferences could not be secured. Reopen VayuSetu after unlocking this Mac."; return }
        #endif
        guard ready, !busy, !running else { return }
        guard Self.available else { message = "Use the VayuSetuVPN scheme with a developer team that supports Network Extensions. This preview build cannot create a tunnel."; return }
        busy = true; defer { busy = false }
        stage = .validating; lifecycleID = UUID(); evidence = []
        retryTask?.cancel(); retryTask = nil; watchdog?.cancel(); wantedConnection = true; retryAttempt = 0
        let operationID = lifecycleID
        var oldSecret: Data?; var secretRead = false
        var setupStep = "load-preferences"
        let mgr: NETunnelProviderManager
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            if await displacesInstalledTunnel(all) { wantedConnection = false; stage = .blocked; message = "A VPN of the installed app is on. UI tests do not connect while it is."; return }
            let owned = all.filter { ours($0) }
            mgr = owned.first ?? NETunnelProviderManager()
        } catch { wantedConnection = false; stage = .failed; message = "Could not load the saved tunnel configuration. Retry after unlocking the device."; return }
        let oldProtocol = mgr.protocolConfiguration?.copy() as? NEVPNProtocol
        let oldRules = mgr.onDemandRules; let oldOnDemand = mgr.isOnDemandEnabled; let oldEnabled = mgr.isEnabled
        do {
            oldSecret = try Vault.get("active-tunnel"); secretRead = true
            setupStep = "validate-resolver"
            let url = try DNSService.endpoint(resolver)
            let bootstrap = bootstrapAddresses.isEmpty ? nil : try ResolverBootstrap.validated(bootstrapAddresses)
            filteringKnown = filtering; let secret = try JSONEncoder().encode(TunnelSecret(wireguard: "", resolver: url.absoluteString, mode: .vpnFirst, resolverBootstrapAddresses: bootstrap, runtime: "dnsOnly", filtering: filtering, fallbackResolver: fallbackDNS?.endpoint, fallbackBootstrapAddresses: (fallbackDNS?.bootstrap.isEmpty ?? true) ? nil : fallbackDNS?.bootstrap))
            let native = NEVPNManager.shared(); try await native.loadFromPreferences()
            guard ![NEVPNStatus.connected, .connecting, .reasserting, .disconnecting].contains(native.connection.status) else { throw AppIssue(message: "Another VPN is active. Disconnect it first; only one tunnel can run.") }
            stage = .preparing
            if mgr.isOnDemandEnabled { mgr.isOnDemandEnabled = false; try await mgr.saveToPreferences() }
            guard [NEVPNStatus.disconnected, .invalid].contains(mgr.connection.status) else { throw AppIssue(message: "Disconnect before changing the active configuration.") }
            guard lifecycleID == operationID, wantedConnection else { throw CancellationError() }
            setupStep = "save-preferences"
            try Vault.put(secret, account: "active-tunnel")
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = providerID; proto.serverAddress = "Local DNS tunnel"
            proto.passwordReference = try Vault.reference("active-tunnel")
            proto.providerConfiguration = StorageContext.tagged(["profileID": "dns-only", "mode": RoutingMode.vpnFirst.rawValue, "runtime": "dnsOnly"])
            proto.disconnectOnSleep = false; proto.includeAllNetworks = false
            mgr.protocolConfiguration = proto; mgr.localizedDescription = Self.entryPrefix + "Local DNS"
            mgr.isEnabled = true; mgr.isOnDemandEnabled = false; mgr.onDemandRules = []
            try await mgr.saveToPreferences()
            try await mgr.loadFromPreferences()
            guard lifecycleID == operationID, wantedConnection, mgr.isEnabled else { throw CancellationError() }
            manager = mgr; configuredProfile = nil; activeMode = .vpnFirst; protocolName = "Local DNS"
            setupStep = "start-tunnel"
            try await startRegisteredTunnel(mgr, operation: operationID, secret: secret) { mgr.isEnabled }
            record("Local DNS tunnel requested")
            refreshStatus(); armWatchdog(); message = ""
        } catch {
            let ns = error as NSError
            let failure = (error as? AppIssue)?.message ?? TunnelStartupEvent.sanitizedDomain(ns.domain) + ":" + String(ns.code)
            record("Local DNS tunnel setup failed at " + setupStep + " · " + failure, severity: .error)
            wantedConnection = false; stage = .failed
            guard secretRead else { message = "Could not access active credentials. Unlock the device and retry."; return }
            mgr.protocolConfiguration = oldProtocol; mgr.onDemandRules = oldRules
            mgr.isOnDemandEnabled = oldOnDemand; mgr.isEnabled = oldEnabled
            do {
                if let oldSecret { try Vault.put(oldSecret, account: "active-tunnel") } else { try Vault.delete("active-tunnel") }
                if oldProtocol != nil { try await mgr.saveToPreferences() } else { try await mgr.removeFromPreferences() }
                record("Local DNS tunnel setup failed; previous configuration restored", severity: .error)
            } catch { record("Configuration rollback failed", severity: .error); message = "Rollback failed. Remove the saved VPN configuration in system VPN settings before retrying."; return }
            message = (error as? AppIssue)?.message ?? "Local DNS tunnel setup failed. Check provisioning, the VPN permission prompt and the resolver."
        }
    }
    func connectIKEv2(_ draft: ManualVPNDraft, strict: Bool, allowLAN: Bool) async {
        // IKEv2 uses the one system-wide native entry, which a UI-test run cannot keep apart from the installed app's.
        #if DEBUG
        guard !StorageContext.isActive else { message = "IKEv2 is not available during UI tests."; return }
        #endif
        guard Self.available, !busy, !running else { message = "Disconnect the current VPN before starting IKEv2."; return }
        busy = true; defer { busy = false }
        let native = NEVPNManager.shared()
        var previous: NEVPNProtocol?
        var previousRules: [NEOnDemandRule]?
        var previousDescription: String?
        let previousManager = manager; let previousProfileID = configuredProfile; let previousName = protocolName; let previousMode = activeMode
        var previousEnabled = false
        var previousOnDemand = false
        let account = "native-ike-password-" + draft.id.uuidString
        var previousSecret: Data?
        var secretChanged = false
        var loaded = false
        var setupStep = "validate-input"
        stage = .validating; lifecycleID = UUID(); let operation = lifecycleID
        do {
            try draft.validate()
            setupStep = "load-native-preferences"
            try await native.loadFromPreferences()
            guard native.protocolConfiguration == nil || native.localizedDescription?.hasPrefix("VayuSetu IKEv2 · ") == true else { throw AppIssue(message: "Another personal VPN configuration is present. It will not be overwritten.") }
            guard ![NEVPNStatus.connected, .connecting, .reasserting, .disconnecting].contains(native.connection.status) else { throw AppIssue(message: "The native VPN is still active. Disconnect it first.") }
            previous = native.protocolConfiguration?.copy() as? NEVPNProtocol; previousRules = native.onDemandRules
            previousEnabled = native.isEnabled; previousOnDemand = native.isOnDemandEnabled; previousDescription = native.localizedDescription; loaded = true
            setupStep = "prepare-keychain-reference"
            previousSecret = try Vault.get(account)
            let reference: Data?
            if draft.authentication == "Username & Password" {
                try Vault.put(Data(draft.password.utf8), account: account); secretChanged = true; reference = try Vault.reference(account)
            } else { reference = nil }
            setupStep = "build-native-policy"
            let proto = try NativeIKEProtocolBuilder.build(draft, passwordReference: reference, strict: strict, allowLAN: allowLAN)
            guard lifecycleID == operation else { throw CancellationError() }
            // Disable only this app's other adapters, preventing competing on-demand reconnects.
            setupStep = "disable-wireguard-on-demand"
            for other in try await NETunnelProviderManager.loadAllFromPreferences() where ours(other) {
                guard [.disconnected, .invalid].contains(other.connection.status) else {
                    throw AppIssue(message: "The WireGuard adapter has not finished stopping. IKEv2 was not started.")
                }
                if other.isOnDemandEnabled || other.isEnabled {
                    other.isOnDemandEnabled = false; other.isEnabled = false
                    try await other.saveToPreferences()
                    try await other.loadFromPreferences()
                    guard !other.isEnabled, !other.isOnDemandEnabled else {
                        throw AppIssue(message: "The previous WireGuard adapter could not be disabled. IKEv2 was not started.")
                    }
                }
            }
            // Enabling one VPN can change another registration in system preferences.
            // Refresh the native registration after the previous adapter's writes.
            try await native.loadFromPreferences()
            stage = .preparing
            native.protocolConfiguration = proto; native.localizedDescription = "VayuSetu IKEv2 · " + draft.id.uuidString
            native.isEnabled = true; native.isOnDemandEnabled = draft.onDemand || strict
            if native.isOnDemandEnabled { native.onDemandRules = TrustedNetworks.rules(strict: strict) } else { native.onDemandRules = [] }
            setupStep = "save-native-preferences"
            try await native.saveToPreferences()
            setupStep = "read-back-native-preferences"
            try await native.loadFromPreferences()
            setupStep = "verify-native-policy"
            guard lifecycleID == operation, let saved = native.protocolConfiguration as? NEVPNProtocolIKEv2,
                  saved.serverAddress == draft.server, saved.remoteIdentifier == draft.remoteIdentifier,
                  saved.includeAllNetworks == strict, RoutingSecurityPolicy.matches(saved, strict: strict, allowLAN: allowLAN), native.isEnabled else { throw AppIssue(message: "The saved IKEv2 policy differs from the requested configuration.") }
            manager = native; configuredProfile = draft.id; protocolName = "IKEv2"; activeMode = nil
            StorageContext.defaults.set("IKEv2", forKey: "last-vpn-adapter")
            wantedConnection = true; retryAttempt = 0; evidence = []
            setupStep = "start-native-tunnel"
            try await startRegisteredTunnel(native, operation: operation) {
                guard let saved = native.protocolConfiguration as? NEVPNProtocolIKEv2 else { return false }
                return saved.serverAddress == proto.serverAddress && saved.remoteIdentifier == proto.remoteIdentifier &&
                    saved.passwordReference == proto.passwordReference && saved.authenticationMethod == proto.authenticationMethod &&
                    saved.includeAllNetworks == strict && RoutingSecurityPolicy.matches(saved, strict: strict, allowLAN: allowLAN) &&
                    native.isOnDemandEnabled == (draft.onDemand || strict) &&
                    RoutingSecurityPolicy.matchesOnDemand(native.onDemandRules, enabled: draft.onDemand || strict, trusted: TrustedNetworks.active(strict: strict))
            }
            refreshStatus(); armWatchdog()
            message = "IKEv2 uses server-managed DNS. Exit identity, DNS behavior and routing isolation remain unverified."
            record("Native IKEv2 connection requested")
        } catch {
            wantedConnection = false; stage = .failed
            if loaded {
                native.protocolConfiguration = previous; native.onDemandRules = previousRules
                native.isEnabled = previousEnabled; native.isOnDemandEnabled = previousOnDemand; native.localizedDescription = previousDescription
                manager = previousManager; configuredProfile = previousProfileID; protocolName = previousName; activeMode = previousMode
                do {
                    if previous != nil { try await native.saveToPreferences() } else { try await native.removeFromPreferences() }
                    if secretChanged { if let previousSecret { try Vault.put(previousSecret, account: account) } else { try Vault.delete(account) } }
                } catch { message = "IKEv2 rollback could not be confirmed. Review VayuSetu in system VPN settings."; return }
            }
            message = (error as? AppIssue)?.message ?? "IKEv2 setup failed. Check permission, provisioning and server configuration."
            let ns = error as NSError
            let detail = (error as? AppIssue)?.message ?? "System error " + TunnelStartupEvent.sanitizedDomain(ns.domain) + ":" + String(ns.code)
            record("Native IKEv2 setup failed at " + setupStep + " · " + detail, severity: .error)
        }
    }
    private func startRegisteredTunnel(_ target: NEVPNManager, operation: UUID, secret: Data? = nil, validate: () -> Bool) async throws {
        for attempt in 0...2 {
            guard lifecycleID == operation, wantedConnection, !Task.isCancelled else { throw CancellationError() }
            if attempt > 0 {
                try await Task.sleep(for: .milliseconds(300))
                try await target.loadFromPreferences()
            }
            guard lifecycleID == operation, wantedConnection, !Task.isCancelled else { throw CancellationError() }
            guard target.isEnabled, validate() else {
                throw AppIssue(message: "The saved VPN policy changed during activation. Connection was stopped.")
            }
            if [.connecting, .connected, .reasserting].contains(target.connection.status) { return }
            guard [.disconnected, .invalid].contains(target.connection.status) else {
                throw AppIssue(message: "Wait for the previous VPN to finish stopping.")
            }
            do {
                #if os(macOS)
                if let secret { try target.connection.startVPNTunnel(options: ["vayuTunnelSecret": secret as NSData]) }
                else { try target.connection.startVPNTunnel() } // Native IKEv2 uses its own Keychain reference.
                #else
                try target.connection.startVPNTunnel()
                #endif
            }
            catch {
                guard VPNActivationRecovery.shouldReload(error as NSError, retries: attempt) else { throw error }
                record("VPN activation registration reload · attempt " + String(attempt + 1), severity: .warning)
                continue
            }
            // iOS can accept the request and still never launch the extension (seen right after another VPN type ran:
            // no startup breadcrumbs, status stays disconnected). Confirm the status moves; otherwise reload and retry.
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(100))
                guard lifecycleID == operation, wantedConnection, !Task.isCancelled else { throw CancellationError() }
                if ![.disconnected, .invalid].contains(target.connection.status) { return }
            }
            record("VPN start request was not acted on by iOS · retry " + String(attempt + 1), severity: .warning)
            // A competing configuration can switch ours off in the background; restore it before trying again.
            try await target.loadFromPreferences()
            if !target.isEnabled { target.isEnabled = true; try await target.saveToPreferences(); try await target.loadFromPreferences() }
        }
        throw AppIssue(message: "iOS did not start the tunnel. Turn protection off and on again; if it repeats, remove the VayuSetu VPN in Settings → VPN and retry.")
    }
    func disconnect() async {
        wantedConnection = false; lifecycleID = UUID()
        retryTask?.cancel(); retryTask = nil; watchdog?.cancel(); healthTask?.cancel(); checkingHealth = false
        guard !busy, let mgr = manager else { return }
        busy = true; defer { busy = false }
        do {
            mgr.isOnDemandEnabled = false
            try await mgr.saveToPreferences()
            mgr.connection.stopVPNTunnel(); refreshStatus(); record("Disconnect requested; on-demand disabled")
        } catch { message = "Could not disable on-demand. Stop the VPN from system VPN settings and retry." }
    }
    func repairWireGuardRegistration() async throws {
        guard !busy else { throw AppIssue(message: "Finish the current VPN operation before repair.") }
        if running { await disconnect() }
        wantedConnection = false; retryTask?.cancel(); watchdog?.cancel()
        let owned = try await NETunnelProviderManager.loadAllFromPreferences().filter { ours($0) }
        for item in owned {
            item.isOnDemandEnabled = false; item.isEnabled = false
            try await item.saveToPreferences(); item.connection.stopVPNTunnel()
            for _ in 0..<100 {
                if [.disconnected, .invalid].contains(item.connection.status) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard [.disconnected, .invalid].contains(item.connection.status) else { throw AppIssue(message: "The saved WireGuard VPN has not stopped. Repair was not completed.") }
            try await item.removeFromPreferences()
        }
        if manager is NETunnelProviderManager { manager = nil; configuredProfile = nil }
        await load()
        record("Owned WireGuard system registration rebuilt; saved profiles and credentials preserved")
    }
    func emergencyReset() async {
        wantedConnection = false; lifecycleID = UUID()
        retryTask?.cancel(); watchdog?.cancel(); healthTask?.cancel(); sampleTask?.cancel()
        for _ in 0..<100 { if !busy { break }; try? await Task.sleep(for: .milliseconds(100)) }
        guard !busy else { message = "VPN operation is still completing. Disable VayuSetu manually in system VPN settings."; return }
        busy = true; defer { busy = false }
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            for item in all where ours(item) {
                item.isOnDemandEnabled = false; item.isEnabled = false
                try await item.saveToPreferences(); item.connection.stopVPNTunnel()
                try await item.removeFromPreferences()
            }
            // A UI-test run never touches the installed app's native IKEv2 entry.
            let native = NEVPNManager.shared(); if !StorageContext.isActive { try await native.loadFromPreferences() }
            if !StorageContext.isActive, native.localizedDescription?.hasPrefix("VayuSetu IKEv2 · ") == true { native.isOnDemandEnabled = false; native.isEnabled = false; try await native.saveToPreferences(); native.connection.stopVPNTunnel(); try await native.removeFromPreferences() }
            try Vault.delete("active-tunnel")
            manager = nil; configuredProfile = nil; activeMode = nil; status = .invalid; stats = nil; stage = .disconnected
            finishSession(totals: nil); record("Emergency reset removed managed VPN configurations")
            message = "VayuSetu VPN configuration removed."
        } catch { message = "VPN reset could not be confirmed. Disable VayuSetu manually in system VPN settings." }
    }
    func removeNativeConfiguration(for profileID: UUID) async throws {
        guard !busy, !running else { throw AppIssue(message: "Disconnect the active VPN before deleting native configuration.") }
        busy = true; defer { busy = false }
        let native = NEVPNManager.shared(); try await native.loadFromPreferences()
        guard native.localizedDescription == "VayuSetu IKEv2 · " + profileID.uuidString else { return }
        native.isOnDemandEnabled = false; native.isEnabled = false
        try await native.saveToPreferences(); native.connection.stopVPNTunnel()
        for _ in 0..<100 { if [.invalid, .disconnected].contains(native.connection.status) { break }; try? await Task.sleep(for: .milliseconds(100)) }
        guard [.invalid, .disconnected].contains(native.connection.status) else { throw AppIssue(message: "The native VPN has not stopped. The saved profile was preserved.") }
        try await native.removeFromPreferences()
        if configuredProfile == profileID { manager = nil; configuredProfile = nil; activeMode = nil; status = .invalid; stats = nil; wantedConnection = false; stage = .disconnected }
    }
    func removeConfiguration(for profileID: UUID? = nil) async throws {
        guard !busy else { throw AppIssue(message: "Wait for the current VPN operation to finish.") }
        if let profileID, configuredProfile != profileID { return }
        guard !running else { throw AppIssue(message: "Disconnect the VPN before removing its configuration.") }
        if let manager { try await manager.removeFromPreferences() }
        try Vault.delete("active-tunnel")
        manager = nil; configuredProfile = nil; activeMode = nil; status = .invalid; stats = nil; stage = .disconnected
        wantedConnection = false; retryTask?.cancel(); watchdog?.cancel(); finishSession()
        record("VPN configuration removed")
    }
    func refreshStats() {
        guard !statsPending, status == .connected, let session = manager?.connection as? NETunnelProviderSession else { return }
        let revision = statusRevision
        statsPending = true
        // Prevent a lost extension callback from permanently disabling the refresh control.
        let requestID = UUID(); statsRequestID = requestID
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.statsRequestID == requestID else { return }
            self.statsPending = false; self.statsRequestID = nil
        }
        do {
            try session.sendProviderMessage(TunnelDiagnosticRequest.statistics) { [weak self] data in
                let decoded = data.flatMap { $0.count <= 16_384 ? try? JSONDecoder().decode(TunnelStats.self, from: $0) : nil }
                Task { @MainActor in
                    guard let self, self.statsRequestID == requestID else { return }
                    self.statsPending = false; self.statsRequestID = nil
                    // A late response from a disconnected/replaced tunnel must not revive stale evidence.
                    guard self.statusRevision == revision, self.status == .connected, let decoded, decoded.diagnosticVersion == nil || decoded.diagnosticVersion == 1 else { return }
                    let now = ContinuousClock.now
                    if let (previousTime, previous) = self.lastSample {
                        let elapsed = previousTime.duration(to: now).components
                        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                        if seconds > 0, decoded.received >= previous.received, decoded.sent >= previous.sent {
                            self.rateSampleAvailable = true
                            self.receivedPerSecond = Double(decoded.received - previous.received) / seconds
                            self.sentPerSecond = Double(decoded.sent - previous.sent) / seconds
                        } else { self.rateSampleAvailable = false; self.receivedPerSecond = 0; self.sentPerSecond = 0 }
                    }
                    self.lastSample = (now, decoded); self.stats = decoded; self.statsRecordedAt = Date()
                    self.statsSampleRevision &+= 1
                    self.trafficPoints.append(TrafficPoint(date: Date(), received: self.receivedPerSecond, sent: self.sentPerSecond))
                    self.trafficPoints = Array(self.trafficPoints.suffix(120))
                    self.checkUsage(decoded)
                }
            }
        } catch { statsPending = false; statsRequestID = nil; message = "Tunnel diagnostics are unavailable. Try again after reconnecting." }
    }
    private func checkUsage(_ stats: TunnelStats) {
        guard usageBudgetMB > 0, !usageAlerted, Double(stats.received) + Double(stats.sent) >= Double(usageBudgetMB) * 1_048_576 else { return }
        usageAlerted = true
        message = "Tunnel data alert: \(usageBudgetMB) MiB of combined upload and download reached."
        record("Configured tunnel data threshold reached", severity: .warning, category: "traffic")
        if notificationsEnabled {
            let content = UNMutableNotificationContent(); content.title = "VayuSetu data alert"; content.body = message
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "usage-alert", content: content, trigger: nil)) { _ in }
        }
    }
    private var statsRequestID: UUID?
    private var historyURL: URL { LocalFiles.url("session-history.json") }
    private var historyWritable = true
    private func restoreHistory() {
        guard FileManager.default.fileExists(atPath: historyURL.path) else { return }
        do {
            let data = try Data(contentsOf: historyURL)
            guard data.count <= 512_000 else { throw AppIssue(message: "History too large") }
            let archive = try JSONDecoder().decode(HistoryArchive.self, from: data)
            guard archive.version == 1 else { throw AppIssue(message: "Unknown history version") }
            history = Array(archive.sessions.prefix(100))
        } catch { historyWritable = false }
    }
    private func persistHistory() {
        guard historyWritable else { return }
        do {
            try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(HistoryArchive(version: 1, sessions: history)).write(to: historyURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: historyURL.path)
        } catch { record("Could not save session history") }
    }
    func clearHistory() {
        do { if FileManager.default.fileExists(atPath: historyURL.path) { try FileManager.default.removeItem(at: historyURL) }; history = []; historyWritable = true }
        catch { message = "Could not remove local history." }
    }
    private func finishSession(totals: TunnelStats? = nil) {
        guard let id = sessionID, let started = sessionStart else { return }
        let totals = totals ?? lastSample?.1
        history.insert(SessionRecord(id: id, started: started, ended: Date(), received: totals?.received ?? 0, sent: totals?.sent ?? 0, outcome: stage, profileID: configuredProfile), at: 0)
        history = Array(history.prefix(100)); sessionID = nil; sessionStart = nil; sessionStartedAt = nil; persistHistory()
    }
    var observedConnectedDate: Date? { sessionStart }
    var duration: String { guard let sessionStartedAt else { return "No active session" }; return SessionClock.format(seconds: sessionElapsedOffset + max(0, sessionStartedAt.duration(to: .now).components.seconds)) }
    private func startSampling() {
        sampleTask?.cancel()
        sampleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.status == .connected else { return }
                self.refreshStats()
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }
    /// The connection deadline, stretched while this computer is overloaded. A tunnel that is still starting on a Mac running a long build (load
    /// well above its core count) is slow, not dead, and stopping it at the normal deadline only starts the whole thing again.
    static func loadAdjustedTimeout(_ base: Int, load: Double, cores: Int) -> Int {
        let ratio = load / Double(max(1, cores))
        let factor = ratio > 3 ? 2.0 : (ratio > 1.5 ? 1.5 : 1.0)
        return min(180, Int((Double(base) * factor).rounded()))
    }
    private func armWatchdog() {
        watchdog?.cancel(); let id = lifecycleID
        let base = max(10, min(120, connectionTimeout))
        var load = [Double](repeating: 0, count: 1)
        let timeout = getloadavg(&load, 1) == 1 ? Self.loadAdjustedTimeout(base, load: load[0], cores: ProcessInfo.processInfo.activeProcessorCount) : base
        if timeout > base { record("This computer is busy (load \(Int(load[0]))); the connection deadline is \(timeout) s instead of \(base) s", severity: .info) }
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            guard let self, self.lifecycleID == id, self.status != .connected, self.wantedConnection else { return }
            self.record("Connection deadline exceeded", severity: .warning)
            self.message = self.status == .connecting || self.status == .reasserting
                ? "The system extension did not finish starting the tunnel. Disconnect other VPNs or filters and verify the server profile and credentials."
                : "The system stopped the tunnel before it became usable. Disconnect other VPNs or filters and verify the server profile and credentials."
            self.manager?.connection.stopVPNTunnel(); self.refreshStatus(); self.scheduleRetry()
            if !self.autoReconnect { self.wantedConnection = false; self.stage = .failed; self.message = "Connection deadline exceeded." }
        }
    }
    /// The tunnel stopped while starting and no reconnect is coming (reconnecting is off, or the network is down): say so now instead of waiting for
    /// a deadline. It is reported as a failure, never as a connection.
    private func failStartAttempt(_ reason: String) {
        wantedConnection = false; stage = .failed
        message = reason   // the system's own error text, when it arrives, replaces this
        record("Start attempt failed: the tunnel stopped before it was established; no reconnect scheduled", severity: .warning)
    }
    private func scheduleRetry() {
        guard !busy, wantedConnection, autoReconnect, pathAvailable, retryTask == nil else { return }
        guard let delay = retryPolicy.delay(after: retryAttempt) else {
            wantedConnection = false; stage = .failed
            if message.isEmpty || message.hasPrefix("Reconnect limit reached") {
                message = "Reconnect limit reached. Check your configuration and reconnect manually."
            }
            // Exhausting app retries must not silently disable the user's OS on-demand policy.
            if manager?.isOnDemandEnabled == true { message += " System on-demand remains enabled; disconnect explicitly to disable it." }
            return
        }
        retryAttempt += 1; stage = .reconnecting; let id = lifecycleID
        record("Reconnect scheduled · attempt \(retryAttempt) of \(retryPolicy.maximumAttempts)")
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }; self.retryTask = nil
            guard self.lifecycleID == id, self.wantedConnection, self.pathAvailable, self.status == .disconnected else { return }
            do {
                #if os(macOS)
                if self.manager?.protocolConfiguration is NETunnelProviderProtocol {
                    guard let secret = try Vault.get("active-tunnel"), secret.count <= 128_000 else { throw AppIssue(message: "Saved tunnel credentials are unavailable.") }
                    try self.manager?.connection.startVPNTunnel(options: ["vayuTunnelSecret": secret as NSData])
                } else { try self.manager?.connection.startVPNTunnel() }
                #else
                try self.manager?.connection.startVPNTunnel()
                #endif
                self.refreshStatus(); self.armWatchdog()
            }
            catch { self.record("Reconnect request failed", severity: .error); self.scheduleRetry() }
        }
    }
    func observedCounters() -> TunnelCounterSample? {
        guard status == .connected, let stats, let date = statsRecordedAt, Date().timeIntervalSince(date) < 10 else { return nil }
        return TunnelCounterSample(date: date, received: stats.received, sent: stats.sent)
    }
    // Only fresh statistics from the established session may describe accepted extension settings.
    var currentAppliedPolicy: AppliedTunnelPolicy? { observedCounters() == nil ? nil : stats?.appliedPolicy }
    func acceptedResolverMatches(_ endpoint: String) -> Bool {
        guard protocolName == "WireGuard", status == .connected else { return false }
        return DNSConfigurationIdentity.matchesAccepted(currentAppliedPolicy, endpoint: endpoint)
    }
    var appliedDNSDescription: String {
        guard status == .connected else { return "No established session" }
        if protocolName == "IKEv2" { return "Server-managed · details unavailable" }
        guard let policy = currentAppliedPolicy else { return "Acceptance evidence unavailable" }
        return policy.encryptedDNS && policy.allDNSDomains ? "Encrypted settings accepted" : "Required settings not confirmed"
    }
    var appliedConfigurationDescription: String {
        guard status == .connected else { return "No established session" }
        if protocolName == "IKEv2" { return "OS reports connected; route details unavailable" }
        return currentAppliedPolicy == nil ? "Acceptance evidence unavailable" : "Tunnel settings accepted by iOS"
    }
    /// Whether the saved system VPN configuration asks macOS to capture all traffic (nil when it cannot be read).
    var savedStrictCapture: Bool? { manager?.protocolConfiguration.map { $0.includeAllNetworks } }
    var configuredPolicySummary: String {
        guard let proto = manager?.protocolConfiguration else { return "No saved VPN policy." }
        return "Saved system configuration\nStrict capture: \(proto.includeAllNetworks) · enforce routes: \(proto.enforceRoutes)\nLocal network exception: \(proto.excludeLocalNetworks) · on-demand: \(manager?.isOnDemandEnabled == true)\n" + (currentAppliedPolicy?.summary ?? "No current accepted-settings evidence from this extension.") + "\nOS-required traffic exceptions may remain. This does not prove fail-closed behavior during crashes, network transitions or manual disconnect."
    }
    var trafficExceptionSummary: String {
        guard let proto = manager?.protocolConfiguration as? NETunnelProviderProtocol else { return "No saved routing policy." }
        var lines = [
            "Full-network capture requested: \(proto.includeAllNetworks)",
            "Route enforcement: \(proto.enforceRoutes)",
            "Local-network traffic excluded: \(proto.excludeLocalNetworks)",
            "Connect on demand: \(manager?.isOnDemandEnabled == true)"
        ]
        if #available(iOS 16.4, macOS 13.3, *) {
            lines.append("Apple Push Notification traffic excluded: \(proto.excludeAPNs)")
            lines.append("Cellular service traffic excluded: \(proto.excludeCellularServices)")
        }
        if #available(iOS 17.4, macOS 14.4, *) {
            lines.append("Device communication excluded: \(proto.excludeDeviceCommunication)")
        }
        #if DEBUG
        lines.append("Debug build: device communication may bypass the tunnel for Xcode support")
        #endif
        return lines.joined(separator: "\n")
    }
    /// Waits for the connection verification to finish (returns at once when none is running).
    func finishedVerification() async { await healthTask?.value }
    /// Forgets the verification evidence of an earlier run or configuration.
    func clearCheckEvidence() { healthTask?.cancel(); checkingHealth = false; evidence = [] }
    func verifyConnection(resolver: String, includeIPProbes: Bool = true) {
        guard status == .connected, !checkingHealth else { return }
        let id = lifecycleID; let revision = statusRevision
        checkingHealth = true; stage = .verifying; evidence = []
        healthTask = Task { [weak self] in
            guard let self else { return }
            var checks: [Evidence] = []
            let handshakeAge = self.stats?.latestHandshake.map { Date().timeIntervalSince($0) }
            checks.append(Evidence("Handshake", handshakeAge.map { $0 >= 0 && $0 < 180 ? .passed : .inconclusive } ?? .unverified, "Recent WireGuard handshake reported by extension; not full connectivity proof"))
            do { let url = try DNSService.endpoint(resolver); _ = try await DNSService.probe(url); checks.append(Evidence("Resolver response", .passed, "example.com A response via selected encrypted endpoint")) }
            catch { checks.append(Evidence("Resolver response", .failed, "Encrypted DNS request or DNS reply validation failed")) }
            for family in includeIPProbes ? [4, 6] : [] {
                do { _ = try await NetworkDiagnostics.probeIP(family: family); checks.append(Evidence("IPv\(family) public address", .passed, "HTTPS response from an IPv\(family) test destination; provider identity not independently proven")) }
                catch { checks.append(Evidence("IPv\(family) public address", .inconclusive, (error as? IPFailure)?.errorDescription ?? "Public-IP discovery failed; inspect Checks for request details")) }
            }
            checks.append(Evidence("IPv4 exit", .unverified, "Public address discovery does not independently attribute the VPN provider exit"))
            checks.append(Evidence("IPv6 policy", .unverified, "Route configuration needs independent bypass/negative-control evidence"))
            checks.append(Evidence("DNS transport", .unverified, "Successful DoH alone cannot prove the physical packet path"))
            checks.append(Evidence("Routing isolation", .unverified, "Requires controlled destinations and packet capture"))
            guard !Task.isCancelled, self.lifecycleID == id, self.statusRevision == revision, self.status == .connected else { return }
            self.evidence = checks; self.checkingHealth = false; self.stage = HealthPolicy.complete(checks) ? .connected : .degraded
            self.record("Connection checks completed; routing security remains unverified")
        }
    }

}
