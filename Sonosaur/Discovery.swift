import Foundation

/// Finds Sonos players on the LAN.
///
/// Strategy: fire ZoneGroupTopology directly at all ARP-cache hosts concurrently —
/// one HTTP round trip finds AND enumerates the whole household.
/// Fallback: full subnet scan using the real netmask (handles /22, /23, /24, …).
enum Discovery {

    enum Trigger {
        /// Discovery when the app starts.
        case launch
        /// The Refresh button.
        case manual
        /// The silent 5-minute refresh.
        case background
    }

    enum Outcome {
        case found([SonosDevice])
        /// Swept this network and no speaker answered.
        case notFound
        /// Didn't sweep: an unfamiliar network at launch, or one too big to sweep.
        case skippedScan
        /// macOS's Local Network privacy setting is blocking Sonosaur.
        case localNetworkDenied
    }

    struct HomeNetworks: Codable {
        var routers: [String] = []
        var subnets: [Subnet] = []
    }

    private static let cacheKey = "sonosaur.knownHosts"
    private static let homeNetworksKey = "sonosaur.homeNetworks"
    private static let largestUnfamiliarSubnetMask: UInt32 = 0xFFFF_FC00
    private static let zonePath = "/ZoneGroupTopology/Control"
    private static let zoneService = "urn:schemas-upnp-org:service:ZoneGroupTopology:1"

    // MARK: - Entry point

    static func discover(trigger: Trigger) async -> Outcome {
        // Cached IPs first — cheapest.
        if let devices = await firstTopology(in: cachedHosts()), !devices.isEmpty {
            remember(devices)
            return .found(devices)
        }
        // ARP cache — all recently-seen LAN hosts, no network permission required to read.
        if let devices = await firstTopology(in: hostsFromArpCache()), !devices.isEmpty {
            remember(devices)
            return .found(devices)
        }
        // Full subnet scan fallback.
        guard let subnet = localSubnet() else { return .notFound }
        let scanned = shouldScan(subnet, router: gatewayMAC(in: subnet), home: homeNetworks(), trigger: trigger)
        if scanned, let devices = await firstTopology(in: subnet.hosts), !devices.isEmpty {
            remember(devices)
            return .found(devices)
        }
        // A blocked request fails just like one to an empty address, so ask macOS directly.
        if trigger != .background {
            let probeHost = gatewayIP(in: subnet) ?? subnet.network + 1
            if await localNetworkAccessDenied(probing: uint32ToIP(probeHost)) {
                return .localNetworkDenied
            }
        }
        return scanned ? .notFound : .skippedScan
    }

    // Away from home, sweeping a big office subnet pins the CPU inside CFNetwork for hours.
    // The 5-minute refresh sweeps only networks whose router has had speakers. Launch also sweeps
    // the subnet speakers were found on, or any home-sized network on a fresh install. Refresh
    // sweeps any home-sized network, so Sonosaur can learn a new home instead of locking it out.
    static func shouldScan(_ subnet: Subnet, router: String?, home: HomeNetworks, trigger: Trigger) -> Bool {
        let isHomeRouter = router.map(home.routers.contains) == true
        let isKnownSubnet = home.subnets.contains(subnet)
        let isHomeSized = subnet.mask >= largestUnfamiliarSubnetMask
        switch trigger {
        case .background:
            return isHomeRouter
        case .launch:
            let isFirstRun = home.routers.isEmpty && home.subnets.isEmpty
            return isHomeRouter || isKnownSubnet || (isFirstRun && isHomeSized)
        case .manual:
            return isHomeRouter || isKnownSubnet || isHomeSized
        }
    }

    // MARK: - Concurrent topology probe

    /// Fires ZoneGroupTopology at all `hosts` concurrently; returns devices from the first
    /// successful response. One round trip: find seed + enumerate the whole household.
    private static func firstTopology(in hosts: [String]) async -> [SonosDevice]? {
        guard !hosts.isEmpty else { return nil }
        return await withTaskGroup(of: [SonosDevice]?.self) { group in
            for host in hosts {
                group.addTask {
                    (try? await devicesViaZoneTopology(seedHost: host)).flatMap { $0.isEmpty ? nil : $0 }
                }
            }
            for await result in group {
                if let devices = result {
                    group.cancelAll()
                    return devices
                }
            }
            return nil
        }
    }

    // MARK: - ZoneGroupTopology

    static func devicesViaZoneTopology(seedHost: String) async throws -> [SonosDevice] {
        let xml = try await SoapClient.post(
            host: seedHost,
            path: zonePath,
            service: zoneService,
            action: "GetZoneGroupState",
            bodyXML: ""
        )
        let rawState = try SoapClient.extractTag("ZoneGroupState", from: xml)
        let state = rawState
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#xD;", with: "")
        return parseZoneMembers(from: state)
    }

    // MARK: - ARP cache

