import Foundation
import Security

enum SharedError: String, LocalizedError {
    case badLink = "Paste the complete HTTPS invitation link, including the part after #."
    case wrongHost = "This invitation belongs to another server. Check the link with your host."
    case inactive = "This invitation is invalid, expired or already used. Ask for a new one."
    case missing = "No shared Kybos on this iPhone. Open Invitation in the source menu."
    case revoked = "This iPhone no longer has access. Ask the host for a new invitation."
    case storage = "Couldn’t open this iPhone’s Keychain. Unlock the phone and try again."
    case notSaved = "Access was issued but couldn’t be saved. Ask your host to revoke it and send a new invitation."
    case busy = "Kybos is busy with another draw. Try again shortly."
    case limit = "Draw limit reached. Wait at least 10 seconds before trying again."
    case unavailable = "The shared Kybos is unavailable. Try again later."
    case invalid = "Unexpected response from the shared Kybos. No draw was used."
    case network = "Couldn’t reach the shared Kybos. Check the connection and try again."
    var errorDescription: String? { rawValue }
}

struct Invitation {
    let host: String
    let secret: String

    // Only canonical HTTPS links are accepted. Never reuse an invite authority
    // parsed out of a redirect or an app scheme.
    init(_ link: String, configuredHost: String = SharedKybos.configuredHost) throws {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.components(separatedBy: "/join#")
        guard parts.count == 2, parts[0].hasPrefix("https://"),
              SharedKybos.isToken(parts[1]) else { throw SharedError.badLink }
        let domain = String(parts[0].dropFirst(8))
        guard SharedKybos.isHost(domain) else { throw SharedError.badLink }
        guard configuredHost == domain else { throw SharedError.wrongHost }
        host = domain
        secret = parts[1]
    }
}

struct Membership: Codable {
    let host: String
    let token: String
}

// URLSession would otherwise follow redirects from /redeem or /draw.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum SharedKybos {
    static let configuredHost = (Bundle.main.object(forInfoDictionaryKey: "KybosHost") as? String ?? "").lowercased()

    static func isHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count > 1, let suffix = labels.last,
              suffix.count >= 2, suffix.utf8.allSatisfy({ (97...122).contains($0) }) else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
            && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    static func isToken(_ token: String) -> Bool {
        token.utf8.count == 64 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 35
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func request(_ host: String, invite: String? = nil, token: String? = nil) throws -> URLRequest {
        guard isHost(host), host == configuredHost else { throw SharedError.wrongHost }
        let path = invite == nil ? "draw" : "redeem"
        guard let url = URL(string: "https://\(host)/\(path)") else { throw SharedError.badLink }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpMethod = "POST"
        if let invite, isToken(invite), token == nil {
            request.httpBody = try JSONEncoder().encode(["invite": invite])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let token, isToken(token), invite == nil {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.setValue("draw", forHTTPHeaderField: "X-Kybos")
        } else { throw SharedError.invalid }
        return request
    }

    typealias Transport = (URLRequest) async throws -> (Data, HTTPURLResponse)

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (bytes, result) = try await session.bytes(for: request)
            guard let http = result as? HTTPURLResponse, http.url == request.url else { throw SharedError.invalid }
            defer { bytes.task.cancel() }
            guard http.statusCode == 200 else { return (Data(), http) }
            var body = Data()
            for try await byte in bytes {
                guard body.count < 8192 else { throw SharedError.invalid }
                body.append(byte)
            }
            return (body, http)
        } catch let error as SharedError { throw error }
        catch { throw SharedError.network }
    }

    static func redeem(_ invite: Invitation, transport: Transport = send) async throws -> Membership {
        let (body, http) = try await transport(request(invite.host, invite: invite.secret))
        switch http.statusCode {
        case 200:
            struct Reply: Decodable { let token: String }
            guard let token = try? JSONDecoder().decode(Reply.self, from: body).token, isToken(token) else {
                throw SharedError.invalid
            }
            return Membership(host: invite.host, token: token)
        case 400, 401, 403, 404, 409, 410: throw SharedError.inactive
        case 429: throw SharedError.busy
        default: throw SharedError.unavailable
        }
    }

    // Only retry a rejection before allocation. A transport timeout could mean
    // that a full draw already ran, so leave a fresh attempt to the person.
    static func draw(_ membership: Membership, transport: Transport = send,
                     backoff: (Int) async throws -> Void = { attempt in
                         try await Task.sleep(for: .milliseconds((1 << attempt) * 950 + Int.random(in: 0...350)))
                     }) async throws -> Data {
        let message = try request(membership.host, token: membership.token)
        for attempt in 0...3 {
            try Task.checkCancellation()
            let (body, http) = try await transport(message)
            switch http.statusCode {
            case 200:
                guard http.value(forHTTPHeaderField: "X-Source") == "USB",
                      body.count == 8192 else { throw SharedError.invalid }
                return body
            case 401, 403: throw SharedError.revoked
            case 409:
                guard attempt < 3 else { throw SharedError.busy }
                try await backoff(attempt)
            case 429: throw SharedError.limit
            case 503: throw SharedError.unavailable
            default: throw SharedError.invalid
            }
        }
        throw SharedError.busy
    }
}

enum MembershipStore {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "science.kybos.liminal.shared",
         kSecAttrAccount as String: "device",
         kSecAttrSynchronizable as String: false]
    }

    static func read() throws -> Membership? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let membership = try? JSONDecoder().decode(Membership.self, from: data),
              SharedKybos.isHost(membership.host), SharedKybos.isToken(membership.token) else { throw SharedError.storage }
        return membership
    }

    static func save(_ membership: Membership) throws {
        let attrs: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(membership)
        ]
        let entry = query.merging(attrs) { _, rhs in rhs }
        var status = SecItemAdd(entry as CFDictionary, nil)
        if status == errSecDuplicateItem { status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary) }
        guard status == errSecSuccess else { throw SharedError.notSaved }
    }

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SharedError.storage }
    }
}
