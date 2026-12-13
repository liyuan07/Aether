import Foundation

/// Application assembly supplies credentials on demand; features never read each other's storage.
public struct AIServiceConfiguration {
    public var endpoint: String
    public var model: String
    public var key: String
    public init(endpoint: String, model: String, key: String) { self.endpoint = endpoint; self.model = model; self.key = key }
}
@MainActor public enum AIServiceProvider {
    public static var configuration: (() throws -> AIServiceConfiguration)?
}

/// Shared URLSession redirect blocker for AI API calls; never follows redirects to prevent credential leakage.
public final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() { super.init() }
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest,
                           completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
