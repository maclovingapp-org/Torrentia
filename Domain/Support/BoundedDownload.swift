import Foundation

/// Downloads into memory with a hard size limit, away from the main actor. `URLSession.data(for:)`
/// keeps whatever the server sends, however much that is.
public enum BoundedDownload {
    @concurrent
    public static func data(for request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw URLError(.dataLengthExceedsMaximum)
        }
        var buffer: [UInt8] = []
        buffer.reserveCapacity(max(0, min(limit, Int(response.expectedContentLength))))
        for try await byte in bytes {
            if buffer.count >= limit {
                bytes.task.cancel()
                throw URLError(.dataLengthExceedsMaximum)
            }
            buffer.append(byte)
        }
        return (Data(buffer), response)
    }
}
