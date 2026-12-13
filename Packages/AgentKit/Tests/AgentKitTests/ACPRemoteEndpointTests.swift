import Foundation
import Testing

@testable import AgentKit

@Suite("ACP remote address")
struct ACPRemoteEndpointTests {
    private func url(_ address: String) throws -> String {
        try ACPRemoteEndpoint(address: address).url.absoluteString
    }

    @Test func acceptsSecureAddressesAndNormalizesTheScheme() throws {
        let wss = try url("wss://agents.example.com/v/main/.note62d/acp")
        let https = try url("https://agents.example.com:8443/acp")
        let bare = try url("  agents.example.com/acp \n")
        #expect(wss == "wss://agents.example.com/v/main/.note62d/acp")
        #expect(https == "wss://agents.example.com:8443/acp")
        #expect(bare == "wss://agents.example.com/acp")
    }

    @Test func unencryptedAddressesAreForThisComputerOnly() throws {
        let local = try url("ws://localhost:8080/acp")
        let loopback = try url("http://127.0.0.1:9000/acp")
        let ipv6 = try url("ws://[::1]:9000/acp")
        #expect(local == "ws://localhost:8080/acp")
        #expect(loopback == "ws://127.0.0.1:9000/acp")
        #expect(ipv6 == "ws://[::1]:9000/acp")
        for address in [
            "ws://agents.example.com/acp", "http://192.168.1.5/acp", "ws://127.0.0.1.evil.example/acp",
            "ws://localhost.evil.example/acp", "ws://127.0.0.256/acp", "ws://10.0.0.1/acp",
        ] {
            #expect(throws: ACPRemoteAddressError.insecure, "\(address)") { try ACPRemoteEndpoint(address: address) }
        }
    }

    @Test func refusesWhatDoesNotBelongInAnAddress() {
        #expect(throws: ACPRemoteAddressError.empty) { try ACPRemoteEndpoint(address: "  ") }
        #expect(throws: ACPRemoteAddressError.hasCredentials) {
            try ACPRemoteEndpoint(address: "wss://user:pw@host/acp")
        }
        #expect(throws: ACPRemoteAddressError.hasCredentials) { try ACPRemoteEndpoint(address: "wss://token@host/acp") }
        #expect(throws: ACPRemoteAddressError.hasQuery) { try ACPRemoteEndpoint(address: "wss://host/acp?token=abc") }
        #expect(throws: ACPRemoteAddressError.hasQuery) { try ACPRemoteEndpoint(address: "wss://host/acp?") }
        #expect(throws: ACPRemoteAddressError.hasFragment) { try ACPRemoteEndpoint(address: "wss://host/acp#x") }
        #expect(throws: ACPRemoteAddressError.unsupportedScheme("ftp")) {
            try ACPRemoteEndpoint(address: "ftp://host/acp")
        }
        #expect(throws: ACPRemoteAddressError.malformed) { try ACPRemoteEndpoint(address: "wss://host name/acp") }
        #expect(throws: ACPRemoteAddressError.malformed) { try ACPRemoteEndpoint(address: "wss://host/a\nb") }
        #expect(throws: ACPRemoteAddressError.missingHost) { try ACPRemoteEndpoint(address: "wss:///acp") }
        let long = "wss://host/" + String(repeating: "a", count: 3_000)
        #expect(throws: ACPRemoteAddressError.malformed) { try ACPRemoteEndpoint(address: long) }
    }

    @Test func aPercentSignInTheHostIsRefused() {
        for address in ["wss://exa%6dple.com/acp", "wss://evil.com%2f@good.com/acp", "wss://[fe80::1%25en0]/acp"] {
            #expect(throws: ACPRemoteAddressError.self, "\(address)") { try ACPRemoteEndpoint(address: address) }
        }
    }

    @Test func theOriginIsTheSchemeTheHostAndThePort() throws {
        let plain = try ACPRemoteEndpoint(address: "wss://Agents.Example.com/a/b")
        let port = try ACPRemoteEndpoint(address: "wss://agents.example.com:8443/x")
        let local = try ACPRemoteEndpoint(address: "ws://localhost/x")
        #expect(plain.origin == "wss://agents.example.com:443")
        #expect(port.origin == "wss://agents.example.com:8443")
        #expect(local.origin == "ws://localhost:80")
    }

    @Test func aHostOutsideASCIIIsRefused() {
        for address in ["wss://exämple.com/acp", "wss://пример.рф/acp", "wss://xn--exmple-cua.com/acp\u{200B}"] {
            #expect(throws: ACPRemoteAddressError.self, "\(address)") { try ACPRemoteEndpoint(address: address) }
        }
        #expect(ACPRemoteFailure.rejected(status: 302).isPermanent)
        #expect(!ACPRemoteFailure.rejected(status: 503).isPermanent)
    }

    @Test func validatesTheAgentName() throws {
        let named = try ACPRemoteEndpoint(address: "wss://host/acp", agentID: " claude-code_2 ")
        let blank = try ACPRemoteEndpoint(address: "wss://host/acp", agentID: "  ")
        #expect(named.agentID == "claude-code_2")
        #expect(blank.agentID == nil)
        #expect(throws: ACPRemoteAddressError.invalidAgentID) {
            try ACPRemoteEndpoint(address: "wss://host/acp", agentID: "a b")
        }
        #expect(throws: ACPRemoteAddressError.invalidAgentID) {
            try ACPRemoteEndpoint(address: "wss://host/acp", agentID: "x\r\nHost: evil")
        }
    }

    @Test func theTokenGoesInTheHeaderOnly() throws {
        let endpoint = try ACPRemoteEndpoint(address: "wss://host/acp", agentID: "claude")
        let request = endpoint.request(token: remoteToken)
        #expect(request.headers["Authorization"] == "Bearer \(remoteToken)")
        #expect(request.headers["X-Note62-ACP"] == "1")
        #expect(request.headers["X-Note62-Agent"] == "claude")
        #expect(!request.url.absoluteString.contains(remoteToken))
        #expect(!request.description.contains(remoteToken))
        #expect(!request.debugDescription.contains(remoteToken))
        #expect(!"\(request)".contains(remoteToken) && !String(reflecting: request).contains(remoteToken))
    }

    @Test func aTokenThatCouldInjectAHeaderIsNotValid() {
        #expect(ACPRemoteEndpoint.isValidToken("abc.DEF-123_~+/="))
        #expect(!ACPRemoteEndpoint.isValidToken(""))
        #expect(!ACPRemoteEndpoint.isValidToken("abc def"))
        #expect(!ACPRemoteEndpoint.isValidToken("abc\r\nX-Evil: 1"))
        #expect(!ACPRemoteEndpoint.isValidToken("tok\u{00E9}n"))
        #expect(!ACPRemoteEndpoint.isValidToken(String(repeating: "a", count: 5_000)))
    }
}
