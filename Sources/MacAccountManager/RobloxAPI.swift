import Foundation

enum RobloxError: LocalizedError {
    case invalidSession
    case noTicket(String)
    case http(Int, String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .invalidSession: return "Account session expired. Re-add the account."
        case .noTicket(let detail): return "Roblox didn't give a launch ticket. \(detail)"
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(200))"
        case .message(let m): return m
        }
    }
}

struct RobloxServer: Identifiable, Decodable, Hashable {
    let id: String
    let playing: Int?
    let maxPlayers: Int
    let ping: Int?
}

enum RobloxAPI {
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    private static func request(_ url: String, method: String = "GET", cookie: String? = nil,
                                csrf: String? = nil, json: Any? = nil,
                                headers: [String: String] = [:]) throws -> URLRequest {
        guard let u = URL(string: url) else { throw RobloxError.message("Invalid link or ID: \(url)") }
        var r = URLRequest(url: u)
        r.httpMethod = method
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("https://www.roblox.com/", forHTTPHeaderField: "Referer")
        r.setValue("https://www.roblox.com", forHTTPHeaderField: "Origin")
        if let cookie { r.setValue(".ROBLOSECURITY=\(cookie)", forHTTPHeaderField: "Cookie") }
        if let csrf { r.setValue(csrf, forHTTPHeaderField: "X-CSRF-TOKEN") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: json)
        } else if method != "GET" {
            // Roblox's APIs answer 415 Unsupported Media Type to a POST with no content type
            // (URLSession sends none for an empty body), so send an empty JSON object like the website does.
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data("{}".utf8)
        }
        return r
    }

    /// Posted when Roblox replaces an account's cookie. userInfo: "old", "new".
    static let cookieRotated = Notification.Name("RobloxCookieRotated")

    /// The replacement login cookie in a response, if Roblox sent a different one than `sent`.
    static func rotatedCookie(in http: HTTPURLResponse, sent: String) -> String? {
        guard let url = http.url, let headers = http.allHeaderFields as? [String: String],
              let fresh = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
                  .first(where: { $0.name == ".ROBLOSECURITY" })?.value,
              !fresh.isEmpty, fresh != sent else { return nil }
        return fresh
    }

    private static func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await session.data(for: r)
        guard let http = resp as? HTTPURLResponse else { throw RobloxError.message("No HTTP response") }
        if let sent = r.value(forHTTPHeaderField: "Cookie"),
           case let old = String(sent.dropFirst(".ROBLOSECURITY=".count)), let fresh = rotatedCookie(in: http, sent: old) {
            await MainActor.run {
                NotificationCenter.default.post(name: cookieRotated, object: nil, userInfo: ["old": old, "new": fresh])
            }
        }
        return (data, http)
    }

    private static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    // MARK: Auth

    /// `cookie` in the result is the one to keep: Roblox may have replaced the one passed in.
    static func authenticatedUser(cookie: String) async throws -> (id: Int64, name: String, displayName: String, cookie: String) {
        let (data, http) = try await send(try request("https://users.roblox.com/v1/users/authenticated", cookie: cookie))
        if http.statusCode == 401 { throw RobloxError.invalidSession }
        guard http.statusCode == 200 else { throw RobloxError.http(http.statusCode, String(decoding: data, as: UTF8.self)) }
        let j = json(data)
        guard let id = (j["id"] as? NSNumber)?.int64Value, let name = j["name"] as? String else {
            throw RobloxError.invalidSession
        }
        return (id, name, j["displayName"] as? String ?? name, rotatedCookie(in: http, sent: cookie) ?? cookie)
    }

    /// Headers Roblox's own launcher sends when asking for a launch ticket.
    private static let ticketHeaders = [
        "RBXAuthenticationNegotiation": "1",
        "Referer": "https://www.roblox.com/games/1818/Classic-Crossroads",
        "Accept": "application/json",
    ]

    /// Roblox returns a CSRF token in a 403 response to a POST that doesn't have one yet.
    static func csrfToken(cookie: String) async throws -> String {
        let (data, http) = try await send(try request("https://auth.roblox.com/v1/authentication-ticket/", method: "POST",
                                                      cookie: cookie, headers: ticketHeaders))
        if http.statusCode == 401 { throw RobloxError.invalidSession }
        if http.statusCode == 429 { throw RobloxError.message("Roblox is rate-limiting requests. Wait a minute or raise the delay between accounts.") }
        guard http.statusCode == 403 else { throw RobloxError.http(http.statusCode, String(decoding: data, as: UTF8.self)) }
        guard let token = http.value(forHTTPHeaderField: "x-csrf-token"), !token.isEmpty else {
            throw RobloxError.invalidSession
        }
        return token
    }

    static func authTicket(cookie: String) async throws -> String {
        var csrf = try await csrfToken(cookie: cookie)
        var detail = ""
        for _ in 0..<2 {
            let (data, http) = try await send(try request("https://auth.roblox.com/v1/authentication-ticket/", method: "POST",
                                                          cookie: cookie, csrf: csrf, headers: ticketHeaders))
            if let ticket = http.value(forHTTPHeaderField: "rbx-authentication-ticket"), !ticket.isEmpty {
                return ticket
            }
            if http.statusCode == 401 { throw RobloxError.invalidSession }
            // Roblox can rotate the CSRF token between requests; retry once with the new one.
            if http.statusCode == 403, let fresh = http.value(forHTTPHeaderField: "x-csrf-token"), !fresh.isEmpty, fresh != csrf {
                csrf = fresh
                continue
            }
            let body = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\n", with: " ")
            detail = "(HTTP \(http.statusCode)\(body.isEmpty ? "" : ": " + String(body.prefix(240))))"
            break
        }
        throw RobloxError.noTicket(detail.isEmpty ? "(Roblox kept rejecting the security token.)" : detail)
    }

    // MARK: Private servers

    /// Turns a private-server link code into the access code the client needs.
    static func accessCode(placeId: Int64, linkCode: String, cookie: String) async throws -> String {
        let (data, http) = try await send(try request("https://www.roblox.com/games/\(placeId)?privateServerLinkCode=\(linkCode.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? linkCode)", cookie: cookie))
        guard http.statusCode == 200 else { throw RobloxError.http(http.statusCode, "Could not open private server page") }
        let html = String(decoding: data, as: UTF8.self)
        let pattern = #"Roblox\.GameLauncher\.joinPrivateGame\(\d+\,\s*'(\w+-\w+-\w+-\w+-\w+)'"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let r = Range(m.range(at: 1), in: html) else {
            throw RobloxError.message("Could not find the private server access code. Is the link valid and does this account have access?")
        }
        return String(html[r])
    }

    /// Resolves new-style share links (roblox.com/share?code=...&type=Server).
    static func resolveShareLink(code: String, cookie: String) async throws -> (placeId: Int64, linkCode: String) {
        let csrf = try await csrfToken(cookie: cookie)
        let (data, http) = try await send(try request("https://apis.roblox.com/sharelinks/v1/resolve-link", method: "POST",
                                                  cookie: cookie, csrf: csrf,
                                                  json: ["linkId": code, "linkType": "Server"]))
        guard http.statusCode == 200 else { throw RobloxError.http(http.statusCode, String(decoding: data, as: UTF8.self)) }
        guard let invite = json(data)["privateServerInviteData"] as? [String: Any],
              let placeId = (invite["placeId"] as? NSNumber)?.int64Value,
              let link = invite["linkCode"] as? String else {
            throw RobloxError.message("Share link is invalid or expired.")
        }
        return (placeId, link)
    }

    // MARK: Lookups

    static func userId(forUsername name: String) async throws -> Int64 {
        let (data, http) = try await send(try request("https://users.roblox.com/v1/usernames/users", method: "POST",
                                                  json: ["usernames": [name], "excludeBannedUsers": false]))
        if http.statusCode == 429 { throw RobloxError.message("Roblox is rate-limiting requests. Wait a minute and try again.") }
        guard http.statusCode == 200 else { throw RobloxError.http(http.statusCode, String(decoding: data, as: UTF8.self)) }
        guard let first = (json(data)["data"] as? [[String: Any]])?.first,
              let id = (first["id"] as? NSNumber)?.int64Value else {
            throw RobloxError.message("User \"\(name)\" not found.")
        }
        return id
    }

    static func publicServers(placeId: Int64, cursor: String?) async throws -> ([RobloxServer], String?) {
        var url = "https://games.roblox.com/v1/games/\(placeId)/servers/Public?limit=100&sortOrder=Desc"
        if let cursor { url += "&cursor=\(cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cursor)" }
        let (data, http) = try await send(try request(url))
        guard http.statusCode == 200 else { throw RobloxError.http(http.statusCode, String(decoding: data, as: UTF8.self)) }
        struct Page: Decodable { let data: [RobloxServer]; let nextPageCursor: String? }
        let page = try JSONDecoder().decode(Page.self, from: data)
        return (page.data, page.nextPageCursor)
    }

    /// Game name + icon for the label above the Place ID box.
    static func placeInfo(placeId: Int64) async -> (name: String, icon: URL?)? {
        guard let (u, _) = try? await send(try request("https://apis.roblox.com/universes/v1/places/\(placeId)/universe")),
              let universe = (json(u)["universeId"] as? NSNumber)?.int64Value,
              let (g, _) = try? await send(try request("https://games.roblox.com/v1/games?universeIds=\(universe)")),
              let name = (json(g)["data"] as? [[String: Any]])?.first?["name"] as? String else { return nil }
        var icon: URL?
        if let (i, _) = try? await send(try request("https://thumbnails.roblox.com/v1/places/gameicons?placeIds=\(placeId)&size=50x50&format=Png")),
           let s = (json(i)["data"] as? [[String: Any]])?.first?["imageUrl"] as? String {
            icon = URL(string: s)
        }
        return (name, icon)
    }

    static func headshots(userIds: [Int64]) async -> [Int64: URL] {
        guard !userIds.isEmpty else { return [:] }
        var result: [Int64: URL] = [:]
        for chunk in stride(from: 0, to: userIds.count, by: 100).map({ Array(userIds[$0..<min($0 + 100, userIds.count)]) }) {
            let ids = chunk.map(String.init).joined(separator: ",")
            guard let (data, _) = try? await send(try request("https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=\(ids)&size=48x48&format=Png")),
                  let items = json(data)["data"] as? [[String: Any]] else { continue }
            for item in items {
                if let id = (item["targetId"] as? NSNumber)?.int64Value,
                   let s = item["imageUrl"] as? String, let u = URL(string: s) {
                    result[id] = u
                }
            }
        }
        return result
    }
}
