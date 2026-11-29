//
//  VPNManager.swift
//  Runner
//
//  Created by GFWFighter on 7/25/1402 AP.
//

import Foundation
import Combine
import NetworkExtension

enum VPNManagerAlertType: String {
    case RequestVPNPermission
    case RequestNotificationPermission
    case EmptyConfiguration
    case StartCommandServer
    case CreateService
    case StartService
}

struct VPNManagerAlert {
    let alert: VPNManagerAlertType?
    let message: String?
}

class VPNManager: ObservableObject {
    private var cancelBag: Set<AnyCancellable> = []
    
    private var observer: NSObjectProtocol?
    /// Only ever points at this app's own tunnel configuration. `nil` until a
    /// configuration owned by this identity has been loaded or created, so a
    /// configuration that belongs to another app can never be saved or stopped.
    private var manager: NETunnelProviderManager?
    private var loaded: Bool = false
    private var timer: Timer?
            
    static let shared: VPNManager = VPNManager()

    /// Bundle-id prefixes this app has shipped under: the current build setting,
    /// the pre-TrollStore bundle id, and the ids used by earlier builds of this
    /// app. The literals are kept verbatim (never rebranded) because iOS stores
    /// them inside the saved configuration: a configuration written under any of
    /// them is still ours to clean up, and a leftover one is what makes
    /// NEConfiguration answer a new save with
    /// `NEConfigurationErrorDomain Code=10 "permission denied"`.
    private static let legacyProviderPrefixes = [
        "app.donutvpn.com",
        "com.donutvpn",
        "apple.hiddify.com",
        "com.hiddify",
    ]

    private static var currentBundlePrefix: String { Bundle.main.baseBundleIdentifier }

    /// Bundle identifier of the Packet Tunnel provider shipped with this app.
    /// Ownership is matched on this value - never on the display name - because
    /// `loadAllFromPreferences()` and `NEVPNManager.shared()` can surface
    /// configurations that other apps created (observed under TrollStore).
    ///
    /// It is read from the appex actually embedded in Runner.app rather than
    /// derived from a build setting: a stale prefix (re-signing, a renamed target,
    /// TrollStore repackaging) is accepted by `saveToPreferences` and then fails at
    /// `startVPNTunnel`, which makes the failure look like a permission problem.
    static let providerBundleIdentifier: String = {
        let expected = Bundle.main.baseBundleIdentifier + ".DonutPacketTunnel"
        guard let embedded = embeddedAppexBundleIdentifier else {
            NSLog("[DonutVPN] embedded DonutPacketTunnel.appex not found; assuming provider %@", expected)
            return expected
        }
        if embedded != expected {
            NSLog("[DonutVPN] embedded appex provider %@ differs from build setting %@; using the embedded value", embedded, expected)
        }
        return embedded
    }()

    private static var embeddedAppexBundleIdentifier: String? {
        guard let url = Bundle.main.url(forResource: "DonutPacketTunnel", withExtension: "appex", subdirectory: "PlugIns"),
              let bundle = Bundle(url: url)
        else { return nil }
        return bundle.bundleIdentifier
    }

