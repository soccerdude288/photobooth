/// The Remote protocol's version (`RemoteProtocol.version`, whose comment lists what each one added). Its
/// own file, so the UI tests compile it too and build pairing codes for the current version.
enum RemoteProtocolVersion {
    static let current = 14
}
