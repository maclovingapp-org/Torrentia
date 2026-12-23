extension WebAssets {
    static let appCSS = #"""
    :root {
      color-scheme: dark;
      --bg: #141817;
      --surface: #1c2120;
      --surface-2: #242a29;
      --line: #313836;
      --text: #e8ebe9;
      --muted: #9aa5a1;
      --accent: #5fb3aa;
      --accent-strong: #7cc6bd;
      --accent-soft: #1f3432;
      --on-accent: #0d1b19;
      --danger: #e07a73;
      --danger-soft: #3a2222;
      --warn: #e0b060;
      --good: #6cc38f;
      --focus: #7aa7ff;
      --radius: 12px;
      --radius-s: 8px;
      --shadow: 0 1px 2px rgb(0 0 0 / 30%), 0 8px 24px rgb(0 0 0 / 30%);
      --font: -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, Roboto, "Helvetica Neue", sans-serif;
      --mono: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
      --speed: 160ms;
    }

    @media (prefers-reduced-motion: reduce) {
      :root { --speed: 0ms; }
      *, *::before, *::after { animation: none !important; transition: none !important; scroll-behavior: auto !important; }
    }

    *, *::before, *::after { box-sizing: border-box; }
    [hidden] { display: none !important; }

    html { -webkit-text-size-adjust: 100%; }
    body {
      margin: 0;
      min-height: 100vh;
      background: var(--bg);
      color: var(--text);
      font: 15px/1.45 var(--font);
      -webkit-font-smoothing: antialiased;
    }

    h1, h2 { margin: 0; font-weight: 600; letter-spacing: -0.01em; }
    h1 { font-size: 1.45rem; }
    h2 { font-size: 1.1rem; }
    p { margin: 0; }
    .muted { color: var(--muted); }

    .visually-hidden {
      position: absolute !important; width: 1px; height: 1px; overflow: hidden;
      clip: rect(0 0 0 0); clip-path: inset(50%); white-space: nowrap;
    }
    .skip-link {
      position: absolute; left: 12px; top: -48px; z-index: 50;
      background: var(--surface); color: var(--text); padding: 8px 12px; border-radius: var(--radius-s);
    }
    .skip-link:focus { top: 12px; }

    :focus-visible { outline: 3px solid var(--focus); outline-offset: 2px; border-radius: 6px; }

    button, input, textarea { font: inherit; color: inherit; }
    button {
      appearance: none; cursor: pointer;
      min-height: 36px; padding: 6px 14px;
      border: 1px solid var(--line); border-radius: var(--radius-s);
      background: var(--surface); color: var(--text);
      transition: background var(--speed), border-color var(--speed);
    }
    button:hover { background: var(--surface-2); }
    button:disabled { opacity: 0.55; cursor: default; }
    button.primary { background: var(--accent); border-color: var(--accent); color: var(--on-accent); font-weight: 600; }
    button.primary:hover { background: var(--accent-strong); }
    button.danger { color: var(--danger); }
    button.danger:hover { background: var(--danger-soft); }
    button.quiet { border-color: transparent; background: transparent; color: var(--muted); }
    button.quiet:hover { color: var(--text); background: var(--surface-2); }
    .icon-button { min-width: 36px; padding: 4px 8px; font-size: 1.3rem; line-height: 1; }

    input[type="password"], input[type="search"], input:not([type]), input[type="text"], textarea {
      width: 100%; min-height: 40px; padding: 8px 12px;
      border: 1px solid var(--line); border-radius: var(--radius-s);
      background: var(--surface); color: var(--text);
    }
    textarea { resize: vertical; font-family: var(--mono); font-size: 0.86rem; }
    input:focus-visible, textarea:focus-visible { outline-offset: 0; border-color: var(--focus); }
    input[type="checkbox"] { width: 18px; height: 18px; accent-color: var(--accent); margin: 0; }
    label { font-weight: 500; }

    .stack { display: grid; gap: 10px; }
    .check { display: inline-flex; align-items: center; gap: 10px; font-weight: 400; cursor: pointer; }
    .form-error { color: var(--danger); min-height: 1.2em; font-size: 0.92rem; }
    .form-error:empty { min-height: 0; }
    .warning { color: var(--warn); font-size: 0.92rem; }

    .boot { display: grid; place-items: center; min-height: 100vh; color: var(--muted); }

    /* Sign-in */
    .login { display: grid; place-items: center; min-height: 100vh; padding: 24px 16px; }
    .login-card {
      width: min(420px, 100%); display: grid; gap: 16px;
      padding: 28px; border-radius: 18px; background: var(--surface); box-shadow: var(--shadow);
    }
    .login-mark { border-radius: 14px; }
    .segmented { display: grid; grid-template-columns: 1fr 1fr; padding: 3px; gap: 3px; border-radius: 10px; background: var(--surface-2); }
    .segment { border: 0; background: transparent; min-height: 32px; color: var(--muted); }
    .segment[aria-pressed="true"] { background: var(--surface); color: var(--text); box-shadow: 0 1px 2px rgb(0 0 0 / 10%); }
    #pair-code { font-family: var(--mono); letter-spacing: 0.15em; font-size: 1.1rem; }

    /* Shell */
    .topbar {
      position: sticky; top: 0; z-index: 10;
      display: flex; align-items: center; gap: 16px;
      padding: 10px max(16px, env(safe-area-inset-right)) 10px max(16px, env(safe-area-inset-left));
      background: color-mix(in srgb, var(--bg) 88%, transparent);
      backdrop-filter: saturate(1.4) blur(12px);
      border-bottom: 1px solid var(--line);
    }
    .brand { display: flex; align-items: center; gap: 10px; font-weight: 600; margin-right: auto; }
    .brand img { border-radius: 7px; }
    .rates { display: flex; gap: 18px; margin: 0; font-variant-numeric: tabular-nums; }
    .rates div { display: flex; gap: 6px; align-items: baseline; }
    .rates dt { color: var(--muted); font-size: 0.8rem; }
    .rates dd { margin: 0; font-weight: 600; min-width: 5.5em; }

    main#main { max-width: 1080px; margin: 0 auto; padding: 18px 16px 48px; outline: none; }
    .toolbar { display: flex; gap: 10px; align-items: center; }
    .search { flex: 1; }
    .summary { margin: 12px 2px 8px; font-size: 0.88rem; min-height: 1.3em; }

    .bulk-bar {
      display: flex; align-items: center; justify-content: space-between; gap: 12px; flex-wrap: wrap;
      padding: 8px 12px; margin-bottom: 8px; border-radius: var(--radius); background: var(--accent-soft);
    }
    .bulk-actions { display: flex; gap: 8px; flex-wrap: wrap; }

    /* Torrent rows */
    .torrent-list { list-style: none; margin: 0; padding: 0; display: grid; gap: 8px; }
    .torrent {
      display: grid; grid-template-columns: auto 1fr auto; gap: 6px 14px; align-items: center;
      padding: 12px 14px; border-radius: var(--radius); background: var(--surface);
      border: 1px solid var(--line);
      transition: border-color var(--speed);
    }
    .torrent.selected { border-color: var(--accent); }
    .torrent .name {
      appearance: none; border: 0; background: none; padding: 0; min-height: 0;
      text-align: left; font-weight: 600; color: var(--text); cursor: pointer;
      overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 100%;
    }
    .torrent .name:hover { text-decoration: underline; background: none; }
    .torrent .main { min-width: 0; display: grid; gap: 6px; }
    .torrent .meta { display: flex; flex-wrap: wrap; gap: 4px 14px; font-size: 0.84rem; color: var(--muted); font-variant-numeric: tabular-nums; }
    .torrent .state { font-weight: 600; }
    .torrent .state.downloading, .torrent .state.downloadingMetadata { color: var(--accent); }
    .torrent .state.seeding, .torrent .state.finished { color: var(--good); }
    .torrent .state.error { color: var(--danger); }
    .torrent .error-text { color: var(--danger); font-size: 0.84rem; }
    .torrent .actions { display: flex; gap: 6px; }
    .torrent .actions button { min-width: 72px; }

    .bar { height: 6px; border-radius: 3px; background: var(--surface-2); overflow: hidden; }
    .bar > span { display: block; height: 100%; width: 0; background: var(--accent); border-radius: 3px; transition: width 400ms ease; }
    .bar.complete > span { background: var(--good); }
    .bar.error > span { background: var(--danger); }

    .empty { padding: 48px 16px; text-align: center; color: var(--muted); }

    /* Details drawer */
    .drawer {
      position: fixed; top: 0; right: 0; bottom: 0; z-index: 20;
      width: min(440px, 100%); display: flex; flex-direction: column;
      background: var(--surface); border-left: 1px solid var(--line); box-shadow: var(--shadow);
      animation: slide-in var(--speed) ease-out;
    }
    @keyframes slide-in { from { transform: translateX(24px); opacity: 0; } to { transform: none; opacity: 1; } }
    .drawer-head { display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 14px 16px; border-bottom: 1px solid var(--line); }
    .drawer-head h2 { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .drawer-body { overflow-y: auto; padding: 16px; display: grid; gap: 18px; }
    .facts { display: grid; grid-template-columns: max-content 1fr; gap: 6px 16px; margin: 0; font-size: 0.9rem; }
    .facts dt { color: var(--muted); }
    .facts dd { margin: 0; overflow-wrap: anywhere; font-variant-numeric: tabular-nums; }
    .drawer h3 { margin: 0 0 8px; font-size: 0.8rem; text-transform: uppercase; letter-spacing: 0.06em; color: var(--muted); }
    .rows { list-style: none; margin: 0; padding: 0; display: grid; gap: 6px; font-size: 0.88rem; }
    .rows li { display: grid; grid-template-columns: 1fr auto; gap: 4px 10px; padding: 8px 10px; border-radius: var(--radius-s); background: var(--surface-2); }
    .rows .label { overflow-wrap: anywhere; }
    .rows .value { color: var(--muted); font-variant-numeric: tabular-nums; }
    .rows .bar { grid-column: 1 / -1; height: 4px; }
    .controls { display: grid; gap: 18px; }
    .controls section { display: grid; gap: 8px; }
    .button-row { display: flex; flex-wrap: wrap; gap: 6px; }
    .button-row button { min-height: 32px; padding: 4px 10px; font-size: 0.88rem; }
    .field-grid { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 8px 12px; align-items: center; font-size: 0.9rem; }
    .field-grid label { font-weight: 400; color: var(--muted); }
    .checks { display: grid; gap: 8px; margin-top: 8px; font-size: 0.9rem; }
    .inline-form { display: flex; gap: 6px; align-items: center; }
    .inline-form input { flex: 1; min-width: 0; }
    select, input[type="number"] {
      font: inherit; color: inherit; background: var(--surface-2); border: 1px solid var(--line);
      border-radius: var(--radius-s); padding: 6px 8px; min-height: 34px; min-width: 0;
    }
    select:focus-visible, input[type="number"]:focus-visible { outline-offset: 0; border-color: var(--focus); }
    .rows li.file { grid-template-columns: minmax(0, 1fr) auto auto; align-items: center; }
    .rows li.file select { min-height: 28px; padding: 2px 6px; font-size: 0.82rem; }
    fieldset { border: 1px solid var(--line); border-radius: var(--radius-s); padding: 12px 14px; margin: 0; display: grid; gap: 4px; }
    legend { padding: 0 6px; color: var(--muted); font-size: 0.82rem; text-transform: uppercase; letter-spacing: 0.06em; }
    dialog.wide { width: min(560px, calc(100vw - 32px)); }
    #alt-toggle[aria-pressed="true"] { color: var(--warn); }

    /* Dialogs */
    dialog {
      width: min(460px, calc(100% - 32px)); padding: 22px; border: 0; border-radius: 16px;
      background: var(--surface); color: var(--text); box-shadow: var(--shadow);
    }
    dialog::backdrop { background: rgb(0 0 0 / 35%); }
    .dialog-actions { display: flex; justify-content: flex-end; gap: 8px; margin-top: 6px; }
    .divider { display: flex; align-items: center; gap: 10px; color: var(--muted); font-size: 0.85rem; }
    .divider::before, .divider::after { content: ""; flex: 1; border-top: 1px solid var(--line); }

    .toast {
      position: fixed; left: 50%; bottom: max(20px, env(safe-area-inset-bottom)); z-index: 40;
      transform: translateX(-50%); max-width: calc(100% - 32px);
      padding: 10px 16px; border-radius: 10px; background: var(--text); color: var(--bg);
      box-shadow: var(--shadow); font-size: 0.92rem;
    }
    .toast.error { background: var(--danger); color: #fff; }

    @media (max-width: 640px) {
      body { font-size: 15px; }
      .topbar { flex-wrap: wrap; gap: 8px 14px; }
      .rates { order: 3; width: 100%; justify-content: flex-start; }
      .torrent { grid-template-columns: auto 1fr; }
      .torrent .actions { grid-column: 1 / -1; justify-content: flex-end; }
      .toolbar { flex-direction: column; align-items: stretch; }
      .drawer { top: auto; height: 85vh; width: 100%; border-left: 0; border-top: 1px solid var(--line); border-radius: 16px 16px 0 0; }
      @keyframes slide-in { from { transform: translateY(24px); opacity: 0; } to { transform: none; opacity: 1; } }
    }

    @media (forced-colors: active) {
      .bar > span { background: Highlight; }
      .torrent.selected { outline: 2px solid Highlight; }
    }
    """#
}