    private static func providerIdentifier(of candidate: NEVPNManager) -> String? {
        (candidate.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
    }

    private func isOwnConfiguration(_ candidate: NEVPNManager) -> Bool {
        Self.providerIdentifier(of: candidate) == Self.providerBundleIdentifier
    }

    /// A configuration this app created under an earlier identity (or under a
    /// different provider id of the same app). Never matches another vendor's
    /// tunnel such as Proton VPN: matching is by bundle-id prefix, and the display
    /// name is only consulted for entries with no provider id at all.
    private static func isOrphanConfiguration(_ candidate: NEVPNManager) -> Bool {
        let provider = (providerIdentifier(of: candidate) ?? "").lowercased()
        if !provider.isEmpty {
            if provider == providerBundleIdentifier.lowercased() { return false }
            if provider.contains("proton") { return false }
            let prefixes = [currentBundlePrefix.lowercased()] + legacyProviderPrefixes
            if prefixes.contains(where: { provider.hasPrefix($0) }) { return true }
        }
        // "Donut Local VPN" from a pre-TrollStore install can carry an unrelated
        // provider id; the display name is the only remaining signal.
        return (candidate.localizedDescription ?? "").lowercased().contains("donut")
    }

    /// Everything this app may clean up after iOS refused a save: the entries
    /// above plus one that carries our own provider id but was written by a
    /// previous signing identity (that is the entry that answers Code 10). A
    /// configuration that saves successfully never reaches this list.
    private func isUnusableConfiguration(_ candidate: NEVPNManager) -> Bool {
        isOwnConfiguration(candidate) || Self.isOrphanConfiguration(candidate)
    }
        
    @Published private(set) var state: NEVPNStatus = .invalid
    @Published private(set) var alert: VPNManagerAlert = .init(alert: nil, message: nil)
    
    @Published private(set) var upload: Int64 = 0
    @Published private(set) var download: Int64 = 0
    @Published private(set) var elapsedTime: TimeInterval = 0
    
    private var _connectTime: Date?
    private var connectTime: Date? {
        set {
            UserDefaults(suiteName: FilePath.groupName)?.set(newValue?.timeIntervalSince1970, forKey: "SingBoxConnectTime")
            _connectTime = newValue
        }
        get {
            if let _connectTime {
                return _connectTime
            }
            guard let interval = UserDefaults(suiteName: FilePath.groupName)?.value(forKey: "SingBoxConnectTime") as? TimeInterval else {
                return nil
            }
            return Date(timeIntervalSince1970: interval)
        }
    }
    private var readingWS: Bool = false
    
    @Published var isConnectedToAnyVPN: Bool = false
    
    init() {
        observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: nil) { [weak self] notification in
            guard let connection = notification.object as? NEVPNConnection else { return }
            self?.state = connection.status
        }
        
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            updateStats()
            elapsedTime = -1 * (connectTime?.timeIntervalSinceNow ?? 0)
        }
    }
                
    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        timer?.invalidate()
    }
    
    func setup() async throws {
        // guard !loaded else { return }
        loaded = true
        do {
            try await loadVPNPreference()
        } catch {
            NSLog("[DonutVPN] VPN configuration unavailable: %@", error.localizedDescription)
        }
    }
    
    /// Adopts this app's own configuration if one exists. It never saves: creating
    /// the configuration is deferred to `connect()`, so launching the app (or the
    /// periodic core setup) cannot retry a save that iOS has already refused.
    private func loadVPNPreference() async throws {
        let managers: [NETunnelProviderManager]
        do {
            managers = try await NETunnelProviderManager.loadAllFromPreferences()
        } catch {
            NSLog("[DonutVPN] failed to load VPN preferences: %@", error.localizedDescription)
            self.manager = nil
            throw error
        }

        // Adopt only the configuration this app owns. Taking `managers.first`
        // picked up other apps' tunnels (Proton VPN), and later saves/stops then
        // hit "permission denied" and sent stop commands to that tunnel.
        let foreign = managers.filter { !isOwnConfiguration($0) }
        if !foreign.isEmpty {
            NSLog("[DonutVPN] ignoring %ld VPN configuration(s) owned by other apps", foreign.count)
        }

        if let own = managers.first(where: { isOwnConfiguration($0) }) {
            self.manager = own
            Self.log(own, action: "adopted")
            return
        }

        self.manager = nil
        let orphans = managers.filter(Self.isOrphanConfiguration)
        if !orphans.isEmpty {
            NSLog("[DonutVPN] %ld orphaned Donut configuration(s) found; they are removed on the next connect", orphans.count)
        }
    }

    /// Returns this app's own configuration, creating it from a FRESH
    /// `NETunnelProviderManager` when needed.
    ///
    /// Configurations saved by an earlier identity of this app are removed first:
    /// while such an orphan exists, NEConfiguration answers every save with
    /// `Code 10` and no "Donut VPN" entry ever appears. Each call performs at most
    /// one cleanup and one save, so a reconnect that is refused cannot turn into a
    /// save loop; the thrown error carries the instruction the user needs.
    private func prepareConfiguration() async throws -> NETunnelProviderManager {
        if let manager, isOwnConfiguration(manager) { return manager }

        var managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        if let own = managers.first(where: { isOwnConfiguration($0) }) {
            self.manager = own
            Self.log(own, action: "adopted")
            return own
        }

        let orphans = managers.filter(Self.isOrphanConfiguration)
        if !orphans.isEmpty {
            let cleanup = await removeOrphanConfigurations(orphans)
            NSLog("[DonutVPN] orphan cleanup before create: removed=%ld failed=%ld", cleanup.removed.count, cleanup.failures.count)
            if !cleanup.failures.isEmpty {
                throw Self.blockedError(blocked: cleanup.failures)
            }
        }

        do {
            let created = try await saveFreshConfiguration()
            self.manager = created
            return created
        } catch {
            NSLog("[DonutVPN] failed to save own configuration: %@", error.localizedDescription)
            guard Self.isPermissionDenied(error) else { throw error }

            // Code 10/5 means this identity may not write the configuration that is
            // already stored - typically one carrying our provider id but signed by
            // a previous install. It cannot be used, so remove it and retry once
            // with a brand new manager.
            managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
            let stale = managers.filter { isUnusableConfiguration($0) }
            guard !stale.isEmpty else {
                throw Self.blockedError(blocked: [])
            }
            let cleanup = await removeOrphanConfigurations(stale)
            if !cleanup.failures.isEmpty {
                throw Self.blockedError(blocked: cleanup.failures)
            }
            do {
                let created = try await saveFreshConfiguration()
                self.manager = created
                NSLog("[DonutVPN] configuration saved after removing %ld stale configuration(s)", cleanup.removed.count)
                return created
            } catch let retryError {
                NSLog("[DonutVPN] failed to save own configuration after cleanup: %@", retryError.localizedDescription)
                if Self.isPermissionDenied(retryError) {
                    throw Self.blockedError(blocked: stale.map { $0.localizedDescription ?? "unnamed" })
                }
                throw retryError
            }
        }
    }

    private func saveFreshConfiguration() async throws -> NETunnelProviderManager {
        let freshManager = NETunnelProviderManager()
        let `protocol` = NETunnelProviderProtocol()
        `protocol`.providerBundleIdentifier = Self.providerBundleIdentifier
        `protocol`.serverAddress = CorePorts.address(CorePorts.front)
        // Unique per install: identifies the configuration this app created even
        // when an orphan carries the same display title.
        `protocol`.providerConfiguration = [
            "donutConfigurationID": UUID().uuidString,
            "donutProviderBundleIdentifier": Self.providerBundleIdentifier,
        ]
        freshManager.protocolConfiguration = `protocol`
        freshManager.localizedDescription = "Donut VPN"
        freshManager.isEnabled = true

        try await freshManager.saveToPreferences()
        try await freshManager.loadFromPreferences()
        Self.log(freshManager, action: "created")
        NSLog("[DonutVPN] saved own configuration: %@", Self.providerBundleIdentifier)
        return freshManager
    }

    /// Removes configurations saved by an earlier identity of this app and logs
    /// every attempt. `removeFromPreferences` can itself answer "permission
    /// denied" when the entry was saved by a different signing identity; the
    /// caller turns that into a user-facing instruction.
    private func removeOrphanConfigurations(_ candidates: [NETunnelProviderManager]) async -> (removed: [String], failures: [String]) {
        var removed: [String] = []
        var failures: [String] = []
        for candidate in candidates {
            let title = candidate.localizedDescription ?? "unnamed"
            let provider = Self.providerIdentifier(of: candidate) ?? "<none>"
            do {
                try await candidate.removeFromPreferences()
                removed.append(title)
                NSLog("[DonutVPN] removed orphan VPN configuration \"%@\" (provider %@)", title, provider)
            } catch {
                failures.append(title)
                NSLog("[DonutVPN] failed to remove orphan VPN configuration \"%@\" (provider %@): %@",
                      title, provider, error.localizedDescription)
            }
        }
        return (removed, failures)
    }

    private func enableVPNManager() async throws {
        let manager = try await prepareConfiguration()
        guard isOwnConfiguration(manager) else {
            throw NSError(
                domain: "DonutVPN",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "refusing to save a VPN configuration this app does not own"]
            )
        }
        manager.isEnabled = true
        let rule = NEOnDemandRuleConnect()
        rule.interfaceTypeMatch = .any
        rule.probeURL = URL(string: "http://captive.apple.com")
        manager.onDemandRules = [rule]
        manager.isOnDemandEnabled = true
        
        NSLog("[DonutVPN] saving own configuration %@", Self.providerBundleIdentifier)
        do {
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            Self.log(manager, action: "saved")
        } catch {
            // Surface the failure: connect() must abort before startVPNTunnel rather
            // than proceed with an unpersisted configuration.
            NSLog("[DonutVPN] refusing to save: %@", error.localizedDescription)
            if Self.isPermissionDenied(error) {
                throw Self.blockedError(blocked: [])
            }
            throw error
        }
    }
    
    @MainActor private func set(upload: Int64, download: Int64) {
        self.upload = upload
        self.download = download
    }
    
    var isAnyVPNConnected: Bool {
        guard let cfDict = CFNetworkCopySystemProxySettings() else { return false }
        let nsDict = cfDict.takeRetainedValue() as NSDictionary
        guard let keys = nsDict["__SCOPED__"] as? NSDictionary else {
            return false
        }
        for key: String in keys.allKeys as! [String] {
            if key == "tap" || key == "tun" || key == "ppp" || key == "ipsec" || key == "ipsec0" {
                return true
            } else if key.starts(with: "utun") {
                return true
            }
        }
        return false
    }
    
    func reset() {
        loaded = false
        if state != .disconnected && state != .invalid {
            disconnect()
        }
        $state.filter { $0 == .disconnected || $0 == .invalid }.first().sink { [weak self] _ in
            Task { [weak self] () in
                guard let self else { return }
                // Never enumerate or remove VPN configurations: only this app's own
                // tunnel may be touched. Dropping the reference and reloading
                // re-resolves it by provider bundle identifier.
                self.manager = nil
                try? await self.loadVPNPreference()
            }
        }.store(in: &cancelBag)
        
    }
    
    
    private func updateStats() {
        let isAnyVPNConnected = self.isAnyVPNConnected
        if isConnectedToAnyVPN != isAnyVPNConnected {
            isConnectedToAnyVPN = isAnyVPNConnected
        }
        guard state == .connected else { return }
        guard let manager, isOwnConfiguration(manager),
              let connection = manager.connection as? NETunnelProviderSession else { return }
        do {
            try connection.sendProviderMessage("stats".data(using: .utf8)!) { [weak self] response in
                guard
                    let response,
                    let response = String(data: response, encoding: .utf8)
                else { return }
                let responseComponents = response.components(separatedBy: ",")
                guard
                    responseComponents.count == 2,
                    let upload = Int64(responseComponents[0]),
                    let download = Int64(responseComponents[1])
                else { return }
                Task { [upload, download, weak self] () in
                    await self?.set(upload: upload, download: download)
                }
            }
        } catch {
            print(error.localizedDescription)
        }
    }
    
    func connect(with config: String, grpcServiceModePort:Int, disableMemoryLimit: Bool = false) async throws {
        
        await set(upload: 0, download: 0)
        // A refused save is never retried here: prepareConfiguration() performs one
        // cleanup plus one save per connect, so a reconnect storm cannot amplify it,
        // and once the user deletes the orphaned entry the next attempt succeeds.
        if grpcServiceModePort != CorePorts.serviceMode {
            NSLog("[DonutVPN] ignoring requested service-mode port %ld, using %ld", grpcServiceModePort, CorePorts.serviceMode)
        }
//        guard state == .disconnected else { return }
        do {
            try await enableVPNManager()
            guard let manager, isOwnConfiguration(manager) else {
                NSLog("[DonutVPN] refusing to start: no VPN configuration owned by this app")
                throw NSError(
                    domain: "DonutVPN",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "no VPN configuration owned by this app"]
                )
            }
            Self.log(manager, action: "starting")
            NSLog("[DonutVPN] starting tunnel, service-mode grpc port %ld", CorePorts.serviceMode)
            try manager.connection.startVPNTunnel(options: [
                "Config": config as NSString,
                "GrpcServiceModePort":NSNumber(value: CorePorts.serviceMode),
                "DisableMemoryLimit": (disableMemoryLimit ? "YES" : "NO") as NSString,
            ])
            
        } catch {
            // Must reach Dart: the connect flow maps this to startFailed and shows the
            // single engine-failure toast instead of silently reporting success.
            NSLog("[DonutVPN] connect failed: %@", error.localizedDescription)
            throw error
        }
        connectTime = .now
    }
    
    func disconnect() {
        guard let manager else {
            NSLog("[DonutVPN] disconnect skipped: no owned VPN configuration loaded")
            return
        }
        // The leaked-tunnel teardown path (Dart ConnectionNotifier -> stop ->
        // this method) reaches here too: a configuration that fails the ownership
        // check is never stopped and never saved.
        guard isOwnConfiguration(manager) else {
            NSLog("[DonutVPN] disconnect skipped: configuration %@ is not ours", manager.localizedDescription ?? "unknown")
            self.manager = nil
            return
        }

        Self.log(manager, action: "stopping")
        NSLog("[DonutVPN] stopping own configuration only")
        if manager.isOnDemandEnabled {
            manager.isOnDemandEnabled = false
            manager.onDemandRules = []
            // Callers (reset(), the "disconnect" channel case) are synchronous, so the
            // save stays callback-based instead of `try await`.
            manager.saveToPreferences { error in
                if let error {
                    NSLog("[DonutVPN] failed to disable on-demand: %@", error.localizedDescription)
                }
            }
        }
        manager.connection.stopVPNTunnel()
        self.manager = nil
    }

    // MARK: - Diagnostics

    private static func isPermissionDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        // NEConfigurationErrorDomain Code 10 and NEVPNErrorDomain Code 5 are both
        // "this identity may not write this configuration".
        if nsError.domain == "NEConfigurationErrorDomain" && nsError.code == 10 { return true }
        if nsError.domain == "NEVPNErrorDomain" && nsError.code == 5 { return true }
        return false
    }

    /// Actionable replacement for the silent retry loop: tells the user exactly
    /// which entry to delete when iOS will not let this identity remove it.
    private static func blockedError(blocked: [String]) -> NSError {
        let names = blocked.isEmpty
            ? "an old Donut VPN entry"
            : "\"" + blocked.joined(separator: "\", \"") + "\""
        let message = "iOS will not let Donut VPN save its tunnel configuration because \(names) was created by a different signing identity. Delete it in Settings → General → VPN & Device Management → VPN (and any other Donut VPN entry), then tap connect again."
        return NSError(
            domain: "DonutVPN",
            code: 10,
            userInfo: [
                NSLocalizedDescriptionKey: message,
                NSLocalizedRecoverySuggestionErrorKey: message,
            ]
        )
    }

    private static func log(_ candidate: NEVPNManager, action: String) {
        let proto = candidate.protocolConfiguration as? NETunnelProviderProtocol
        NSLog("[DonutVPN] %@ configuration id=%@ provider=%@ enabled=%@ onDemand=%@ title=%@",
              action,
              proto?.providerConfiguration?["donutConfigurationID"] as? String ?? "<none>",
              proto?.providerBundleIdentifier ?? "<none>",
              candidate.isEnabled ? "YES" : "NO",
              candidate.isOnDemandEnabled ? "YES" : "NO",
              candidate.localizedDescription ?? "<none>")
    }
}
