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
        for (code, expected) in [(409, SharedError.busy), (429, .busy), (410, .inactive), (403, .unavailable)] {
            do {
                _ = try await SharedKybos.redeem(invitation) { req in (Data(), reply(req,code)) }
                fatalError("Unexpected redemption")
            } catch let error as SharedError { precondition(error == expected) }
        }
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
        for (code, expected) in [(401,SharedError.revoked),(403,.unavailable),(409,.busy),(429,.busy),(503,.unavailable),(302,.invalid),(200,.invalid)] {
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
        for isGuest in [true,false] {
            for code in [409,429] {
                do {
                    _ = try await SharedKybos.draw(isGuest ? guest : membership, guest: isGuest, transport: { req in
                        (Data(), HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: ["Retry-After":"10"])!)
                    }, backoff: { _ in fatalError("Should respect the server wait") })
                    fatalError("Expected temporary rejection")
                } catch { precondition(error.localizedDescription.contains("10 seconds")) }
            }
            do {
                _ = try await SharedKybos.draw(isGuest ? guest : membership, guest: isGuest, transport: { req in
                    (Data(), HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["X-Liminal-Quota":"1"])!)
                })
                fatalError("Expected quota exhaustion")
            } catch let error as SharedError { precondition(error == (isGuest ? .freeLimit : .limit)) }
        }
        print("Guest token rotation, request isolation and daily cap passed.")
        print("Invite validation, pinned origin, redemption, authenticated draws, quotas, revocation and retries passed.")
    }
}
