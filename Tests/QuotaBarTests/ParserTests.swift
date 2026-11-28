import XCTest
@testable import QuotaBar

final class ParserTests: XCTestCase {
    func testClaudePayloadParsing() {
        let json = """
        {
          "five_hour": { "utilization": 42.5, "resets_at": "2026-11-28T20:00:00Z" },
          "seven_day": { "utilization": 18.0, "resets_at": "2026-12-04T00:00:00Z" },
          "seven_day_sonnet": { "utilization": 12.0, "resets_at": "2026-12-04T00:00:00Z" }
        }
        """.data(using: .utf8)!

        let snap = ClaudeProvider.parseUsagePayload(
            data: json,
            accountEmail: "dev@example.com",
            sourceName: "OAuth (Keychain)"
        )

        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.status, .ok)
        XCTAssertEqual(snap?.primaryWindow?.usedPercent, 42.5)
        XCTAssertEqual(snap?.secondaryWindow?.usedPercent, 18.0)
        XCTAssertEqual(snap?.extraWindows.count, 1)
    }

    func testCodexAppServerParsing() {
        let stdout = """
        {"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"codex"}}}
        {"jsonrpc":"2.0","id":2,"result":{"account":{"email":"user@openai.com","planType":"plus"}}}
        {"jsonrpc":"2.0","id":3,"result":{"rateLimits":{"primary":{"usedPercent":63,"windowDurationMins":300,"resetsAt":1890000000},"secondary":{"usedPercent":27,"windowDurationMins":10080,"resetsAt":1890500000}}}}
        """

        let snap = CodexProvider.parseAppServerOutput(stdout)
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.status, .ok)
        XCTAssertEqual(snap?.accountLabel, "user@openai.com")
        XCTAssertEqual(snap?.planLabel, "ChatGPT Plus")
        XCTAssertEqual(snap?.primaryWindow?.usedPercent, 63)
        XCTAssertEqual(snap?.primaryWindow?.label, "5-Hour Limit")
        XCTAssertEqual(snap?.secondaryWindow?.usedPercent, 27)
        XCTAssertEqual(snap?.secondaryWindow?.label, "Weekly Limit")
    }

    func testAntigravityQuotaSummaryParsing() {
        let json = """
        {
          "email": "builder@gmail.com",
          "planName": "Google AI Pro",
          "buckets": [
            { "modelGroup": "Gemini Models", "remainingFraction": 0.72, "windowType": "five_hour", "resetTime": "2026-11-28T21:00:00Z" },
            { "modelGroup": "Gemini Models", "remainingFraction": 0.85, "windowType": "weekly", "resetTime": "2026-12-03T00:00:00Z" }
          ]
        }
        """.data(using: .utf8)!

        let snap = AntigravityProvider.parseAntigravityPayload(data: json, sourceName: "Antigravity App")
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.status, .ok)
        XCTAssertEqual(snap?.accountLabel, "builder@gmail.com")
        XCTAssertEqual(snap?.primaryWindow?.usedPercent ?? 0, 28.0, accuracy: 0.01)
        XCTAssertEqual(snap?.secondaryWindow?.usedPercent ?? 0, 15.0, accuracy: 0.01)
    }

    func testAntigravityGetUserStatusParsing() {
        let json = """
        {
          "userStatus": {
            "email": "builder@gmail.com",
            "planStatus": { "planInfo": { "planName": "Pro" } },
            "cascadeModelConfigData": {
              "clientModelConfigs": [
                { "label": "Gemini 2.5 Pro", "quotaInfo": { "remainingFraction": 0.4, "resetTime": "2026-11-28T22:00:00Z" } },
                { "label": "Claude Sonnet", "quotaInfo": { "remainingFraction": 0.8, "resetTime": "2026-11-28T22:00:00Z" } }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let snap = AntigravityProvider.parseAntigravityPayload(data: json, sourceName: "Antigravity IDE")
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.primaryWindow?.label, "Gemini 2.5 Pro")
        XCTAssertEqual(snap?.primaryWindow?.usedPercent ?? 0, 60.0, accuracy: 0.01)
        XCTAssertEqual(snap?.secondaryWindow?.label, "Claude Sonnet")
        XCTAssertEqual(snap?.secondaryWindow?.usedPercent ?? 0, 20.0, accuracy: 0.01)
    }
}
