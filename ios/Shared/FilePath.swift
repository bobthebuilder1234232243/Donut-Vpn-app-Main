//
//  FilePath.swift
//  SingBoxPacketTunnel
//
//  Created by GFWFighter on 7/25/1402 AP.
//

import Foundation

/// Single source of truth for the loopback ports the Go core binds.
///
/// Both the host app (Runner) and the packet tunnel (DonutPacketTunnel) compile
/// this file, and the Dart side reads it back over the method channel
/// (`grpc_ports`). Nothing else may invent a port: a hard-coded or persisted
/// value that disagrees with what the core really binds surfaces as
/// `gRPC Error code 14 UNAVAILABLE ... Connection refused, port = <ephemeral>`.
public enum CorePorts {
    public static let host = "127.0.0.1"
    /// In-process ("front") core started by the host app.
    public static let front = 17078
    /// Service-mode core started by the packet tunnel appex.
    public static let serviceMode = 17079

    public static func address(_ port: Int) -> String {
        "\(host):\(port)"
    }
}

public enum FilePath {
    public static let packageName = {
        Bundle.main.infoDictionary?["BASE_BUNDLE_IDENTIFIER"] as? String ?? "unknown"
    }()
}

public extension FilePath {
    static let groupName = "group.\(packageName)"

    /// Resolves the shared App Group container, falling back to the app's own
    /// Application Support directory when the group is not provisioned.
    ///
    /// `containerURL(forSecurityApplicationGroupIdentifier:)` returns `nil` when the
    /// App Group entitlement is missing or was not granted by the signing profile
    /// (development, enterprise or TrollStore). Force-unwrapping that value traps at
    /// launch with EXC_BREAKPOINT / SIGTRAP, so the app degrades gracefully instead.
    static let sharedDirectory: URL = {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupName) {
            return container
        }
        let fallback = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // The log is the diagnostic; this is the fix. The two entitlement files in
        // the repo already declare the group, so a missing container means the
        // TrollStore/ldid signature used for this install dropped it: the
        // entitlements fed to ldid for BOTH Runner.app and DonutPacketTunnel.appex
        // must contain
        //   <key>com.apple.security.application-groups</key>
        //   <array><string>group.apple.donutvpn.com</string></array>
        NSLog("[DonutVPN] App Group %@ is unavailable; falling back to %@. Fix: sign Runner.app and DonutPacketTunnel.appex with com.apple.security.application-groups = [\"%@\"] (ios/Runner/Runner.entitlements, ios/DonutPacketTunnel/DonutPacketTunnel.entitlements).",
              groupName, fallback.path, groupName)
        return fallback
    }()

    static let cacheDirectory = sharedDirectory
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Caches", isDirectory: true)

    static let workingDirectory = cacheDirectory.appendingPathComponent("Working", isDirectory: true)
}

public extension URL {
    var fileName: String {
        var path = relativePath
        if let index = path.lastIndex(of: "/") {
            path = String(path[path.index(index, offsetBy: 1)...])
        }
        return path
    }
}
