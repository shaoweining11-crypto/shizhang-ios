import Foundation

struct RateQuote: Sendable {
    let rate: String
    let date: String
    let source: String
}

private final class RateRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct RateLookupFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum OnlineRates {
    private static let fiatHost = "api.frankfurter.dev"
    private static let cryptoHost = "api.exchange.coinbase.com"
    private static let currencies: Set<String> = Set(BookCurrency.codes)
    private static let utc = TimeZone(secondsFromGMT: 0)!

    private struct Fiat: Decodable {
        let base, quote, date: String
        let rate: Decimal
    }

    private struct Candle: Decodable {
        let time: Int64
        let close: Decimal

        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            time = try row.decode(Int64.self)
            let low = try row.decode(Decimal.self)
            let high = try row.decode(Decimal.self)
            _ = try row.decode(Decimal.self) // open
            close = try row.decode(Decimal.self)
            guard low > 0, low <= close, close <= high else {
                throw RateLookupFailure("The trade price returned by Coinbase is invalid.")
            }
        }
    }

    static func lookup(from: String, to: String, date: String) async throws -> RateQuote {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config, delegate: RateRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            return try await lookup(from: from, to: to, date: date, now: Date(), timeZone: .current) { url in
                guard url.scheme == "https", url.host == fiatHost || url.host == cryptoHost,
                      url.user == nil, url.password == nil, url.port == nil else {
                    throw RateLookupFailure("Unsupported rate source.")
                }
                var request = URLRequest(url: url)
                request.httpShouldHandleCookies = false
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                request.setValue("Shizhang/1.0", forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, http.url == url else {
                    throw RateLookupFailure("The rate service responded abnormally.")
                }
                switch http.statusCode {
                case 200: break
                case 404, 422: throw RateLookupFailure("No reference rate for this currency or date yet; please enter it manually.")
                case 429: throw RateLookupFailure("Too many lookups; please try again later.")
                default: throw RateLookupFailure("The rate service is temporarily unavailable (HTTP \(http.statusCode)).")
                }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < 65536 else { throw RateLookupFailure("The rate data format is abnormal.") }
                    data.append(byte)
                }
                return data
            }
        } catch is DecodingError {
            throw RateLookupFailure("The data returned by the rate service is unrecognized.")
        } catch let error as URLError where error.code != .cancelled {
            throw RateLookupFailure("Could not connect to the rate service; please check your network or try again later.")
        }
    }

    // The injectable clock and transport also let tests exercise a date change
    // across UTC midnight without sending any requests.
    static func lookup(from: String, to: String, date: String, now: Date, timeZone: TimeZone,
                       fetch: (URL) async throws -> Data) async throws -> RateQuote {
        guard currencies.contains(from), currencies.contains(to), from != to else {
            throw RateLookupFailure("Please choose two different, supported currencies.")
        }
        guard parse(date) != nil, date <= day(now, zone: timeZone) else {
            throw RateLookupFailure("Please choose a valid date; future rates cannot be looked up.")
        }
        try Task.checkCancellation()
        if from != "USDT", to != "USDT" {
            let quote = try await fiat(from, to, date: date, fetch: fetch)
            return RateQuote(rate: try formatted(quote.rate), date: quote.date, source: "European Central Bank · Frankfurter")
        }

        // USD is the bridge, never a substitute for the USDT/USD trade.
        let utcToday = day(now, zone: utc)
        let trade = try await crypto(date: min(utcToday, date), utcToday: utcToday, fetch: fetch)
        let traded = day(Date(timeIntervalSince1970: TimeInterval(trade.time)), zone: utc)
        let style = traded == utcToday ? "Latest Trade" : "Closing Price"
        var sources = "Coinbase USDT/USD · \(traded) UTC \(style)"
        var result = trade.close
        var observed = traded
        let other = from == "USDT" ? to : from
        if other != "USD" {
            try Task.checkCancellation()
            let leg = try await fiat("USD", other, date: date, fetch: fetch)
            result *= leg.rate
            observed = max(traded, leg.date)
            sources += "\nEuropean Central Bank (Frankfurter) USD/\(other) · \(leg.date)"
        }
        if to == "USDT" { result = 1 / result }
        return RateQuote(rate: try formatted(result), date: observed, source: sources)
    }

    private static func fiat(_ from: String, _ to: String, date: String,
                             fetch: (URL) async throws -> Data) async throws -> Fiat {
        guard let url = URL(string: "https://\(fiatHost)/v2/providers/ecb/rate/\(from)/\(to)?date=\(date)") else {
            throw RateLookupFailure("Cannot build the lookup URL.")
        }
        let quote = try JSONDecoder().decode(Fiat.self, from: await fetch(url))
        guard quote.base == from, quote.quote == to, parse(quote.date) != nil, quote.date <= date,
              quote.rate > 0, quote.rate < 10_000_000_000 else {
            throw RateLookupFailure("The ECB quote's currency, date, or value is invalid.")
        }
        return quote
    }

    private static func crypto(date: String, utcToday: String,
                               fetch: (URL) async throws -> Data) async throws -> Candle {
        guard let midnight = parse(date) else { throw RateLookupFailure("Cannot recognize the trade date.") }
        // Coinbase can return extra buckets, including the next day's midnight.
        // Only an unfinished UTC day may fall back to the previous daily close.
        let newest = Int64(midnight.timeIntervalSince1970)
        let oldest = date == utcToday ? newest - 86400 : newest
        let start = day(Date(timeIntervalSince1970: TimeInterval(oldest)), zone: utc)
        let end = day(midnight.addingTimeInterval(86400), zone: utc)
        guard let url = URL(string: "https://\(cryptoHost)/products/USDT-USD/candles?granularity=86400&start=\(start)&end=\(end)") else {
            throw RateLookupFailure("Cannot build the lookup URL.")
        }
        let candles = try JSONDecoder().decode([Candle].self, from: await fetch(url))
        guard let candle = candles.first(where: { $0.time == newest }) ?? candles.first(where: { $0.time == oldest }),
              candle.close > 0, candle.close < 10_000_000_000 else {
            throw RateLookupFailure("Coinbase has no USDT/USD trades on the selected date.")
        }
        return candle
    }

    private static func formatted(_ number: Decimal) throws -> String {
        var value = number
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 12, .plain)
        guard !rounded.isNaN, rounded > 0, rounded < 10_000_000_000 else {
            throw RateLookupFailure("The reference rate is outside the range the ledger supports.")
        }
        return NSDecimalNumber(decimal: rounded).stringValue
    }

    private static func day(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func parse(_ text: String) -> Date? {
        guard text.utf8.count == 10 else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              day(date, zone: utc) == text else { return nil }
        return date
    }
}
