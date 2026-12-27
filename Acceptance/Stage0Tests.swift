import Foundation
import Testing
import HubCore

@Test func developmentVaultIsACopyOutsideICloud() {
    #expect(FileManager.default.fileExists(atPath: HubPaths.developmentVault.path))
    #expect(!HubPaths.isInICloud(HubPaths.developmentVault))
}

@Test func symlinkToTheRealVaultCountsAsICloud() {
    #expect(HubPaths.isInICloud(URL.documentsDirectory.appending(path: "ObsidianHub")))
}

@Test func iCloudCheckFollowsLinksToFilesThatDoNotExistYet() throws {
    let files = FileManager.default
    let base = files.temporaryDirectory.appending(path: "hub-\(UUID().uuidString)")
    defer { try? files.removeItem(at: base) }
    let cloud = base.appending(path: "Mobile Documents")
    let plain = base.appending(path: "Plain")
    try files.createDirectory(at: cloud.appending(path: "Vault"), withIntermediateDirectories: true)
    try files.createDirectory(at: plain, withIntermediateDirectories: true)
    try files.createSymbolicLink(at: base.appending(path: "link"), withDestinationURL: cloud.appending(path: "Vault"))
    try files.createSymbolicLink(at: base.appending(path: "dangling"), withDestinationURL: cloud.appending(path: "Gone"))

    for path in ["link", "link/new.md", "link/a/b.md", "dangling", "dangling/new.md",
                 "Mobile Documents/new.md", "mobile documents/Vault/new.md", "Plain/../link/new.md"] {
        #expect(HubPaths.isInICloud(base.appending(path: path), root: cloud), "\(path)")
    }
    for path in ["Plain", "Plain/new.md", "Mobile Documents 2/new.md", "link/../Plain/new.md"] {
        #expect(!HubPaths.isInICloud(base.appending(path: path), root: cloud), "\(path)")
    }
}
