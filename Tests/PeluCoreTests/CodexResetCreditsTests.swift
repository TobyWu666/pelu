#if os(macOS)
import Foundation
@testable import PeluCore
import Testing

struct CodexResetCreditsTests {
    private func decode(_ json: String) throws -> CodexAppServerClient.GetAccountRateLimitsResponse {
        try CodexAppServerClient.decoder.decode(CodexAppServerClient.GetAccountRateLimitsResponse.self, from: Data(json.utf8))
    }

    @Test func keepsCountAndSoonestAvailableExpiry() throws {
        let response = try decode("""
        {"rateLimits":{"primary":{"usedPercent":40}},
         "rateLimitResetCredits":{"availableCount":2,"credits":[
           {"id":"a","resetType":"codexRateLimits","status":"available","grantedAt":1,"expiresAt":2000,"title":"t"},
           {"id":"b","resetType":"codexRateLimits","status":"redeemed","grantedAt":1,"expiresAt":1000},
           {"id":"c","resetType":"codexRateLimits","status":"available","grantedAt":1,"expiresAt":1500}]}}
        """)
        let credits = try #require(response.rateLimitResetCredits?.summary)
        #expect(credits.availableCount == 2)
        #expect(credits.nextExpiry == Date(timeIntervalSince1970: 1500))
    }

    @Test func countWithoutDetails() throws {
        let response = try decode("""
        {"rateLimits":{},"rateLimitResetCredits":{"availableCount":1,"credits":null}}
        """)
        #expect(response.rateLimitResetCredits?.summary == UsageResetCredits(availableCount: 1))
    }

    @Test func olderServersWithoutCredits() throws {
        let response = try decode(#"{"rateLimits":{}}"#)
        #expect(response.rateLimitResetCredits == nil)
    }

    @Test func metricCarriesCreditsThroughCopiesAndCoding() throws {
        let credits = UsageResetCredits(availableCount: 2, nextExpiry: Date(timeIntervalSince1970: 1_800_000_000))
        let snapshot = CodexQuotaSnapshot(
            rateLimits: .init(primary: .init(usedPercent: 10), secondary: nil),
            fetchedAt: Date(), source: .appServerRead, resetCredits: credits
        )
        let metric = snapshot.asUsageMetric().withNote("x").attachingTokenUsage(nil)
        #expect(metric.resetCredits == credits)
        let data = try JSONEncoder().encode(metric)
        #expect(try JSONDecoder().decode(UsageMetric.self, from: data).resetCredits == credits)
    }
}
#endif
