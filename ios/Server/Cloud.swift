import Foundation

enum CloudFailure: LocalizedError {
    case expired, invalidResponse, http(Int,String)
    var errorDescription: String? {
        switch self {
        case .expired: return "The cloud login has expired. Pending records were kept; please log in again."
        case .invalidResponse: return "The data returned by the server is unrecognized; please check the Shizhang domain and service version."
        case .http(_,let message): return message
        }
    }
}

private final class RefuseRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

// Each HTTPS sign-in has its own short-lived, in-memory session. Neither the
// user's password nor the one-time code is saved or sent to redirect targets.
@MainActor final class BookClient {
    let domain: String
    private let session: URLSession
    private var cookie: String?
    private static let cookieName = "__Host-shizhang"

    init(domain input: String) throws {
        let domain = input.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let pattern = #"^(?=.{3,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#
        guard domain.range(of:pattern,options:.regularExpression) != nil else {
            throw BookError("Enter only your own server domain, e.g. book.example.com.")
        }
        self.domain = domain
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 35
        session = URLSession(configuration:config,delegate:RefuseRedirect(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }

    private func post(_ action:String, _ body:[String:Any]) async throws -> Data {
        guard let url = URL(string:"https://" + domain + "/api/" + action) else { throw CloudFailure.invalidResponse }
        var request = URLRequest(url:url)
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("https://" + domain,forHTTPHeaderField:"Origin")
        request.setValue("1",forHTTPHeaderField:"X-Shizhang")
        if let cookie { request.setValue(Self.cookieName + "=" + cookie,forHTTPHeaderField:"Cookie") }
        request.httpBody = try JSONSerialization.data(withJSONObject:body,options:[.sortedKeys])
        let (data, meta) = try await session.data(for:request)
        guard let http = meta as? HTTPURLResponse, http.url == url else { throw CloudFailure.invalidResponse }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 && action != "login" { cookie = nil; throw CloudFailure.expired }
            let payload = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
            throw CloudFailure.http(http.statusCode,payload?["error"] as? String ?? "The request did not complete; please check the server settings.")
        }
        if action == "login" {
            guard let header = http.value(forHTTPHeaderField:"Set-Cookie"),
                  let token = HTTPCookie.cookies(withResponseHeaderFields:["Set-Cookie":header],for:url).first(where:{
                      $0.name == Self.cookieName && $0.isSecure && $0.isHTTPOnly && $0.path == "/" && $0.domain == domain
                  }), token.value.range(of:#"^[a-zA-Z0-9_-]{43}$"#,options:.regularExpression) != nil else {
                throw CloudFailure.invalidResponse
            }
            cookie = token.value
        }
        return data
    }

    func signIn(password:String,code:String) async throws {
        _ = try await post("login",["password":password,"code":code])
    }
    func signOut() async {
        _ = try? await post("logout",[:])
        cookie = nil
        session.invalidateAndCancel()
    }
    func state(month:String) async throws -> BookState {
        let value = try await post("state",["month":month,"demo":false])
        guard let state = try? JSONDecoder().decode(BookState.self,from:value),state.remote != nil else {
            throw CloudFailure.invalidResponse
        }
        return state
    }
    func write(_ action:String, fields:[String:Any],revision:String) async throws {
        var values = fields
        values["revision"] = revision
        let result = try await post(action,values)
        guard let json = try? JSONSerialization.jsonObject(with:result) as? [String:Any],
              (action == "base" && json.isEmpty) || action.hasPrefix("delete-") || json["id"] as? Int != nil else { throw CloudFailure.invalidResponse }
    }
}

struct Outgoing: Codable, Identifiable {
    let id:UUID
    let syncID:String
    let value:Data
    let title, amount, currency, date:String
    let accountNames:[Int:String]
    let base:String

    init(item:[String:Any], book:BookState) throws {
        guard item["id"] == nil,let identity = book.sync_id else { throw BookError("Please update the Shizhang server before using offline bookkeeping.") }
        let row = try book.checkedRow(item)
        guard row.kind != "refund" else { throw BookError("Please go online to record a refund.") }
        value = try JSONSerialization.data(withJSONObject:item,options:[.sortedKeys])
        id = UUID(); syncID = identity
        title = row.displayName; amount = row.amount; currency = row.currency; date = row.date
        base = book.base
        let references = book.accounts.filter { $0.id == row.account_id || $0.id == row.to_account_id }
        accountNames = Dictionary(uniqueKeysWithValues:references.map { ($0.id,$0.currency+"|"+$0.name) })
    }
    func payload(current book:BookState) throws -> [String:Any] {
        guard book.sync_id == syncID,book.base == base,accountNames.allSatisfy({id,label in
            book.accounts.contains { $0.id == id && $0.currency+"|"+$0.name == label }
        }) else { throw BookError("The ledger, account, or main currency changed. To avoid recording errors, this record's sync has been paused; please check in Settings.") }
        let item = try JSONSerialization.jsonObject(with:value)
        return ["request_id":id.uuidString.lowercased(),"sync_id":syncID,"item":item]
    }
}

struct BookCache: Codable {
    var domain:String
    var book:BookState
    var queue:[Outgoing]
    var fetchedAt:Date
}

struct CacheFile {
    let url:URL
    init(directory:URL? = nil) {
        let root = directory ?? URL.applicationSupportDirectory
        url = root.appending(path:"PrivateLedger",directoryHint:.isDirectory).appending(path:"state.json")
    }
    var exists: Bool { FileManager.default.fileExists(atPath:url.path) }
    func read() throws -> BookCache {
        try JSONDecoder().decode(BookCache.self,from:Data(contentsOf:url))
    }
    func write(_ cache:BookCache) throws {
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        let data = try JSONEncoder().encode(cache)
        #if os(iOS)
        try data.write(to:url,options:[.atomic,.completeFileProtection])
        #else
        try data.write(to:url,options:.atomic)
        #endif
    }
    func clear() throws { if exists { try FileManager.default.removeItem(at:url) } }
}
