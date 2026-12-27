import Foundation
import HubCore

setvbuf(stdout, nil, _IOLBF, 0)
do {
    try HubPaths.prepareSupport()
    let daemon = try Daemon(vault: HubPaths.vault, support: HubPaths.support)
    try daemon.start()
    let counts = try daemon.engine.index.counts()
    print("hubd: ready, \(counts.notes) notes, \(counts.issues) issues in \(HubPaths.vault.path)")
    withExtendedLifetime(daemon) { dispatchMain() }
} catch {
    FileHandle.standardError.write(Data("hubd: \(error)\n".utf8))
    exit(1)
}
