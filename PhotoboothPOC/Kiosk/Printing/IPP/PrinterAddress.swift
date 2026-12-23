import Foundation

/// Where an IPP printer or print queue listens: `ipp://` or `ipps://`, host, port and resource path.
/// A bare host means a photo printer's `ipp://<host>:631/ipp/print`; a Mac or CUPS queue is
/// `ipp://<host>:631/printers/<name>`, which discovery reads from the Bonjour `rp` TXT record.
struct PrinterAddress: Hashable, Sendable {
    enum Scheme: String, Sendable { case ipp, ipps }

    static let defaultPort = 631
    static let defaultPath = "/ipp/print"
    /// UserDefaults keys: the full URI now, the bare host before it.
    static let uriKey = "printerURI"
    static let legacyHostKey = "printerHost"

    let scheme: Scheme
    let host: String
    let port: Int
    let path: String

    init(scheme: Scheme = .ipp, host: String, port: Int = PrinterAddress.defaultPort, path: String = PrinterAddress.defaultPath) {
        self.scheme = scheme
        self.host = host
        self.port = port
        self.path = path.hasPrefix("/") ? path : "/" + path
    }

    /// A bare host (`selphy.local`, `192.168.1.20`), `host:port`, or an `ipp://` / `ipps://` URL
    /// (`http://` and `https://` read as the same). Nil for anything else.
    init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let hasScheme = trimmed.contains("://")
        guard let components = URLComponents(string: hasScheme ? trimmed : "ipp://" + trimmed),
              let host = components.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty,
              components.user == nil, components.query == nil, components.fragment == nil else { return nil }
        let scheme: Scheme
        switch components.scheme?.lowercased() {
        case "ipp", "http": scheme = .ipp
        case "ipps", "https": scheme = .ipps
        default: return nil
        }
        // A bare host names only the printer; a path needs the scheme so "host/path" isn't a typo'd host.
        if !hasScheme, !components.path.isEmpty { return nil }
        guard !host.contains(where: { "/?#@".contains($0) }) else { return nil }
        if let port = components.port, !(1...65535).contains(port) { return nil }
        self.init(scheme: scheme, host: host, port: components.port ?? Self.defaultPort,
                  path: components.path.isEmpty || components.path == "/" ? Self.defaultPath : components.path)
    }

    /// The printer's own name for itself, sent as `printer-uri` and saved with accepted jobs.
    var uri: String { "\(scheme.rawValue)://\(hostForURL):\(port)\(path)" }
    /// Where the IPP requests are POSTed.
    var httpURL: URL { URL(string: "\(scheme == .ipps ? "https" : "http")://\(hostForURL):\(port)\(path)")! }
    /// A bare host for the default address, the full URI otherwise (shown and typed in Printer settings).
    var displayText: String { isDefault ? host : uri }
    /// The paper count's key. A default address keeps the key it had when only the host was saved.
    var paperKey: String { "ipp.paperRemaining.\(displayText)" }

    private var hostForURL: String { host.contains(":") ? "[\(host)]" : host }
    private var isDefault: Bool { scheme == .ipp && port == Self.defaultPort && path == Self.defaultPath }

    /// The saved printer, moving a host saved before full URIs to `printerURI`.
    static func saved(in defaults: UserDefaults) -> PrinterAddress? {
        if let text = defaults.string(forKey: uriKey) { return PrinterAddress(parsing: text) }
        guard let host = defaults.string(forKey: legacyHostKey), let address = PrinterAddress(parsing: host) else { return nil }
        defaults.set(address.uri, forKey: uriKey)
        defaults.removeObject(forKey: legacyHostKey)
        return address
    }

    static func save(_ address: PrinterAddress?, in defaults: UserDefaults) {
        defaults.removeObject(forKey: legacyHostKey)
        if let address { defaults.set(address.uri, forKey: uriKey) } else { defaults.removeObject(forKey: uriKey) }
    }

    /// An address from a Bonjour resolution: the service type picks the scheme, `rp` the path
    /// (`ipp/print` on AirPrint printers, `printers/<name>` on a Mac). Without `rp`, `ipp/print`.
    static func discovered(host: String, port: Int, serviceType: String, txt: [String: Data]) -> PrinterAddress {
        let scheme: Scheme = serviceType.hasPrefix("_ipps") ? .ipps : .ipp
        let resource = txt["rp"].map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
        return PrinterAddress(scheme: scheme, host: host, port: port > 0 ? port : defaultPort,
                              path: resource.map { "/" + $0 } ?? defaultPath)
    }
}
