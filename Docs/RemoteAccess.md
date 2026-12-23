# Remote Access and its threat model

Remote Access is an optional, built-in web page for checking and controlling transfers from a
browser. It is **off by default**.

## Defaults and modes

| Setting | Default | Notes |
| --- | --- | --- |
| Enabled | off | Settings › Remote Access |
| Listen address | 127.0.0.1 only | the same Mac (or an SSH tunnel you set up yourself) |
| LAN access | off | requires TLS; a self-signed certificate is generated and its SHA-256 fingerprint shown so you can verify it in the browser |
| Allowed networks | private and link-local ranges | optional CIDR allowlist; overly broad ranges (e.g. `0.0.0.0/0`) are rejected; carrier-grade NAT space is never implied |
| Port | 47821 | 1024–65535 |
| Session lifetime | 8 hours | 5 minutes – 7 days |

There is **no WAN mode**. Torrentia never maps the remote's port with UPnP or NAT-PMP and never
suggests port forwarding for it. While the server runs, the main window's status bar shows a
persistent indicator.

## Authentication

* **Password**: generated (or set, minimum 12 characters). Only a PBKDF2-SHA256 verifier
  (310,000 iterations, random salt) is stored, in the Keychain. Comparison is constant-time.
* **Pairing code**: a short one-time code shown in Settings, valid 5 minutes, at most 10
  attempts, for signing in a phone without typing the password.
* Successful sign-in creates a session: an `HttpOnly; SameSite=Strict` cookie (plus `Secure`
  over TLS) and a separate CSRF token. At most 32 sessions; "Sign Out Everywhere" (Settings ›
  Remote Access) revokes all of them, and signing out in the browser revokes that one.
* Credentials are never accepted in URLs — a request with `password`, `token`, `code`, … in the
  query string is rejected and audited.

## Request validation

Every request passes, in order:

1. connection limits (32 concurrent), request size limits, a 10-second read timeout;
2. client IP policy (loopback always; LAN only when enabled and inside the allowlist);
3. `Host` header must be an expected name for this server (blocks DNS rebinding);
4. API requests must carry `X-Torrentia-Request: 1` (a cross-site form or image cannot);
   `Sec-Fetch-Site` other than `same-origin`/`none` is refused;
5. state-changing requests need a matching `Origin` (or `Referer`) **and** the CSRF token;
6. login throttling: per address, exponential lockout (1 min doubling to 1 hour) after repeated
   failures; a global limit slows distributed guessing;
7. deleting data needs `"deleteData": true` **and** `"confirm": "delete"`.

Responses use a strict Content-Security-Policy, `X-Frame-Options: DENY`, `nosniff`,
`no-referrer`, and `Cache-Control: no-store` for API data. Remote clients see file names and
tracker hosts only — never local folder paths or tracker URLs (which can contain passkeys).
Adding by URL accepts `https://` only.

## Audit log

Sign-ins, failures, pairing, rejected requests (host, origin, CSRF, IP, missing header,
credentials in URL), throttling, commands and server start/stop are recorded with time, client
address and outcome, viewable in Settings › Remote Access.

## Threats considered

| Threat | Mitigation |
| --- | --- |
| Another site in the user's browser drives the API (CSRF) | custom header + Origin check + CSRF token + SameSite cookie |
| DNS rebinding to 127.0.0.1 | Host header allowlist |
| Password guessing on the LAN | PBKDF2 verifier, throttling with exponential lockout, pairing-code attempt limit |
| Sniffing on the LAN | LAN mode requires TLS |
| Exposure to the Internet | loopback default, no port mapping, allowlist rejects public/broad ranges |
| Session theft via script injection | no user content rendered as HTML; CSP forbids inline script; HttpOnly cookie |
| Clickjacking | frame-ancestors 'none', X-Frame-Options |
| Information leakage | paths and tracker URLs stripped from API responses; redacted audit/detail text |
| Resource exhaustion | connection cap, body limits, timeouts, id-count limits |

## Not covered

A malicious local process running as the same user can already read the user's files and talk
to 127.0.0.1; Remote Access does not try to defend against it. Self-signed certificates must be
verified by fingerprint the first time.

## Tests

`Tests/TorrentiaTests/Remote` (unit, 114 tests) covers parsing, host/origin policy, CSRF,
throttling, credentials, pairing and the web assets. `RemoteEngineIntegrationTests` signs in over
real HTTP against a server backed by a real libtorrent engine and checks 401/403 paths, CSRF,
cross-origin refusal, logout revocation and that a pause command reaches the engine.
