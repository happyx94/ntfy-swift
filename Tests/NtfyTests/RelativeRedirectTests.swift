import Foundation
import XCTest

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@testable import Ntfy

final class RelativeRedirectTests: XCTestCase {
    private func resolved(_ location: String?) -> String? {
        let url = "https://example.com/prefix/api/a/b?x=1"
        let headers = location.map { ["Location": $0] } ?? [:]
        let response = HTTPURLResponse(
            url: URL(string: url)!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: headers)!
        return CredentialStrippingRedirectDelegate.resolvedRedirectURL(response)?.absoluteString
    }

    func testRelativeLocationResolvesAgainstTheRequestURL() {
        XCTAssertEqual(resolved("c"), "https://example.com/prefix/api/a/c")
        XCTAssertEqual(resolved("c?y=2"), "https://example.com/prefix/api/a/c?y=2")
        XCTAssertEqual(resolved("../c"), "https://example.com/prefix/api/c")
        XCTAssertEqual(resolved("?y=2"), "https://example.com/prefix/api/a/b?y=2")
        XCTAssertEqual(resolved("/root"), "https://example.com/root")
        // Scheme relative: another host, so the origin checks still apply to it.
        XCTAssertEqual(resolved("//other.example/c"), "https://other.example/c")
    }

    func testAbsoluteOrMissingLocationIsLeftToTheSystem() {
        XCTAssertNil(resolved("https://other.example/c"))
        XCTAssertNil(resolved("http://example.com/prefix/api/a/c"))
        XCTAssertNil(resolved(""))
        XCTAssertNil(resolved(nil))
    }
}
