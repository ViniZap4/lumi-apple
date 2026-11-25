import Testing
import Foundation
@testable import LumiKit

@Suite("Login lockout — 423 account_locked")
struct AccountLockedTests {
    private func body(_ s: String) -> Data { Data(s.utf8) }

    @Test("423 account_locked decodes retry_after (int, float, header fallback, absent)")
    func decode() {
        #expect(LumiAPIError.fromResponse(status: 423, body: body(#"{"error":"account_locked","retry_after":300}"#))
                == .accountLocked(retryAfter: 300))
        #expect(LumiAPIError.fromResponse(status: 423, body: body(#"{"error":"account_locked","retry_after":61.2}"#))
                == .accountLocked(retryAfter: 62))
        #expect(LumiAPIError.fromResponse(status: 423, body: body(#"{"error":"account_locked"}"#), retryAfterHeader: "120")
                == .accountLocked(retryAfter: 120))
        #expect(LumiAPIError.fromResponse(status: 423, body: body(#"{"error":"account_locked"}"#))
                == .accountLocked(retryAfter: nil))
    }

    @Test("other errors keep their shapes")
    func others() {
        #expect(LumiAPIError.fromResponse(status: 401, body: body(#"{"error":"invalid_credentials"}"#)) == .unauthorized)
        #expect(LumiAPIError.fromResponse(status: 423, body: body(#"{"error":"something_else"}"#))
                == .server(status: 423, code: "something_else", detail: nil))
        #expect(LumiAPIError.fromResponse(status: 500, body: Data()) == .invalidResponse(status: 500))
    }

    @Test("pt-BR copy rounds minutes up")
    func message() {
        #expect(LumiAPIError.accountLockedMessage(retryAfter: 540) == "Conta bloqueada — tente de novo em 9 min")
        #expect(LumiAPIError.accountLockedMessage(retryAfter: 541) == "Conta bloqueada — tente de novo em 10 min")
        #expect(LumiAPIError.accountLockedMessage(retryAfter: 5) == "Conta bloqueada — tente de novo em 1 min")
        #expect(LumiAPIError.accountLockedMessage(retryAfter: nil) == "Conta bloqueada — tente de novo mais tarde.")
    }
}
