import Foundation

protocol StoreAPI: Sendable {
    /// POSTs `body` to `<base>/<route>`. Returns the HTTP status and the response body (status 0 = network error).
    func post(_ route: String, body: [String: Any], ctx: StoreContext) async -> (status: Int, data: Data)
}

struct URLSessionStoreAPI: StoreAPI {
    let session = URLSession(configuration: .ephemeral)

    func post(_ route: String, body: [String: Any], ctx: StoreContext) async -> (status: Int, data: Data) {
        var payload = body
        payload["appKey"] = ctx.appKey
        payload["appUserId"] = ctx.userId
        payload["environment"] = ctx.debug ? "debug" : "release"
        if let account = ctx.account { payload["accountId"] = account }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return (0, Data()) }
        var req = URLRequest(url: ctx.baseURL.appendingPathComponent(route), timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = data
        do {
            let (d, resp) = try await session.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
        } catch {
            return (0, Data())
        }
    }
}
