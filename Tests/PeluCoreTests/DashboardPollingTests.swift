import Foundation
import Testing
@testable import PeluCore

@Test func dashboardIgnoresOwnNotificationsAndWakesOnQuotaChanges() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var polling = DashboardPolling()
    let data = AggregateSnapshot.demo(now: start)
    for tick in 0...5 {
        let now = start.addingTimeInterval(Double(tick * 60))
        polling.didFetch(data, restart: tick == 0, now: now)
        polling.didReceiveUpdate(.demo(now: now), now: now.addingTimeInterval(1))
        #expect(polling.nextPoll == now.addingTimeInterval(tick == 5 ? 300 : 60))
    }
    let push = start.addingTimeInterval(310)
    polling.didReceiveUpdate(AggregateSnapshot(macs: []), now: push)
    #expect(polling.nextPoll == push.addingTimeInterval(60))
    polling.didFail(now: push.addingTimeInterval(60))
    #expect(polling.nextPoll == push.addingTimeInterval(120))
}

@Test func idleDashboardChecksBeforeAnOlderHeartbeatLooksOffline() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var polling = DashboardPolling()
    for tick in 0...5 {
        let now = start.addingTimeInterval(Double(tick * 60))
        polling.didFetch(.demo(now: now.addingTimeInterval(-120)), restart: tick == 0, now: now)
    }
    #expect(polling.nextPoll == start.addingTimeInterval(300 + 170))
}
