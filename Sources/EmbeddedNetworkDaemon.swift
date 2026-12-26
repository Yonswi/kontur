// Default fallback when compiled without a generated digest (unit tests).
// Scripts/build.sh compiles a build-specific file overriding this constant inside the app Mach-O.
#if !EMBEDDED_NETWORK_DAEMON_SHA256
enum EmbeddedNetworkDaemon {
    static let sha256: String? = nil
}
#endif
