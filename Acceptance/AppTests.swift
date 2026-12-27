import Foundation
import Testing
@testable import HubCore

@Suite struct AppTests {
    @Test func anOlderHelperMakesWayAndACurrentOneStays() throws {
        let box = try Sandbox(), client = HubClient(box.support.appending(path: "hubd.sock"))
        let (p, _) = try start("hubd", [], box)
        defer { if p.isRunning { p.terminate() } }
        let end = Date.now.addingTimeInterval(20)
        while !client.isUp, .now < end { usleep(50_000) }
        #expect(client.pid == p.processIdentifier)
        Helper.retire(client)
        #expect(client.isUp && p.isRunning)
        Helper.retire(client, before: Helper.version + 1)
        p.waitUntilExit()
        #expect(!client.isUp)
    }

    @Test func theVaultCanBeChosenInAFile() throws {
        let box = try Sandbox(), file = box.base.appending(path: "vault.txt")
        #expect(HubPaths.chosen(file) == nil)
        try "  ~/Notes/My vault \nsomething else\n".write(to: file, atomically: true, encoding: .utf8)
        #expect(HubPaths.chosen(file)?.path == NSHomeDirectory() + "/Notes/My vault")
        try "\n \n".write(to: file, atomically: true, encoding: .utf8)
        #expect(HubPaths.chosen(file) == nil)
    }
}
