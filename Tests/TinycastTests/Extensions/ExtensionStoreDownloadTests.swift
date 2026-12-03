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

    @Test func aGitHubTreeThatClimbsOutOfTheCheckoutIsRefusedWhole() async throws {
        let scratch = try ScratchDirectory("github-tree-escape")
        let destination = scratch.url.appending(path: "ws/source", directoryHint: .isDirectory)
        let source = try #require(ExtensionGitHubSource("escape/extension"))
        let error = await #expect(throws: ExtensionStoreError.self) {
            try await TreeStub.client().downloadFolder(source, to: destination)
        }
        #expect(error.map(Self.isRejected) == true)
        for written in ["v1-escaped-1.txt", "ws/v1-escaped-2.txt", "v1-escaped-3.txt"] {
            #expect(!FileManager.default.fileExists(atPath: scratch.url.appending(path: written).path))
        }
        #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "package.json").path))
    }

    @Test func aGitHubTreeInsideTheCheckoutIsWritten() async throws {
        let scratch = try ScratchDirectory("github-tree-clean")
        let destination = scratch.url.appending(path: "source", directoryHint: .isDirectory)
        let source = try #require(ExtensionGitHubSource("clean/extension"))
        try await TreeStub.client().downloadFolder(source, to: destination)
        let file = destination.appending(path: "src/index.js")
        #expect(try Data(contentsOf: file) == TreeStub.body)
        #expect(FileManager.default.fileExists(atPath: destination.appending(path: "package.json").path))
        let link = try FileManager.default.attributesOfItem(atPath: destination.appending(path: "link").path)
        #expect(link[.type] as? FileAttributeType == .typeRegular)
    }

    @Test(arguments: [
        "../x", "../../x", "src/../../../x", "a/..", "./x", "a/./b", "/etc/passwd", "a//b", "a/", "",
        "x\u{0}y"
    ])
    func aTreePathThatIsNotAPlainRelativePathIsRefused(_ path: String) throws {
        let destination = URL(filePath: "/tmp/checkout", directoryHint: .isDirectory)
        let source = try #require(ExtensionGitHubSource("owner/repo"))
        #expect(throws: ExtensionStoreError.self) {
            try ExtensionStoreClient.checkoutTarget(of: path, in: destination, source: source)
        }
    }

    @Test(arguments: [
        "package.json", "assets/icon.png", "src/..x/a.js", "a..b", "%2e%2e/x", "..\\x", "\u{2024}\u{2024}/x"
    ])
    func aPlainRelativeTreePathLandsInsideTheCheckout(_ path: String) throws {
        let destination = URL(filePath: "/tmp/checkout", directoryHint: .isDirectory)
        let source = try #require(ExtensionGitHubSource("owner/repo"))
        let target = try ExtensionStoreClient.checkoutTarget(of: path, in: destination, source: source)
        #expect(target.path == "/tmp/checkout/\(path)")
    }

    private static func isRejected(_ error: ExtensionStoreError) -> Bool {
        if case .rejected = error { return true }
        return false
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

/// Serves one recursive tree per owner, `escape` climbing out of the checkout, and one raw body.
private final class TreeStub: URLProtocol {
    static let body = Data("raw-file".utf8)

    static func client() -> ExtensionStoreClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.protocolClasses = [TreeStub.self]
        return ExtensionStoreClient(session: URLSession(configuration: configuration))
    }

    override static func canInit(with request: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let body: Data
        if url.host() == "api.github.com" {
            let escaping = """
                ,{"path":"../../v1-escaped-1.txt","type":"blob","sha":"2","mode":"100644"},
                {"path":"../v1-escaped-2.txt","type":"blob","sha":"3","mode":"100755"},
                {"path":"src/../../../v1-escaped-3.txt","type":"blob","sha":"4","mode":"100644"}
                """
            let extra = url.path().hasPrefix("/repos/escape/") ? escaping : ""
            body = Data(
                """
                {"truncated":false,"tree":[
                {"path":"package.json","type":"blob","sha":"1","mode":"100644"},
                {"path":"src","type":"tree","sha":"5","mode":"040000"},
                {"path":"src/index.js","type":"blob","sha":"6","mode":"100644"},
                {"path":"link","type":"blob","sha":"7","mode":"120000"}\(extra)]}
                """.utf8)
        } else {
            body = Self.body
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
