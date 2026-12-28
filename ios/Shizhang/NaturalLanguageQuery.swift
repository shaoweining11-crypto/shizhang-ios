import Foundation

/// Structured natural-language query parser and exact Decimal aggregator for
/// expense queries in the ledger search bar. Retrieval only selects matching
/// rows; every monetary sum is computed strictly with Decimal and grouped by
/// currency (never summed across currencies and never computed by a model).
struct ExpenseQueryPlan {
    let rawQuery: String
    var isNaturalLanguage: Bool
    var startDate: String?
    var endDate: String?
    var dateLabel: String?
    var invalidDate = false
    var kind: String?
    var includeLinkedRefunds: Bool = false
    var kindLabel: String?
    var currency: String?
    var categories: Set<String> = []
    var keywordGroups: [[String]] = []
    var requiredKeywordGroups: [[String]] = []
    var excludeKeywords: [String] = []
    var categoryLabel: String?
    var wantsBreakdown: Bool = false

    var filterChips: [String] {
        var chips: [String] = []
        if let dateLabel { chips.append(dateLabel) }
        if let kindLabel { chips.append(kindLabel) }
        if let currency { chips.append(currency) }
        if let categoryLabel { chips.append(categoryLabel) }
        for group in keywordGroups + requiredKeywordGroups {
            if let first = group.first, !chips.contains(first) { chips.append(first) }
        }
        return chips
    }
}

struct ExpenseCurrencyTotal: Identifiable {
    let currency: String
    let grossExpense: Decimal
    let refund: Decimal
    let netTotal: Decimal
    let count: Int
    var id: String { currency }
}

struct ExpenseMerchantBreakdown: Identifiable {
    let merchant: String
    let currency: String
    let total: Decimal
    let count: Int
    var id: String { "\(currency)|\(merchant)" }
}

struct ExpenseQueryResult {
    let plan: ExpenseQueryPlan
    let rows: [LedgerRow]
    let totalsByCurrency: [ExpenseCurrencyTotal]
    let baseTotal: Decimal?
    let missingBaseCount: Int
    let breakdown: [ExpenseMerchantBreakdown]
}

enum ExpenseQuery {
    static let examples = [
        "How much did I spend on food last month",
        "Where did my recent taxi rides go",
        "Spending this month",
        "Coffee yesterday"
    ]

    private struct DomainRule {
        let triggers: [String]
        let label: String
        let categories: Set<String>
        let keywords: [String]
        let excludes: [String]
        let matchEither: Bool
    }

