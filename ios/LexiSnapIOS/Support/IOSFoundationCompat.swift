import Foundation

#if os(iOS)
/// Compatibility shim so shared `Sources/LexiSnapBridge/LexiSnapEngineClient.swift`
/// compiles unmodified on iOS without duplicating bridge source code.
extension FileManager {
    var homeDirectoryForCurrentUser: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }
}
#endif
