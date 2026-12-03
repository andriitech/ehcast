import Foundation
import Testing

@testable import Tinycast

struct ExtensionStoreDownloadTests {
    /// Download URLs the store API answered with on 2026-12-03.
    private static let storeDownloads = [
        "https://extensions.raycast-releases.com/1kbd1bd995t6k2fsq1tjg2ro3uda?verify=1796260702-bFDG7ISCloAdAWSlVFoa5eBDUkv6jE5fiaheR_BXR_g",
        "https://extensions.raycast-releases.com/f9nirtxxr7otx7azuxruvin7ptn0?verify=1796245381-QhRj7bssArOZsK_Y-i9WmEehnGuH2yGvnco414odVAQ",
        "HTTPS://EXTENSIONS.RAYCAST-RELEASES.COM/f9nirtxxr7otx7azuxruvin7ptn0",
        "https://extensions.raycast-releases.com:443/f9nirtxxr7otx7azuxruvin7ptn0"
    ]

    @Test(arguments: storeDownloads)
    func theStoresOwnDownloadsAreAccepted(_ raw: String) throws {
        #expect(ExtensionStoreResponse.isStoreDownload(try #require(URL(string: raw))))
    }

    @Test(arguments: [
        "http://extensions.raycast-releases.com/f9nirtxxr7otx7azuxruvin7ptn0",
        "file:///tmp/extension.zip",
        "ftp://extensions.raycast-releases.com/extension.zip",
        "https://evil.tld/extension.zip",
        "https://raycast.com@evil.tld/extension.zip",
        "https://extensions.raycast-releases.com@evil.tld/extension.zip",
        "https://user:password@extensions.raycast-releases.com/extension.zip",
        "https://extensions.raycast-releases.com.evil.tld/extension.zip",
        "https://evil.tld/extensions.raycast-releases.com/extension.zip",
        "https://raycast-releases.com/extension.zip",
        "https://extensions.raycast-releases.com:8443/extension.zip",
        "//extensions.raycast-releases.com/extension.zip"
    ])
    func anyOtherDownloadIsRejected(_ raw: String) throws {
        #expect(!ExtensionStoreResponse.isStoreDownload(try #require(URL(string: raw))))
    }

    @Test func aStoreEntryParsesToADownloadTheClientAccepts() throws {
        let entry = """
            {"id": "6f5c9d0e", "name": "github", "title": "GitHub", "status": "active",
             "author": {"name": "Raycast", "handle": "raycast"},
             "commit_sha": "00ddc630b0c8ba7e3136fff1ad5b200796a6ef65",
             "download_url": "\(Self.storeDownloads[0])"}
            """
        let listing = try #require(try ExtensionStoreResponse.parseEntry(Data(entry.utf8)))
        #expect(ExtensionStoreResponse.isStoreDownload(listing.downloadURL))
    }

    @Test(arguments: [
        "http://extensions.raycast-releases.com/extension.zip",
        "file:///tmp/extension.zip",
        "https://raycast.com@stub.test/extension.zip"
    ])
    func downloadingFromOffTheStoreThrowsBeforeAnyRequest(_ raw: String) async throws {
        let url = try #require(URL(string: raw))
        let error = await #expect(throws: ExtensionStoreError.self) {
            try await StoreStub.client().download(url)
        }
        #expect(error.map(Self.isUntrusted) == true)
    }

    @Test func aDownloadOnTheStoreArrives() async throws {
        let url = try #require(URL(string: "https://extensions.raycast-releases.com/ok"))
        #expect(try await StoreStub.client().download(url) == StoreStub.payload)
    }

    @Test func aRedirectWithinTheStoreIsFollowed() async throws {
        let url = try #require(URL(string: "https://extensions.raycast-releases.com/hop-within"))
        #expect(try await StoreStub.client().download(url) == StoreStub.payload)
    }

    @Test func aRedirectOffTheStoreIsRefused() async throws {
        let url = try #require(URL(string: "https://extensions.raycast-releases.com/hop-away"))
        let error = await #expect(throws: ExtensionStoreError.self) {
            try await StoreStub.client().download(url)
        }
        #expect(error.map(Self.isUntrusted) == true)
    }

    private static func isUntrusted(_ error: ExtensionStoreError) -> Bool {
        if case .untrustedDownload = error { return true }
        return false
    }
}

/// Answers on this suite's own session: the store's paths, and `stub.test` for anywhere else.
private final class StoreStub: URLProtocol {
    static let payload = Data("PK-store".utf8)
    static let elsewhere = Data("PK-elsewhere".utf8)

    static func client() -> ExtensionStoreClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [StoreStub.self]
        return ExtensionStoreClient(session: URLSession(configuration: configuration))
    }

    override static func canInit(with request: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path() {
        case "/hop-within":
            redirect(from: url, to: "https://extensions.raycast-releases.com/ok")
        case "/hop-away":
            redirect(from: url, to: "https://stub.test/extension.zip")
        default:
            let body = url.host() == "extensions.raycast-releases.com" ? Self.payload : Self.elsewhere
            guard
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private func redirect(from url: URL, to target: String) {
        guard let next = URL(string: target),
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target])
        else { return }
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: next), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