    private static let domainRules: [DomainRule] = [
        DomainRule(
            triggers: ["taxi", "taxis", "didi", "grab", "uber", "ride-hailing", "ride hailing", "cab", "rideshare"],
            label: "Taxi",
            categories: ["Transport", "Transportation"],
            keywords: ["taxi", "didi", "grab", "gojek", "uber", "amap", "cab", "tada", "comfort", "caocao", "t3"],
            excludes: ["metro", "subway", "bus", "train", "high-speed rail", "gas", "fuel", "parking", "top-up", "transport card", "food", "mart"],
            matchEither: false
        ),
        DomainRule(
            triggers: ["metro", "subway", "bus", "commute"],
            label: "Metro & Bus",
            categories: ["Transport", "Transportation"],
            keywords: ["metro", "subway", "mrt", "bus", "ez-link", "ezlink", "simplygo", "transport card", "ride"],
            excludes: [],
            matchEither: false
        ),
        DomainRule(
            triggers: ["coffee", "kopi", "milk tea", "bubble tea", "starbucks", "luckin"],
            label: "Coffee & Tea",
            categories: [],
            keywords: ["coffee", "kopi", "starbucks", "luckin", "manner", "lavazza", "costa", "milk tea", "heytea", "chagee", "cha bai dao", "mixue", "koithé", "chicha"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["takeout", "takeaway", "food delivery", "meituan", "ele.me"],
            label: "Takeout",
            categories: [],
            keywords: ["takeout", "takeaway", "meituan", "ele.me", "grabfood", "foodpanda", "deliveroo"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["dining", "food", "meals", "meal", "breakfast", "lunch", "dinner", "supper", "restaurant", "eating out", "eat out"],
            label: "Dining",
            categories: ["Dining"],
            keywords: ["restaurant", "canteen", "bistro", "hotpot", "bbq", "ramen", "noodle", "noodles", "coffee", "milk tea", "mcdonald", "kfc", "takeout", "grill", "japanese", "cuisine", "snacks", "food"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["transport", "transportation", "fare", "commuting"],
            label: "Transport",
            categories: ["Transport", "Transportation"],
            keywords: ["transport", "transportation", "taxi", "didi", "metro", "subway", "bus", "train", "uber", "grab", "mrt", "parking", "fuel"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["groceries", "grocery", "supermarket", "daily goods", "daily necessities"],
            label: "Groceries & Daily Goods",
            categories: ["Supermarket", "Daily Goods", "Groceries"],
            keywords: ["supermarket", "grocery", "hema", "sam's club", "dingdong", "yonghui", "rt-mart", "fairprice", "ntuc", "cold storage", "sheng siong", "7-11", "familymart", "convenience store", "daily goods"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["shopping", "shop", "online shopping", "taobao", "jd", "pinduoduo", "amazon", "shopee", "lazada"],
            label: "Shopping",
            categories: ["Shopping"],
            keywords: ["shopping", "taobao", "tmall", "jd", "pinduoduo", "amazon", "shopee", "lazada", "bookstore", "apple", "uniqlo", "ikea"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["rent", "rental", "housing", "accommodation"],
            label: "Housing",
            categories: ["Rent", "Housing"],
            keywords: ["rent", "rental", "lease", "property fee", "mortgage", "utilities", "rental income"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["utilities", "electricity bill", "water bill", "gas bill", "broadband", "phone bill", "internet bill", "bills"],
            label: "Utilities",
            categories: ["Utilities"],
            keywords: ["water bill", "electricity bill", "utilities", "gas bill", "broadband", "phone bill", "internet bill", "property fee", "sp group", "singtel", "starhub", "m1"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["entertainment", "movie", "movies", "cinema", "theater", "shows", "games", "steam", "ktv", "singing"],
            label: "Entertainment",
            categories: ["Entertainment"],
            keywords: ["movie", "cinema", "theater", "show", "game", "games", "steam", "playstation", "nintendo", "ktv", "netflix", "spotify"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["travel", "trip", "flights", "flight", "hotels", "hotel", "homestay"],
            label: "Travel",
            categories: ["Travel"],
            keywords: ["flight", "flights", "airfare", "hotel", "homestay", "travel", "trip", "airbnb", "agoda", "booking", "ctrip", "fliggy"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["medical", "doctor", "hospital", "pharmacy", "medicine", "checkup", "clinic", "dental"],
            label: "Medical",
            categories: ["Medical"],
            keywords: ["hospital", "clinic", "pharmacy", "medicine", "checkup", "medical", "dental"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["education", "study", "books", "book", "courses", "course", "tuition", "training", "bookstore"],
            label: "Education",
            categories: ["Education"],
            keywords: ["bookstore", "course", "tuition", "training", "education", "kindle", "books", "book"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["subscription", "subscriptions", "membership", "renewal", "icloud", "chatgpt", "claude", "openai"],
            label: "Subscriptions",
            categories: ["Subscriptions"],
            keywords: ["subscription", "membership", "renewal", "icloud", "chatgpt", "claude", "openai", "youtube", "netflix", "spotify", "apple one"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["social", "red packet", "gift", "gifts", "treating", "treat"],
            label: "Social",
            categories: ["Social"],
            keywords: ["red packet", "gift", "gifts", "social", "treating", "treat"],
            excludes: [],
            matchEither: true
        ),
        DomainRule(
            triggers: ["fee", "fees", "financial services", "annual fee", "interest"],
            label: "Financial Services",
            categories: ["Financial Services"],
            keywords: ["fee", "fees", "annual fee", "service fee", "exchange difference", "bank"],
            excludes: [],
            matchEither: true
        )

    ]

    private static let questionWords = [
        "how much did i spend", "how much did i", "how much", "how many", "in total", "altogether",
        "where did it go", "where did", "where", "which places", "which shops", "which merchants",
        "show me", "look up", "calculate", "statistics", "breakdown", "summary", "details", "detail",
        "spending", "expenses", "expense", "spent", "spend", "cost", "paid", "bought", "used", "use",
        "what", "which", "did", "does", "was", "were", "are", "is", "the", "and", "or",
        "of", "on", "in", "at", "for", "to", "my", "me", "i", "a", "an"

    ]

    static func parse(_ raw: String, today: String) -> ExpenseQueryPlan {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else {
            return ExpenseQueryPlan(rawQuery: trimmed, isNaturalLanguage: false)
        }
        var lower = trimmed.lowercased()
        var plan = ExpenseQueryPlan(rawQuery: trimmed, isNaturalLanguage: false)
        var signals = 0

        // 1. Question / breakdown intent
        let breakdownTriggers = ["where did", "where", "which places", "which shops", "which merchants", "merchants", "merchant", "ranking", "rankings", "breakdown", "distribution", "frequent", "most"]
        if breakdownTriggers.contains(where: { lower.contains($0) }) {
            plan.wantsBreakdown = true
            signals += 1
        }
        let amountQuestionTriggers = ["spent", "spend", "spending", "expense", "expenses", "how much", "how many", "total", "in total", "altogether", "summary", "statistics", "cost", "used"]
        if amountQuestionTriggers.contains(where: { lower.contains($0) }) {
            signals += 1
        }

        // 2. Date range extraction
        lower = lower.replacingOccurrences(of: "\u{00A0}", with: " ")
        let beforeDate = lower
        if let dateMatch = extractDateRange(from: &lower, today: today) {
            plan.startDate = dateMatch.start
            plan.endDate = dateMatch.end
            plan.dateLabel = dateMatch.label
            signals += 1
        } else if lower != beforeDate {
            // A time expression was consumed but didn't resolve to a valid range.
            plan.invalidDate = true
            plan.isNaturalLanguage = true
            return plan
        }

        // 3. Kind extraction
        if let kindMatch = extractKind(from: &lower) {
            plan.kind = kindMatch.kind
            plan.includeLinkedRefunds = kindMatch.includeRefunds
            plan.kindLabel = kindMatch.label
            signals += 1
        }

        // 4. Currency extraction
        if let code = extractCurrency(from: &lower) {
            plan.currency = code
            signals += 1
        }

        // 5. Domain / category / synonym recall
        for rule in domainRules {
            if let hit = rule.triggers.first(where: { lower.contains($0) }) {
                lower = lower.replacingOccurrences(of: hit, with: " ")
                if rule.matchEither { plan.categories.formUnion(rule.categories) }
                if !rule.keywords.isEmpty { plan.keywordGroups.append(rule.keywords) }
                plan.excludeKeywords.append(contentsOf: rule.excludes)
                let brands: [String: [String]] = [
                    "grab": ["grab"], "uber": ["uber"],
                    "didi": ["didi"],
                    "luckin": ["luckin"], "starbucks": ["starbucks"],
                    "taobao": ["taobao"], "jd": ["jd", "jd.com"],
                    "meituan": ["meituan"], "ele.me": ["ele.me"]
                ]
                if let names = brands[hit] { plan.requiredKeywordGroups.append(names) }
                plan.categoryLabel = plan.categoryLabel.map { "\($0)·\(rule.label)" } ?? rule.label
                if plan.kind == nil {
                    plan.kind = "expense"
                    plan.includeLinkedRefunds = true
                }
                signals += 1
                break
            }
        }

        // Remove question scaffolding to see if any extra merchant/keyword remains.
        var residual = lower
        if plan.wantsBreakdown {
            for word in ["which places", "which shops", "which merchants", "merchants", "merchant", "ranking", "rankings", "breakdown", "distribution", "frequent", "most"] {
                residual = residual.replacingOccurrences(of: word, with: " ")
            }
        }
        for word in questionWords where word.contains(" ") {
            residual = residual.replacingOccurrences(of: word, with: " ")
        }
        let tokens = residual.split { $0.isWhitespace || $0 == "," || $0 == "." || $0 == ":" || $0 == ";" }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "?!")) }
            .filter { !$0.isEmpty && !questionWords.contains($0) }
        // Only treat short plain words with zero NL signals as regular substring search.
        let isNL = signals >= 2 || (signals == 1 && (plan.dateLabel != nil || plan.wantsBreakdown || trimmed.count >= 4 || amountQuestionTriggers.contains { trimmed.lowercased().contains($0) }))
        plan.isNaturalLanguage = isNL
        if isNL {
            if !tokens.isEmpty && plan.keywordGroups.isEmpty {
                for token in tokens {
                    plan.requiredKeywordGroups.append([token])
                }
            } else if !tokens.isEmpty {
                // Keep meaningful extra merchant words alongside the domain match.
                let extras = tokens.filter { $0.count >= 2 && !["eat", "drink", "buy", "spend", "use", "money", "pay"].contains($0) }
                for extra in extras {
                    plan.requiredKeywordGroups.append([extra])
                }
            }
            if plan.kind == nil {
                plan.kind = "expense"
                plan.includeLinkedRefunds = true
                plan.kindLabel = "Expense"
            } else if plan.kindLabel == nil && plan.kind == "expense" {
                plan.kindLabel = "Expense"
            }
        }
        return plan
    }

    static func evaluate(query: String, rows: [LedgerRow], today: String, base: String, hidden: Bool) -> ExpenseQueryResult? {
        let plan = parse(query, today: today)
        guard plan.isNaturalLanguage else { return nil }
        if plan.invalidDate {
            return ExpenseQueryResult(plan: plan, rows: [], totalsByCurrency: [], baseTotal: nil,
                                      missingBaseCount: 0, breakdown: [])
        }

        func feeOnly(_ row: LedgerRow) -> Bool {
            row.kind == "transfer" && plan.kind == "expense"
        }
        func amountCurrency(_ row: LedgerRow) -> String {
            feeOnly(row) ? row.account_currency : row.currency
        }
        let deductRefunds = plan.kind == "expense"
        let matched = rows.filter { row in
            if let start = plan.startDate, row.date < start { return false }
            if let end = plan.endDate, row.date > end { return false }
            if let currency = plan.currency, amountCurrency(row) != currency { return false }
            if let kind = plan.kind {
                if kind == "expense" && plan.includeLinkedRefunds {
                    let isFeeTransfer = row.kind == "transfer" && decimal(row.fee) > 0
                    if row.kind != "expense" && row.kind != "refund" && !isFeeTransfer { return false }
                } else if row.kind != kind {
                    return false
                }
            }

            let searchable = ([row.displayName, row.merchant, feeOnly(row) ? "Fee" : row.category, row.account_name, row.typeName]
                + (hidden ? [] : [row.payment.note, row.payment.name])).joined(separator: " ").lowercased()

            if !plan.excludeKeywords.isEmpty && plan.excludeKeywords.contains(where: { searchable.contains($0) }) {
                return false
            }

            guard plan.requiredKeywordGroups.allSatisfy({ group in
                group.contains { searchable.contains($0.lowercased()) }
            }) else { return false }

            let hasCategoryFilter = !plan.categories.isEmpty
            let hasKeywordFilter = !plan.keywordGroups.isEmpty
            if hasCategoryFilter || hasKeywordFilter {
                let categoryHit = hasCategoryFilter && plan.categories.contains(row.category)
                let keywordHit = hasKeywordFilter && plan.keywordGroups.allSatisfy { group in
                    group.contains { searchable.contains($0.lowercased()) }
                }
                if hasCategoryFilter && hasKeywordFilter {
                    if !categoryHit && !keywordHit { return false }
                } else if hasCategoryFilter {
                    if !categoryHit { return false }
                } else if !keywordHit {
                    return false
                }
            }
            return true
        }

        // Exact Decimal aggregation grouped strictly by currency.
        var grossByCode: [String: Decimal] = [:]
        var refundByCode: [String: Decimal] = [:]
        var countByCode: [String: Int] = [:]
        var merchantMap: [String: (merchant: String, currency: String, total: Decimal, count: Int)] = [:]
        var baseSum: Decimal = 0
        var missingBase = 0

        for row in matched {
            let amount = feeOnly(row) ? decimal(row.fee) : decimal(row.amount)
            let codeForTransfer = amountCurrency(row)
            let refundDeduction = row.kind == "refund" && deductRefunds
            if refundDeduction {
                refundByCode[codeForTransfer, default: 0] += amount
            } else {
                grossByCode[codeForTransfer, default: 0] += amount
            }
            countByCode[codeForTransfer, default: 0] += 1

            let merchantKey = "\(codeForTransfer)|\(row.displayName)"
            let signed = refundDeduction ? -amount : amount
            if var entry = merchantMap[merchantKey] {
                entry.total += signed
                entry.count += 1
                merchantMap[merchantKey] = entry
            } else {
                merchantMap[merchantKey] = (row.displayName, codeForTransfer, signed, 1)
            }

            let rawBase = feeOnly(row) ? row.base_fee : row.base_amount
            if let rawBase {
                let b = decimal(rawBase)
                baseSum += (refundDeduction ? -b : b)
            } else {
                missingBase += 1
            }
        }

        let allCodes = Set(grossByCode.keys).union(refundByCode.keys).sorted()
        let totals = allCodes.map { code -> ExpenseCurrencyTotal in
            let gross = grossByCode[code] ?? 0
            let refund = refundByCode[code] ?? 0
            return ExpenseCurrencyTotal(
                currency: code,
                grossExpense: gross,
                refund: refund,
                netTotal: gross - refund,
                count: countByCode[code] ?? 0
            )
        }

        let breakdown = merchantMap.values
            .map { ExpenseMerchantBreakdown(merchant: $0.merchant, currency: $0.currency, total: $0.total, count: $0.count) }
            .sorted { a, b in
                if a.total != b.total { return a.total > b.total }
                return a.count > b.count
            }

        let showBase = totals.count > 1 && missingBase == 0 && !matched.isEmpty
        return ExpenseQueryResult(
            plan: plan,
            rows: matched,
            totalsByCurrency: totals,
            baseTotal: showBase ? baseSum : nil,
            missingBaseCount: missingBase,
            breakdown: breakdown
        )
    }

    // MARK: - Extractors

    private static func extractKind(from text: inout String) -> (kind: String, includeRefunds: Bool, label: String)? {
        let pairs: [(tokens: [String], kind: String, refunds: Bool, label: String)] = [
            (["refund amount", "refunded", "refund", "returned", "returns"], "refund", false, "Refund"),
            (["income", "earned", "received", "salary", "bonus", "deposited", "got paid"], "income", false, "Income"),
            (["transfer", "transferred", "transfers", "repayment", "repaid"], "transfer", false, "Transfer"),
            (["balance adjustment", "adjustment", "adjust"], "adjustment", false, "Balance Adjustment"),
            (["net spending", "spending", "expenses", "expense", "spent", "spend", "bought", "paid", "cost", "costs"], "expense", true, "Expense")
        ]
        for pair in pairs {
            if let hit = pair.tokens.first(where: { text.contains($0) }) {
                // Salary and bonuses identify a subset of income.
                if hit != "salary" && hit != "bonus" {
                    text = text.replacingOccurrences(of: hit, with: " ")
                }
                return (pair.kind, pair.refunds, pair.label)
            }
        }
        return nil
    }

    private static func extractCurrency(from text: inout String) -> String? {
        let mappings: [(tokens: [String], code: String)] = [
            (["usdt", "tether"], "USDT"),
            (["sgd", "singapore dollar", "sg dollar"], "SGD"),
            (["usd", "us dollar", "dollars", "dollar"], "USD"),
            (["cny", "rmb", "yuan"], "CNY")
        ]
        for item in mappings {
            if let hit = item.tokens.first(where: { text.contains($0) }) {
                text = text.replacingOccurrences(of: hit, with: " ")
                return item.code
            }
        }
        for (code, name) in BookCurrency.entries.dropFirst(4) {
            let token = code.lowercased()
            let loweredName = name.lowercased()
            guard text.contains(token) || text.contains(loweredName) else { continue }
            if let range = text.range(of: loweredName) ?? text.range(of: "(?<![a-z])" + token + "(?![a-z])", options: .regularExpression) {
                text.replaceSubrange(range, with: " ")
                return code
            }
        }
        return nil
    }

    private static func extractDateRange(from text: inout String, today: String) -> (start: String, end: String, label: String)? {
        let cal = BookDate.calendar
        guard let todayDate = BookDate.parse(today) else { return nil }
        let currentYear = cal.component(.year, from: todayDate)
        let currentMonth = cal.component(.month, from: todayDate)
        let monthNames = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)"
        let monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        func monthNumber(_ name: String) -> Int {
            ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
                .firstIndex(of: String(name.prefix(3)))! + 1
        }

        // Explicit YYYY-MM-DD
        if let range = matchRegex(&text, pattern: #"(\d{4})[-/]\s*(\d{1,2})[-/]\s*(\d{1,2})"#) {
            guard let y = Int(range[1]), let m = Int(range[2]), let d = Int(range[3]) else { return nil }
            let key = String(format: "%04d-%02d-%02d", y, m, d)
            if BookDate.parse(key) != nil {
                return (key, key, "\(monthShort[m - 1]) \(d), \(y)")
            }
            return nil
        }

        // Explicit "Feb 29, 2024"
        if let range = matchRegex(&text, pattern: monthNames + #"[a-z]*\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})"#) {
            let m = monthNumber(range[1])
            guard let d = Int(range[2]), let y = Int(range[3]) else { return nil }
            let key = String(format: "%04d-%02d-%02d", y, m, d)
            if BookDate.parse(key) != nil {
                return (key, key, "\(monthShort[m - 1]) \(d), \(y)")
            }
            return nil
        }

        // Explicit YYYY-MM
        if let range = matchRegex(&text, pattern: #"(\d{4})[-/](\d{1,2})"#) {
            guard let y = Int(range[1]), let m = Int(range[2]), (1...12).contains(m) else { return nil }
            let prefix = String(format: "%04d-%02d", y, m)
            if let first = BookDate.parse(prefix + "-01"),
               let days = cal.range(of: .day, in: .month, for: first)?.count {
                return (prefix + "-01", String(format: "%@-%02d", prefix, days), "\(monthShort[m - 1]) \(y)")
            }
            return nil
        }

        // Explicit "Feb 2024"
        if let range = matchRegex(&text, pattern: monthNames + #"[a-z]*\s+(\d{4})"#) {
            let m = monthNumber(range[1])
            guard let y = Int(range[2]) else { return nil }
            let prefix = String(format: "%04d-%02d", y, m)
            if let first = BookDate.parse(prefix + "-01"),
               let days = cal.range(of: .day, in: .month, for: first)?.count {
                return (prefix + "-01", String(format: "%@-%02d", prefix, days), "\(monthShort[m - 1]) \(y)")
            }
            return nil
        }

        // Relative "last/past N days"
        if let range = matchRegex(&text, pattern: #"(?:last|past|recent)\s+(\d+)\s+days?"#) {
            guard let n = Int(range[1]), (1...366).contains(n) else { return nil }
            let start = CardPeriod.shiftDay(today, by: -(n - 1))
            return (start, today, "Last \(n) days")
        }

        // "last December" / "this December"
        if let range = matchRegex(&text, pattern: #"(last|this)\s+"# + monthNames + #"[a-z]*"#) {
            let m = monthNumber(range[2])
            let y = range[1] == "last" ? (m >= currentMonth ? currentYear - 1 : currentYear) : currentYear
            let prefix = String(format: "%04d-%02d", y, m)
            if let first = BookDate.parse(prefix + "-01"),
               let days = cal.range(of: .day, in: .month, for: first)?.count {
                return (prefix + "-01", String(format: "%@-%02d", prefix, days), "\(monthShort[m - 1]) \(y)")
            }
            return nil
        }

        // Explicit "Feb 29" (no year)
        if let range = matchRegex(&text, pattern: monthNames + #"[a-z]*\s+(\d{1,2})(?:st|nd|rd|th)?\b"#) {
            let m = monthNumber(range[1])
            guard let d = Int(range[2]), (1...31).contains(d) else { return nil }
            let y = m > currentMonth ? currentYear - 1 : currentYear
            let key = String(format: "%04d-%02d-%02d", y, m, d)
            if BookDate.parse(key) != nil {
                return (key, key, "\(monthShort[m - 1]) \(d)")
            }
            return nil
        }

        // Explicit "month 12"
        if let range = matchRegex(&text, pattern: #"\bmonth\s+(\d{1,2})\b"#) {
            guard let m = Int(range[1]), (1...12).contains(m) else { return nil }
            let y = m > currentMonth ? currentYear - 1 : currentYear
            let prefix = String(format: "%04d-%02d", y, m)
            if let first = BookDate.parse(prefix + "-01"),
               let days = cal.range(of: .day, in: .month, for: first)?.count {
                let label = y == currentYear ? "\(monthShort[m - 1])" : "\(monthShort[m - 1]) \(y)"
                return (prefix + "-01", String(format: "%@-%02d", prefix, days), label)
            }
            return nil
        }

        let fixedPhrases: [(tokens: [String], resolve: () -> (String, String, String))] = [
            (["last 30 days", "past 30 days", "recent 30 days"], {
                (CardPeriod.shiftDay(today, by: -29), today, "Last 30 days")
            }),
            (["last 3 months", "past 3 months", "last 90 days"], {
                (CardPeriod.shiftDay(today, by: -89), today, "Last 3 months")
            }),
            (["last 6 months", "past 6 months", "last 180 days", "last half year"], {
                (CardPeriod.shiftDay(today, by: -179), today, "Last 6 months")
            }),
            (["last 7 days", "past 7 days", "recent 7 days", "last one week"], {
                (CardPeriod.shiftDay(today, by: -6), today, "Last 7 days")
            }),
            (["last month", "past month"], {
                let prev = BookDate.shifted(String(today.prefix(7)), -1)
                let days = BookDate.parse(prev + "-01").flatMap { cal.range(of: .day, in: .month, for: $0)?.count } ?? 30
                let m = Int(prev.suffix(2)) ?? 1
                return (prev + "-01", String(format: "%@-%02d", prev, days), "Last month (\(monthShort[m - 1]))")
            }),
            (["this month"], {
                let cur = String(today.prefix(7))
                return (cur + "-01", today, "This month")
            }),
            (["last week", "previous week"], {
                let weekday = (cal.component(.weekday, from: todayDate) + 5) % 7 // Monday = 0
                let thisMonday = cal.date(byAdding: .day, value: -weekday, to: todayDate) ?? todayDate
                let lastMonday = cal.date(byAdding: .day, value: -7, to: thisMonday) ?? todayDate
                let lastSunday = cal.date(byAdding: .day, value: -1, to: thisMonday) ?? todayDate
                return (BookDate.key(lastMonday), BookDate.key(lastSunday), "Last week")
            }),
            (["this week"], {
                let weekday = (cal.component(.weekday, from: todayDate) + 5) % 7
                let monday = cal.date(byAdding: .day, value: -weekday, to: todayDate) ?? todayDate
                return (BookDate.key(monday), today, "This week")
            }),
            (["day before yesterday"], {
                let d = CardPeriod.shiftDay(today, by: -2)
                return (d, d, "Day before yesterday")
            }),
            (["yesterday"], {
                let d = CardPeriod.shiftDay(today, by: -1)
                return (d, d, "Yesterday")
            }),
            (["today"], {
                (today, today, "Today")
            }),
            (["last year"], {
                let y = currentYear - 1
                return ("\(y)-01-01", "\(y)-12-31", "\(y)")
            }),
            (["this year"], {
                ("\(currentYear)-01-01", today, "\(currentYear)")
            }),
            (["recent", "recently"], {
                (CardPeriod.shiftDay(today, by: -13), today, "Last 14 days")
            })
        ]

        for entry in fixedPhrases {
            if let hit = entry.tokens.first(where: { text.contains($0) }) {
                text = text.replacingOccurrences(of: hit, with: " ")
                return entry.resolve()
            }
        }
        return nil
    }

    private static func matchRegex(_ text: inout String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let groups = (0..<match.numberOfRanges).map { i -> String in
            let r = match.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
        text = ns.replacingCharacters(in: match.range, with: " ")
        return groups
    }
}
