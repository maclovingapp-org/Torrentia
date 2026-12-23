import Foundation

/// The companion web interface, compiled into the framework.
///
/// Requests are answered from this fixed map keyed by exact path; nothing is ever resolved
/// against the filesystem, so there is no directory to traverse out of.
enum WebAssets {
    struct Asset: Sendable {
        var contentType: String
        var body: Data
    }

    static let routes: [String: Asset] = {
        let html = Asset(contentType: "text/html; charset=utf-8", body: Data(indexHTML.utf8))
        let icon = Asset(contentType: "image/svg+xml", body: Data(iconSVG.utf8))
        return [
            "/": html,
            "/index.html": html,
            "/app.css": Asset(contentType: "text/css; charset=utf-8", body: Data(appCSS.utf8)),
            "/app.js": Asset(contentType: "text/javascript; charset=utf-8", body: Data(appJS.utf8)),
            "/icon.svg": icon,
            "/favicon.ico": icon,
        ]
    }()

    static func asset(for path: String) -> Asset? {
        routes[path]
    }

    static let iconSVG = #"""
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64" role="img" aria-label="Torrentia Remote">
      <defs>
        <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="#3f8f86"/>
          <stop offset="1" stop-color="#2a6a73"/>
        </linearGradient>
      </defs>
      <rect x="2" y="2" width="60" height="60" rx="15" fill="url(#g)"/>
      <path d="M20 19h24" stroke="#f4f1ea" stroke-width="5" stroke-linecap="round"/>
      <path d="M32 19v25" stroke="#f4f1ea" stroke-width="5" stroke-linecap="round"/>
      <path d="M23 36l9 9 9-9" fill="none" stroke="#f4f1ea" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    """#
}
