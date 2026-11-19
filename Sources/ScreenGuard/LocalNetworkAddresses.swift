import Darwin
import Foundation

enum LocalNetworkAddresses {
    static func read() -> [String]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var addresses = Set<String>(), current = head
        while let entry = current {
            defer { current = entry.pointee.ifa_next }
            let value = entry.pointee
            guard value.ifa_flags & UInt32(IFF_UP) != 0, value.ifa_flags & UInt32(IFF_RUNNING) != 0,
                  value.ifa_flags & UInt32(IFF_LOOPBACK) == 0, let address = value.ifa_addr,
                  address.pointee.sa_family == AF_INET || address.pointee.sa_family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host), name = String(cString: value.ifa_name)
            guard shouldInclude(ip, family: Int32(address.pointee.sa_family)) else { continue }
            addresses.insert("\(name)：\(ip)")
        }
        return Array(addresses.sorted().prefix(24))
    }

    static func shouldInclude(_ address: String, family: Int32) -> Bool {
        guard let canonical = IPAddress.canonical(address) else { return false }
        if family == AF_INET {
            return canonical != "0.0.0.0" && !canonical.hasPrefix("127.") &&
                (canonical.split(separator: ".").first.flatMap { Int($0) }.map { $0 < 224 } ?? false)
        }
        guard family == AF_INET6 else { return false }
        let lower = canonical.lowercased()
        return lower != "::" && lower != "::1" && !lower.hasPrefix("ff") &&
            !["fe8", "fe9", "fea", "feb"].contains(where: lower.hasPrefix)
    }
}
