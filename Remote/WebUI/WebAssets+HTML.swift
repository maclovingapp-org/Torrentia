extension WebAssets {
    /// No inline script or style anywhere: the CSP forbids both, which is the point.
    static let indexHTML = #"""
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      <meta name="color-scheme" content="dark">
      <meta name="referrer" content="no-referrer">
      <meta name="robots" content="noindex, nofollow">
      <title>Torrentia Remote</title>
      <link rel="icon" href="/icon.svg" type="image/svg+xml">
      <link rel="stylesheet" href="/app.css">
      <script src="/app.js" defer></script>
    </head>
    <body>
      <a class="skip-link" href="#main">Skip to content</a>

      <div id="boot" class="boot" aria-live="polite">Loading…</div>

      <main id="login-view" class="login" hidden>
        <section class="login-card" aria-labelledby="login-title">
          <img class="login-mark" src="/icon.svg" alt="" width="56" height="56">
          <h1 id="login-title">Torrentia Remote</h1>
          <p class="muted">Sign in with the remote-access password, or pair this device with a code shown in Torrentia’s Remote Access settings on your Mac.</p>

          <div class="segmented" role="group" aria-label="Sign-in method">
            <button type="button" id="tab-password" class="segment" aria-pressed="true">Password</button>
            <button type="button" id="tab-pair" class="segment" aria-pressed="false">Pairing code</button>
          </div>

          <form id="password-form" class="stack" autocomplete="on" novalidate>
            <label for="password">Password</label>
            <input id="password" name="password" type="password" autocomplete="current-password" required spellcheck="false" autocapitalize="off">
            <button type="submit" class="primary">Sign in</button>
          </form>

          <form id="pair-form" class="stack" hidden novalidate>
            <label for="pair-code">Pairing code</label>
            <input id="pair-code" name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="9" placeholder="1234-5678" spellcheck="false">
            <button type="submit" class="primary">Pair this device</button>
          </form>

          <p id="login-error" class="form-error" role="alert"></p>
        </section>
      </main>

      <div id="app-view" hidden>
        <header class="topbar">
          <div class="brand">
            <img src="/icon.svg" alt="" width="28" height="28">
            <span>Torrentia Remote</span>
          </div>
          <dl class="rates" aria-label="Session speeds">
            <div><dt>Download</dt><dd id="rate-down">–</dd></div>
            <div><dt>Upload</dt><dd id="rate-up">–</dd></div>
          </dl>
          <button type="button" id="alt-toggle" class="quiet" aria-pressed="false" title="Alternative speed limits">Alt speeds</button>
          <button type="button" id="settings-open" class="quiet">Settings</button>
          <button type="button" id="logout" class="quiet">Sign out</button>
        </header>

        <main id="main" tabindex="-1">
          <div class="toolbar">
            <div class="search">
              <label for="search" class="visually-hidden">Search torrents</label>
              <input id="search" type="search" placeholder="Search torrents" autocomplete="off" spellcheck="false">
            </div>
            <button type="button" id="add-open" class="primary">Add torrent</button>
          </div>

          <p id="summary" class="summary muted" aria-live="polite"></p>

          <div id="bulk-bar" class="bulk-bar" hidden>
            <label class="check">
              <input type="checkbox" id="select-all">
              <span id="bulk-count">0 selected</span>
            </label>
            <div class="bulk-actions">
              <button type="button" id="bulk-start">Start</button>
              <button type="button" id="bulk-pause">Pause</button>
              <button type="button" id="bulk-verify">Verify</button>
              <button type="button" id="bulk-reannounce">Ask for peers</button>
              <button type="button" id="bulk-remove" class="danger">Remove…</button>
            </div>
          </div>

          <ul id="torrent-list" class="torrent-list" aria-label="Torrents"></ul>
          <div id="empty" class="empty" hidden>
            <p id="empty-text">No torrents yet.</p>
          </div>
        </main>
      </div>

      <aside id="drawer" class="drawer" role="dialog" aria-modal="false" aria-labelledby="drawer-title" hidden>
        <div class="drawer-head">
          <h2 id="drawer-title">Details</h2>
          <button type="button" id="drawer-close" class="icon-button" aria-label="Close details">×</button>
        </div>
        <div id="drawer-body" class="drawer-body">
          <div id="drawer-live"></div>
          <div id="drawer-controls" class="controls"></div>
        </div>
      </aside>

      <dialog id="add-dialog" aria-labelledby="add-title">
        <form id="add-form" class="stack" novalidate>
          <h2 id="add-title">Add torrent</h2>
          <label for="add-link">Magnet link or https:// URL</label>
          <textarea id="add-link" rows="3" spellcheck="false" autocapitalize="off" placeholder="magnet:?xt=urn:btih:…"></textarea>
          <p class="divider"><span>or</span></p>
          <label for="add-file">Torrent file</label>
          <input id="add-file" type="file" accept=".torrent,application/x-bittorrent">
          <p id="add-error" class="form-error" role="alert"></p>
          <div class="dialog-actions">
            <button type="button" id="add-cancel">Cancel</button>
            <button type="submit" class="primary">Add</button>
          </div>
        </form>
      </dialog>

      <dialog id="remove-dialog" aria-labelledby="remove-title">
        <form id="remove-form" class="stack" novalidate>
          <h2 id="remove-title">Remove torrent?</h2>
          <p id="remove-message" class="muted"></p>
          <label class="check">
            <input type="checkbox" id="remove-data">
            <span>Also delete downloaded data</span>
          </label>
          <p id="remove-warning" class="warning" hidden>Downloaded files will be deleted from the Mac. This can’t be undone.</p>
          <div class="dialog-actions">
            <button type="button" id="remove-cancel">Cancel</button>
            <button type="submit" id="remove-confirm" class="danger">Remove</button>
          </div>
        </form>
      </dialog>

      <dialog id="settings-dialog" class="wide" aria-labelledby="settings-title">
        <form id="settings-form" class="stack" novalidate>
          <h2 id="settings-title">Settings</h2>
          <fieldset>
            <legend>Speed limits (kB/s, 0 for none)</legend>
            <div class="field-grid">
              <label for="s-down">Download</label><input id="s-down" type="number" min="0" step="1" inputmode="numeric">
              <label for="s-up">Upload</label><input id="s-up" type="number" min="0" step="1" inputmode="numeric">
              <label for="s-alt-down">Alternative download</label><input id="s-alt-down" type="number" min="0" step="1" inputmode="numeric">
              <label for="s-alt-up">Alternative upload</label><input id="s-alt-up" type="number" min="0" step="1" inputmode="numeric">
            </div>
          </fieldset>
          <fieldset>
            <legend>Queue and seeding</legend>
            <div class="field-grid">
              <label for="s-dq">Active downloads</label><input id="s-dq" type="number" min="1" step="1" inputmode="numeric">
              <label for="s-sq">Active seeds</label><input id="s-sq" type="number" min="0" step="1" inputmode="numeric">
              <label for="s-ratio">Stop seeding at ratio</label><input id="s-ratio" type="number" min="0" step="0.1" placeholder="No limit">
              <label for="s-idle">Stop when idle (minutes)</label><input id="s-idle" type="number" min="1" step="1" placeholder="No limit">
            </div>
          </fieldset>
          <fieldset>
            <legend>Network</legend>
            <div class="field-grid">
              <label for="s-port">Incoming port</label><input id="s-port" type="number" min="1024" max="65535" step="1" inputmode="numeric">
              <label for="s-enc">Encryption</label>
              <select id="s-enc"><option value="preferred">Prefer encrypted</option><option value="required">Require encryption</option><option value="tolerated">Allow unencrypted</option></select>
            </div>
            <div class="checks">
              <label class="check"><input type="checkbox" id="s-dht"><span>DHT</span></label>
              <label class="check"><input type="checkbox" id="s-pex"><span>Peer exchange</span></label>
              <label class="check"><input type="checkbox" id="s-lpd"><span>Local peer discovery</span></label>
              <label class="check"><input type="checkbox" id="s-utp"><span>µTP</span></label>
              <label class="check"><input type="checkbox" id="s-fwd"><span>Ask the router to forward the port</span></label>
            </div>
          </fieldset>
          <fieldset>
            <legend>Adding</legend>
            <div class="checks">
              <label class="check"><input type="checkbox" id="s-start"><span>Start torrents when added</span></label>
              <label class="check"><input type="checkbox" id="s-part"><span>Add “.part” to unfinished files</span></label>
            </div>
          </fieldset>
          <p id="settings-error" class="form-error" role="alert"></p>
          <div class="dialog-actions">
            <button type="button" id="settings-cancel">Cancel</button>
            <button type="submit" class="primary">Save</button>
          </div>
        </form>
      </dialog>

      <div id="toast" class="toast" role="status" aria-live="polite" hidden></div>
    </body>
    </html>
    """#
}
