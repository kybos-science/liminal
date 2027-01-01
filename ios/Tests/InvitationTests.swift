import Foundation

// Run offline. No real Keychain, network or credentials needed.
@main enum InvitationTests {
    static func main() async throws {
        let host = "shared.example.org"
        let secret = String(repeating: "a1", count: 32)
        let token = String(repeating: "b2", count: 32)
        let good = "https://\(host)/join#\(secret)"
        precondition((try? Invitation(good, configuredHost: "")) == nil)
        let invitation = try Invitation(good)
        precondition(invitation.host == host && invitation.secret == secret)
        precondition((try? Invitation(good, configuredHost: "another.example.org")) == nil)
        for link in [
            "http://\(host)/join#\(secret)", "fieldwalk://join#\(secret)", "liminal://join#\(secret)",
            "https://user@\(host)/join#\(secret)", "https://\(host):88/join#\(secret)",
            "https://\(host)/join?token=\(secret)", "https://127.0.0.1/join#\(secret)",
            "https://localhost/join#\(secret)", "https://\(host)/join#1", good + "1",
            "https://\(host)/join#\(secret.uppercased())", "https://\(host)/join#\(secret)%20"
        ] { precondition((try? Invitation(link)) == nil) }

        func reply(_ request: URLRequest, _ status: Int, _ source: String = "USB") -> HTTPURLResponse {
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["X-Source": source])!
        }
        let membership = try await SharedKybos.redeem(invitation) { req in
            precondition(req.url?.absoluteString == "https://\(host)/redeem" && req.httpMethod == "POST")
            precondition(req.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(req.value(forHTTPHeaderField: "X-Liminal-Guest") == nil)
            let json = try JSONDecoder().decode([String:String].self, from: req.httpBody!)
            precondition(json == ["invite":secret])
            return (try JSONEncoder().encode(["token":token]),reply(req,200))
        }
        precondition(membership.token == token && membership.host == host)
        var calls = 0
        let result = try await SharedKybos.draw(membership, transport: { req in
            calls += 1
            precondition(req.url?.absoluteString == "https://\(host)/draw")
            precondition(req.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
            precondition(req.value(forHTTPHeaderField: "X-Kybos") == "draw" && req.httpBody == nil)
            precondition(req.value(forHTTPHeaderField: "X-Liminal-Guest") == nil)
            if calls == 1 { return (Data(), reply(req,409)) }
            return (Data(repeating: 0, count:8192),reply(req,200))
        }, backoff: { _ in })
        precondition(result.count == 8192 && calls == 2)
        for (code, expected) in [(401,SharedError.revoked),(403,.unavailable),(409,.busy),(429,.limit),(503,.unavailable),(302,.invalid),(200,.invalid)] {
            calls = 0
            do {
                _ = try await SharedKybos.draw(membership, transport: { req in
                    calls += 1
                    return (Data(repeating: 0, count:8192),reply(req,code,"Replay +0"))
                },backoff: { _ in })
                fatalError("Unexpected draw accepted")
            } catch let error as SharedError { precondition(error == expected) }
            precondition(calls == (code == 409 ? 4 : 1))
        }
        let day = try MembershipStore.Guest.current(nil, now: Date(timeIntervalSince1970: 1))
        let same = try MembershipStore.Guest.current(day, now: Date(timeIntervalSince1970: 86399))
        let fresh = try MembershipStore.Guest.current(day, now: Date(timeIntervalSince1970: 86400))
        precondition(day.token == same.token && day.token != fresh.token)
        let guest = Membership(host: host, token: fresh.token)
        precondition(SharedKybos.isToken(guest.token))
        let guestData = try await SharedKybos.draw(guest, guest: true, transport: { req in
            precondition(req.value(forHTTPHeaderField: "X-Liminal-Guest") == "1")
            precondition(req.value(forHTTPHeaderField: "X-Kybos") == "draw")
            precondition(req.value(forHTTPHeaderField: "Authorization") == "Bearer " + guest.token)
            precondition(req.timeoutInterval > 35)
            return (Data(repeating: 7, count: 8192), reply(req, 200))
        })
        precondition(guestData.count == 8192)
        do {
            _ = try await SharedKybos.draw(guest, guest: true, transport: { req in (Data(), reply(req, 429)) })
            fatalError("Free allowance should be exhausted")
        } catch SharedError.freeLimit { precondition(SharedError.freeLimit.rawValue.contains("2 free draws")) }
        print("Guest token rotation, request isolation and daily cap passed.")
        print("Invite validation, pinned origin, redemption, authenticated draws, quotas, revocation and retries passed.")
    }
}