    /// Reads all LAN IPs from the kernel ARP table (no network connection needed).
    private static func hostsFromArpCache() -> [String] {
        let loopback = Subnet(network: 0x7F00_0000, mask: 0xFF00_0000)
        let linkLocal = Subnet(network: 0xA9FE_0000, mask: 0xFFFF_0000)
        return arpTableIPs()
            .filter { !loopback.contains($0) && !linkLocal.contains($0) }
            .map(uint32ToIP)
    }

    // MARK: - Subnet scan (fallback)

    struct Subnet: Codable, Hashable {
        let network: UInt32
        let mask: UInt32

        var hosts: [String] {
            let broadcast = network | ~mask
            guard mask < 0xFFFF_FFFE else { return [] }
            return ((network + 1)..<broadcast).map { uint32ToIP($0) }
        }

        func contains(_ ip: UInt32) -> Bool {
            ip & mask == network
        }

        func contains(_ ip: String) -> Bool {
            ipToUInt32(ip).map(contains) ?? false
        }
    }

    private static func localSubnet() -> Subnet? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = ifaddr
        while let curr = ptr {
            let fa = curr.pointee
            defer { ptr = fa.ifa_next }
            guard fa.ifa_addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: fa.ifa_name).hasPrefix("en")
            else { continue }

            var addrBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var maskBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var sa = fa.ifa_addr.pointee
            var sm = fa.ifa_netmask.pointee
            withUnsafeMutablePointer(to: &sa) { p in
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    inet_ntop(AF_INET, &$0.pointee.sin_addr, &addrBuf, socklen_t(INET_ADDRSTRLEN))
                }
            }
            withUnsafeMutablePointer(to: &sm) { p in
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    inet_ntop(AF_INET, &$0.pointee.sin_addr, &maskBuf, socklen_t(INET_ADDRSTRLEN))
                }
            }
            let ipStr = String(cString: addrBuf)
            let maskStr = String(cString: maskBuf)
            guard !ipStr.hasPrefix("127."), !ipStr.hasPrefix("169.254"),
                  let ipInt = ipToUInt32(ipStr),
                  let maskInt = ipToUInt32(maskStr), maskInt != 0
            else { continue }

            return Subnet(network: ipInt & maskInt, mask: maskInt)
        }
        return nil
    }

    // MARK: - XML parsing

    private static func parseZoneMembers(from xml: String) -> [SonosDevice] {
        let memberPattern = #"<Zone(?:Group)?Member\s([^>]*/?>)"#
        guard let memberRegex = try? NSRegularExpression(
            pattern: memberPattern, options: [.dotMatchesLineSeparators]
        ) else { return [] }
        let ns = NSRange(xml.startIndex..., in: xml)
        var seen = Set<String>()
        var devices: [SonosDevice] = []
        for match in memberRegex.matches(in: xml, range: ns) {
            guard let range = Range(match.range(at: 1), in: xml) else { continue }
            let attrs = String(xml[range])
            guard let uuid = xmlAttr("UUID", from: attrs),
                  let location = xmlAttr("Location", from: attrs),
                  let roomName = xmlAttr("ZoneName", from: attrs),
                  let host = URL(string: location)?.host,
                  xmlAttr("Invisible", from: attrs) != "1",  // skip bonded satellites/surrounds/subs
                  !seen.contains(uuid)
            else { continue }
            seen.insert(uuid)
            devices.append(SonosDevice(id: uuid, roomName: roomName, host: host, volume: 0))
        }
        return devices.sorted { $0.roomName < $1.roomName }
    }

    private static func xmlAttr(_ name: String, from attrs: String) -> String? {
        let pattern = #"\b"# + name + #"="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)),
              let r = Range(m.range(at: 1), in: attrs)
        else { return nil }
        return String(attrs[r])
    }

    // MARK: - IP helpers

    private static func ipToUInt32(_ ip: String) -> UInt32? {
        let parts = ip.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4 else { return nil }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }

    private static func uint32ToIP(_ value: UInt32) -> String {
        "\((value >> 24) & 0xFF).\((value >> 16) & 0xFF).\((value >> 8) & 0xFF).\(value & 0xFF)"
    }

    // MARK: - Cache

    static func cachedHosts() -> [String] {
        UserDefaults.standard.stringArray(forKey: cacheKey) ?? []
    }

    static func saveHosts(_ hosts: [String]) {
        UserDefaults.standard.set(hosts, forKey: cacheKey)
    }

    static func homeNetworks() -> HomeNetworks {
        UserDefaults.standard.data(forKey: homeNetworksKey)
            .flatMap { try? JSONDecoder().decode(HomeNetworks.self, from: $0) } ?? HomeNetworks()
    }

    private static func remember(_ devices: [SonosDevice]) {
        saveHosts(devices.map(\.host))
        guard let subnet = localSubnet(), devices.contains(where: { subnet.contains($0.host) }) else { return }
        var home = homeNetworks()
        if let router = gatewayMAC(in: subnet), !home.routers.contains(router) {
            home.routers.append(router)
        }
        if !home.subnets.contains(subnet) {
            home.subnets.append(subnet)
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(home), forKey: homeNetworksKey)
    }
}
