import Foundation
import Network

/// Watches local Wi-Fi via Bonjour (`NWBrowser`) for Android Wireless Debugging services
/// (`_adb-tls-connect._tcp` and `_adb-tls-pairing._tcp`) and resolves their IP/port via `NetService`.
@MainActor
public final class BonjourDiscoveryService: NSObject, ObservableObject {
    @Published public private(set) var connectServices: [DiscoveredBonjourService] = []
    @Published public private(set) var pairingServices: [DiscoveredBonjourService] = []

    private var connectBrowser: NWBrowser?
    private var pairingBrowser: NWBrowser?
    private var activeResolvers: [String: NetService] = [:]
    private var resolvedEndpoints: [String: (host: String, port: Int)] = [:]
    private var rawConnectNames: Set<String> = []
    private var rawPairingNames: Set<String> = []

    public func start() {
        stop()
        connectBrowser = startBrowser(type: DiscoveredBonjourService.Kind.connect.rawValue, kind: .connect)
        pairingBrowser = startBrowser(type: DiscoveredBonjourService.Kind.pairing.rawValue, kind: .pairing)
    }

    public func stop() {
        connectBrowser?.cancel()
        pairingBrowser?.cancel()
        connectBrowser = nil
        pairingBrowser = nil
        activeResolvers.values.forEach { $0.stop() }
        activeResolvers.removeAll()
    }

    private func startBrowser(type: String, kind: DiscoveredBonjourService.Kind) -> NWBrowser {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: params)

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names: [String] = results.compactMap { result in
                if case let .service(name, _, _, _) = result.endpoint {
                    return name
                }
                return nil
            }
            Task { @MainActor [weak self] in
                self?.handleDiscoveredNames(names, kind: kind)
            }
        }
        browser.start(queue: .main)
        return browser
    }

    private func handleDiscoveredNames(_ names: [String], kind: DiscoveredBonjourService.Kind) {
        let nameSet = Set(names)
        let previousNames: Set<String>
        switch kind {
        case .connect:
            previousNames = rawConnectNames
            rawConnectNames = nameSet
        case .pairing:
            previousNames = rawPairingNames
            rawPairingNames = nameSet
        }

        // Purge cached endpoints for disappeared services so ephemeral ports resolve fresh next time.
        for vanished in previousNames.subtracting(nameSet) {
            let key = "\(vanished)|\(kind.rawValue)"
            resolvedEndpoints.removeValue(forKey: key)
            activeResolvers[key]?.stop()
            activeResolvers.removeValue(forKey: key)
        }

        for name in names {
            let key = "\(name)|\(kind.rawValue)"
            if resolvedEndpoints[key] == nil && activeResolvers[key] == nil {
                let netService = NetService(domain: "local.", type: "\(kind.rawValue).", name: name)
                netService.delegate = self
                activeResolvers[key] = netService
                netService.resolve(withTimeout: 5.0)
            }
        }
        rebuildLists()
    }

    private func rebuildLists() {
        connectServices = rawConnectNames.sorted().map { name in
            let key = "\(name)|\(DiscoveredBonjourService.Kind.connect.rawValue)"
            let ep = resolvedEndpoints[key]
            return DiscoveredBonjourService(
                id: key,
                name: name,
                kind: .connect,
                host: ep?.host,
                port: ep?.port
            )
        }
        pairingServices = rawPairingNames.sorted().map { name in
            let key = "\(name)|\(DiscoveredBonjourService.Kind.pairing.rawValue)"
            let ep = resolvedEndpoints[key]
            return DiscoveredBonjourService(
                id: key,
                name: name,
                kind: .pairing,
                host: ep?.host,
                port: ep?.port
            )
        }
    }
}

extension BonjourDiscoveryService: NetServiceDelegate {
    nonisolated public func netServiceDidResolveAddress(_ sender: NetService) {
        let cleanType = sender.type.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let name = sender.name
        let port = sender.port
        let host = Self.extractHost(from: sender.addresses)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let key = "\(name)|\(cleanType)"
            self.activeResolvers.removeValue(forKey: key)
            if let host, port > 0 {
                self.resolvedEndpoints[key] = (host, port)
                self.rebuildLists()
            }
        }
    }

    nonisolated public func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let cleanType = sender.type.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let name = sender.name
        Task { @MainActor [weak self] in
            let key = "\(name)|\(cleanType)"
            self?.activeResolvers.removeValue(forKey: key)
        }
    }

    private nonisolated static func extractHost(from addresses: [Data]?) -> String? {
        guard let addresses else { return nil }
        var fallbackIPv6: String?

        for addrData in addresses {
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            var isIPv4 = false
            let result = addrData.withUnsafeBytes { ptr -> Int32 in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else {
                    return -1
                }
                let family = Int32(base.pointee.sa_family)
                if family == AF_INET || family == AF_INET6 {
                    isIPv4 = (family == AF_INET)
                    return getnameinfo(
                        base,
                        socklen_t(addrData.count),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                }
                return -1
            }
            if result == 0 {
                let ip = hostname.withUnsafeBufferPointer { buf in
                    String(cString: buf.baseAddress!)
                }
                if isIPv4 && !ip.isEmpty {
                    return ip
                }
                if fallbackIPv6 == nil && !ip.isEmpty && !ip.hasPrefix("fe80:") {
                    fallbackIPv6 = ip
                }
            }
        }
        return fallbackIPv6
    }
}
