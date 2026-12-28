import Foundation

@main
struct RateLookupTests {
    static let zone = TimeZone(identifier: "Asia/Shanghai")!
    static let historic = "2025-04-04"
    static let now = ISO8601DateFormatter().date(from: "2025-04-06T12:00:00Z")!
    static let candles = "[[1743811200,0.99953,0.99976,0.99966,0.99961,62458620.1],[1743724800,0.99938,0.99995,0.99959,0.99966,238150061.98]]"

    private static func expectError(_ operation: () async throws -> RateQuote) async {
        do { _ = try await operation(); fatalError("Expected rejection") } catch {}
    }

    private static func fixture(_ url: URL) -> Data {
        precondition(url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil)
        let parts = url.pathComponents
        if url.host == "api.exchange.coinbase.com" {
            precondition(url.path == "/products/USDT-USD/candles")
            precondition(url.query == "granularity=86400&start=2025-04-04&end=2025-04-05")
            return Data(candles.utf8)
        }
        precondition(url.host == "api.frankfurter.dev" && url.path.hasPrefix("/v2/providers/ecb/rate/"))
        let source = parts[parts.count - 2], dest = parts.last!
        precondition(![source,dest].contains("USDT"))
        let number = dest == "SGD" ? "1.4" : "7.2821"
        return Data(#"{"date":"2025-04-04","base":"\#(source)","quote":"\#(dest)","rate":\#(number)}"#.utf8)
    }

    static func main() async {
        do {
            try await offline()
            if CommandLine.arguments.contains("--live") { try await live() }
        } catch {
            print("Rate check failed: \(error.localizedDescription)")
            exit(1)
        }
    }

    private static func offline() async throws {
        let codes = ["USD", "SGD", "CNY", "USDT"]
        for from in codes {
            for to in codes where from != to {
                let quote = try await OnlineRates.lookup(from: from, to: to, date: historic, now: now, timeZone: zone, fetch: fixture)
                precondition(quote.date == historic)
                let value = Decimal(string: quote.rate)!
                let other = from == "USDT" ? to : from
                let spot = Decimal(string: "0.99966")!
                let leg = Decimal(string: other == "USD" ? "1" : (other == "CNY" ? "7.2821" : "1.4"))!
                if from == "USDT" { precondition(value == spot * leg) }
                if to == "USDT" { precondition(abs(value - 1 / (spot * leg)) <= Decimal(string: "0.0000000000005")!) }
                if from != "USDT" && to != "USDT" { precondition(quote.rate == (to == "SGD" ? "1.4" : "7.2821")) }
                precondition((quote.rate.split(separator: ".").dropFirst().first?.count ?? 0) <= 12)
            }
        }
        let weekend = try await OnlineRates.lookup(from: "USD", to: "CNY", date: "2025-04-05", now: now, timeZone: zone, fetch: fixture)
        precondition(weekend.date == historic)
        let beforeUTC = ISO8601DateFormatter().date(from: "2025-04-04T17:30:00Z")!
        let current = try await OnlineRates.lookup(from: "USDT", to: "USD", date: "2025-04-05", now: beforeUTC, timeZone: zone) { url in
            precondition(url.query == "granularity=86400&start=2025-04-03&end=2025-04-05")
            return Data(candles.utf8)
        }
        precondition(current.rate == "0.99966" && current.date == historic && current.source.contains("Latest Trade"))
        let saturday = ISO8601DateFormatter().date(from: "2025-04-05T00:00:01Z")!
        let previousClose = try await OnlineRates.lookup(from: "USDT", to: "USD", date: "2025-04-05", now: saturday, timeZone: zone) { _ in
            Data("[[1743724800,0.99938,0.99995,0.99959,0.99966,238150061.98]]".utf8)
        }
        precondition(previousClose.date == historic && previousClose.source.contains("Closing Price"))
        let mixed = try await OnlineRates.lookup(from: "USDT", to: "CNY", date: "2025-04-05", now: now, timeZone: zone) { url in
            if url.host == "api.exchange.coinbase.com" { return Data(candles.utf8) }
            return fixture(url)
        }
        precondition(mixed.date == "2025-04-05" && mixed.source.contains("2025-04-05") && mixed.source.contains(historic))
        for (from,to,date) in [("USD","USD",historic), ("XXX","USD",historic), ("USD","CNY?query",historic),
                               ("USD","CNY","2025-02-30"), ("USD","CNY","2025-04-08"), ("USD","CNY","2025-04-04&v=x")] {
            await expectError {
                try await OnlineRates.lookup(from: from, to: to, date: date, now: now, timeZone: zone) { _ in fatalError("Invalid request escaped") }
            }
        }
        for invalid in [#"{"base":"USD","quote":"CNY","date":"2025-04-05","rate":1}"#,
                        #"{"base":"USD","quote":"SGD","date":"2025-04-04","rate":7}"#,
                        #"{"base":"USD","quote":"CNY","date":"2025-04-04","rate":0}"#, "null", "{}"] {
            await expectError {
                try await OnlineRates.lookup(from: "USD", to: "CNY", date: historic, now: now, timeZone: zone) { _ in Data(invalid.utf8) }
            }
        }
        for invalid in ["[]", "[[1743811200,0.99,1,1,1,0]]", "[[1743724800,0.99,1,1,-1,0]]", "[[1743724800,1]]"] {
            await expectError {
                try await OnlineRates.lookup(from: "USDT", to: "USD", date: historic, now: now, timeZone: zone) { _ in Data(invalid.utf8) }
            }
        }
        print("PASS offline · all 12 directions, decimal precision, day boundaries, missing and invalid data")
    }

    private static func live() async throws {
        for (from, to, day) in [("USD","CNY","2025-04-05"), ("USDT","USD",historic),
                                ("USDT","CNY","2025-04-05"), ("SGD","USDT",historic)] {
            let result = try await OnlineRates.lookup(from: from, to: to, date: day)
            print("LIVE \(day) \(from) → \(to) = \(result.rate) [\(result.date)] \(result.source)")
            precondition(result.date <= day && Decimal(string: result.rate)! > 0)
            if from == "USD" { precondition(result.date == historic) }
            if from == "USDT" && to == "USD" { precondition(result.rate == "0.99966") }
        }
        print("PASS live · both public providers and cross rates")
    }
}
