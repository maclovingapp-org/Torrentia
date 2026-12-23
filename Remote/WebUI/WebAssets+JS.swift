extension WebAssets {
    /// Vanilla JS; all server data is inserted with textContent, never as HTML.
    static let appJS = #"""
    'use strict';
    (() => {
      const POLL_MS = 2000;
      const STATE_LABELS = {
        checkingResumeData: 'Checking', checkingFiles: 'Checking', downloadingMetadata: 'Fetching metadata',
        downloading: 'Downloading', finished: 'Finished', seeding: 'Seeding', paused: 'Paused',
        queued: 'Queued', movingStorage: 'Moving', error: 'Error'
      };
      const ACTIVE_STATES = new Set(['downloading', 'downloadingMetadata', 'seeding', 'finished', 'checkingFiles', 'checkingResumeData', 'queued', 'movingStorage']);

      const state = {
        csrf: null,
        torrents: [],
        selected: new Set(),
        search: '',
        timer: null,
        polling: false,
        detailId: null,
        removeIds: [],
        lastFocus: null
      };

      const $ = (id) => document.getElementById(id);

      class ApiError extends Error {
        constructor(status, message, retryAfter) {
          super(message);
          this.status = status;
          this.retryAfter = retryAfter;
        }
      }

      async function api(path, options = {}) {
        const method = options.method || 'GET';
        const headers = { 'X-Torrentia-Request': '1', 'Accept': 'application/json' };
        let body;
        if (method !== 'GET') {
          headers['Content-Type'] = 'application/json';
          if (state.csrf) headers['X-CSRF-Token'] = state.csrf;
          body = JSON.stringify(options.body || {});
        }
        let response;
        try {
          response = await fetch(path, { method, headers, body, credentials: 'same-origin', cache: 'no-store', redirect: 'error' });
        } catch (err) {
          throw new ApiError(0, 'Can’t reach Torrentia. Check that the Mac is awake and remote access is on.');
        }
        let data = null;
        try { data = await response.json(); } catch (err) { data = null; }
        if (!response.ok) {
          const message = (data && typeof data.error === 'string') ? data.error : ('Request failed (' + response.status + ').');
          const error = new ApiError(response.status, message, response.headers.get('Retry-After'));
          if (response.status === 401 && !options.auth) {
            signedOut();
          }
          throw error;
        }
        return data;
      }

      // ---------- Formatting ----------

      function formatBytes(value) {
        const n = Number(value) || 0;
        if (n < 1000) return n + ' B';
        const units = ['KB', 'MB', 'GB', 'TB', 'PB'];
        let v = n / 1000; let i = 0;
        while (v >= 1000 && i < units.length - 1) { v /= 1000; i += 1; }
        return (v < 10 ? v.toFixed(1) : Math.round(v)) + ' ' + units[i];
      }
      const formatSpeed = (v) => (Number(v) > 0 ? formatBytes(v) + '/s' : '–');
      function formatEta(seconds) {
        if (seconds === null || seconds === undefined || !isFinite(seconds)) return '';
        const s = Math.max(0, Math.round(seconds));
        if (s < 60) return s + 's';
        if (s < 3600) return Math.floor(s / 60) + 'm ' + (s % 60) + 's';
        if (s < 86400) return Math.floor(s / 3600) + 'h ' + Math.floor((s % 3600) / 60) + 'm';
        if (s > 365 * 86400) return '> 1 year';
        return Math.floor(s / 86400) + 'd ' + Math.floor((s % 86400) / 3600) + 'h';
      }
      function formatPercent(fraction) {
        const f = Math.min(1, Math.max(0, Number(fraction) || 0));
        if (f < 1 && f > 0.999) return (f * 100).toFixed(2) + '%';
        return (f * 100).toFixed(f === 1 ? 0 : 1) + '%';
      }
      const formatRatio = (r) => (r === null || r === undefined ? '∞' : Number(r).toFixed(2));
      function formatDate(iso) {
        if (!iso) return '–';
        const d = new Date(iso);
        return isNaN(d) ? '–' : d.toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
      }

      function el(tag, className, text) {
        const node = document.createElement(tag);
        if (className) node.className = className;
        if (text !== undefined) node.textContent = text;
        return node;
      }

      // ---------- Toast ----------

      let toastTimer = null;
      function toast(message, isError) {
        const t = $('toast');
        t.textContent = message;
        t.classList.toggle('error', !!isError);
        t.hidden = false;
        clearTimeout(toastTimer);
        toastTimer = setTimeout(() => { t.hidden = true; }, isError ? 6000 : 3000);
      }

      // ---------- Views ----------

      function showLogin() {
        stopPolling();
        $('boot').hidden = true;
        $('app-view').hidden = true;
        closeDrawer();
        $('login-view').hidden = false;
        const pairing = $('tab-pair').getAttribute('aria-pressed') === 'true';
        (pairing ? $('pair-code') : $('password')).focus();
      }

      function showApp() {
        $('boot').hidden = true;
        $('login-view').hidden = true;
        $('app-view').hidden = false;
        startPolling();
        refreshAltSpeed();
      }

      function signedOut() {
        state.csrf = null;
        state.torrents = [];
        state.selected.clear();
        $('torrent-list').replaceChildren();
        showLogin();
      }

      // ---------- Sign-in ----------

      function selectMethod(pairing) {
        $('tab-password').setAttribute('aria-pressed', String(!pairing));
        $('tab-pair').setAttribute('aria-pressed', String(pairing));
        $('password-form').hidden = pairing;
        $('pair-form').hidden = !pairing;
        $('login-error').textContent = '';
        (pairing ? $('pair-code') : $('password')).focus();
      }

      function describeLoginError(err) {
        if (err.status === 429) {
          const seconds = parseInt(err.retryAfter, 10);
          if (seconds > 0) {
            const minutes = Math.ceil(seconds / 60);
            return 'Too many attempts. Try again in ' + (seconds < 90 ? seconds + ' seconds.' : minutes + ' minutes.');
          }
          return 'Too many attempts. Try again later.';
        }
        return err.message;
      }

      async function signIn(path, payload, form) {
        const button = form.querySelector('button[type="submit"]');
        button.disabled = true;
        $('login-error').textContent = '';
        try {
          const result = await api(path, { method: 'POST', body: payload, auth: true });
          state.csrf = result.csrfToken;
          form.reset();
          showApp();
        } catch (err) {
          $('login-error').textContent = describeLoginError(err);
        } finally {
          button.disabled = false;
        }
      }

      // ---------- Polling ----------

      function startPolling() {
        if (state.polling) return;
        state.polling = true;
        tick();
      }

      function stopPolling() {
        state.polling = false;
        clearTimeout(state.timer);
        state.timer = null;
      }

      async function tick() {
        clearTimeout(state.timer);
        if (!state.polling || document.hidden) return;
        try {
          await refresh();
        } catch (err) {
          if (err.status !== 401) toast(err.message, true);
        }
        if (state.polling && !document.hidden) state.timer = setTimeout(tick, POLL_MS);
      }

      async function refresh() {
        const query = state.search ? '?search=' + encodeURIComponent(state.search) : '';
        const [torrents, stats] = await Promise.all([api('/api/torrents' + query), api('/api/stats')]);
        state.torrents = Array.isArray(torrents) ? torrents : [];
        renderStats(stats);
        renderList();
        if (state.detailId) await loadDetail(state.detailId, false);
      }

      document.addEventListener('visibilitychange', () => {
        if (document.hidden) {
          clearTimeout(state.timer);
        } else if (state.polling) {
          tick();
        }
      });

      // ---------- Rendering ----------

      function renderStats(stats) {
        if (!stats) return;
        $('rate-down').textContent = formatSpeed(stats.downloadRate);
        $('rate-up').textContent = formatSpeed(stats.uploadRate);
        const c = stats.torrents || {};
        const parts = [c.total + (c.total === 1 ? ' torrent' : ' torrents')];
        if (c.downloading) parts.push(c.downloading + ' downloading');
        if (c.seeding) parts.push(c.seeding + ' seeding');
        if (c.paused) parts.push(c.paused + ' paused');
        if (c.error) parts.push(c.error + ' with errors');
        parts.push('DHT ' + (stats.dhtNodes || 0) + ' nodes');
        $('summary').textContent = parts.join(' · ');
      }

      const rows = new Map();

      function buildRow(id) {
        const li = el('li', 'torrent');
        li.dataset.id = id;

        const checkLabel = el('label', 'check');
        const check = el('input');
        check.type = 'checkbox';
        check.addEventListener('change', () => {
          if (check.checked) state.selected.add(id); else state.selected.delete(id);
          updateSelection();
        });
        const checkText = el('span', 'visually-hidden');
        checkLabel.append(check, checkText);

        const main = el('div', 'main');
        const name = el('button', 'name');
        name.type = 'button';
        name.addEventListener('click', () => openDrawer(id, name));
        const bar = el('div', 'bar');
        bar.setAttribute('role', 'progressbar');
        bar.setAttribute('aria-valuemin', '0');
        bar.setAttribute('aria-valuemax', '100');
        const fill = el('span');
        bar.append(fill);
        const meta = el('div', 'meta');
        const stateText = el('span', 'state');
        const progressText = el('span');
        const sizeText = el('span');
        const downText = el('span');
        const upText = el('span');
        const etaText = el('span');
        meta.append(stateText, progressText, sizeText, downText, upText, etaText);
        const errorText = el('p', 'error-text');
        main.append(name, bar, meta, errorText);

        const actions = el('div', 'actions');
        const toggle = el('button');
        toggle.type = 'button';
        toggle.addEventListener('click', () => {
          const torrent = state.torrents.find((t) => t.id === id);
          const running = torrent && ACTIVE_STATES.has(torrent.state);
          runCommand(running ? 'pause' : 'start', [id]);
        });
        const remove = el('button', 'danger', 'Remove');
        remove.type = 'button';
        actions.append(toggle, remove);
        remove.addEventListener('click', () => openRemove([id], remove));

        li.append(checkLabel, main, actions);
        return { li, check, checkText, name, bar, fill, stateText, progressText, sizeText, downText, upText, etaText, errorText, toggle, remove };
      }

      function updateRow(row, t) {
        const running = ACTIVE_STATES.has(t.state);
        row.li.classList.toggle('selected', state.selected.has(t.id));
        row.check.checked = state.selected.has(t.id);
        row.checkText.textContent = 'Select ' + t.name;
        row.name.textContent = t.name;
        row.name.title = t.name;
        const pct = Math.round((t.progress || 0) * 1000) / 10;
        row.fill.style.width = pct + '%';
        row.bar.setAttribute('aria-valuenow', String(pct));
        row.bar.setAttribute('aria-label', 'Progress of ' + t.name);
        row.bar.classList.toggle('complete', t.progress >= 1);
        row.bar.classList.toggle('error', t.state === 'error');
        row.stateText.textContent = STATE_LABELS[t.state] || t.state;
        row.stateText.className = 'state ' + t.state;
        row.progressText.textContent = formatPercent(t.progress);
        row.sizeText.textContent = formatBytes(t.size);
        row.downText.textContent = '↓ ' + formatSpeed(t.downloadRate);
        row.downText.setAttribute('aria-label', 'Download speed ' + formatSpeed(t.downloadRate));
        row.upText.textContent = '↑ ' + formatSpeed(t.uploadRate);
        row.upText.setAttribute('aria-label', 'Upload speed ' + formatSpeed(t.uploadRate));
        const eta = formatEta(t.eta);
        row.etaText.textContent = eta ? eta + ' left' : '';
        row.errorText.textContent = t.error || '';
        row.errorText.hidden = !t.error;
        row.toggle.textContent = running ? 'Pause' : 'Start';
        row.toggle.setAttribute('aria-label', (running ? 'Pause ' : 'Start ') + t.name);
        row.remove.setAttribute('aria-label', 'Remove ' + t.name);
      }

      function renderList() {
        const list = $('torrent-list');
        const seen = new Set();
        let previous = null;
        for (const t of state.torrents) {
          seen.add(t.id);
          let row = rows.get(t.id);
          if (!row) {
            row = buildRow(t.id);
            rows.set(t.id, row);
          }
          updateRow(row, t);
          const expected = previous ? previous.nextSibling : list.firstChild;
          if (expected !== row.li) list.insertBefore(row.li, expected);
          previous = row.li;
        }
        for (const [id, row] of rows) {
          if (!seen.has(id)) { row.li.remove(); rows.delete(id); }
        }
        for (const id of Array.from(state.selected)) {
          if (!seen.has(id)) state.selected.delete(id);
        }
        const empty = state.torrents.length === 0;
        $('empty').hidden = !empty;
        $('empty-text').textContent = state.search ? 'No torrents match “' + state.search + '”.' : 'No torrents yet. Add a magnet link to get started.';
        updateSelection();
      }

      function updateSelection() {
        const count = state.selected.size;
        $('bulk-bar').hidden = count === 0;
        $('bulk-count').textContent = count + ' selected';
        const all = $('select-all');
        all.checked = count > 0 && count === state.torrents.length;
        all.indeterminate = count > 0 && count < state.torrents.length;
        for (const [id, row] of rows) {
          row.li.classList.toggle('selected', state.selected.has(id));
          row.check.checked = state.selected.has(id);
        }
      }

      // ---------- Commands ----------

      async function runCommand(kind, ids, extra) {
        try {
          await api('/api/torrents/' + kind, { method: 'POST', body: Object.assign({ ids }, extra || {}) });
          const noun = ids.length === 1 ? 'torrent' : ids.length + ' torrents';
          const verbs = { start: 'Started ', pause: 'Paused ', remove: 'Removed ' };
          toast(verbs[kind] + noun + '.');
          await refresh();
        } catch (err) {
          if (err.status !== 401) toast(err.message, true);
        }
      }

      function openRemove(ids, trigger) {
        state.removeIds = ids;
        state.lastFocus = trigger || document.activeElement;
        const names = ids.map((id) => (state.torrents.find((t) => t.id === id) || {}).name).filter(Boolean);
        $('remove-title').textContent = ids.length === 1 ? 'Remove torrent?' : 'Remove ' + ids.length + ' torrents?';
        $('remove-message').textContent = ids.length === 1 && names[0]
          ? '“' + names[0] + '” will be removed from Torrentia.'
          : 'The selected torrents will be removed from Torrentia.';
        $('remove-data').checked = false;
        $('remove-warning').hidden = true;
        $('remove-confirm').textContent = 'Remove';
        $('remove-dialog').showModal();
        $('remove-cancel').focus();
      }

      // ---------- Details drawer ----------

      function openDrawer(id, trigger) {
        state.detailId = id;
        state.lastFocus = trigger || document.activeElement;
        $('drawer').hidden = false;
        $('drawer-live').replaceChildren(el('p', 'muted', 'Loading…'));
        $('drawer-controls').replaceChildren();
        loadDetail(id, true);
        loadControls(id);
        $('drawer-close').focus();
      }

      function closeDrawer() {
        const wasOpen = !$('drawer').hidden;
        state.detailId = null;
        $('drawer').hidden = true;
        if (wasOpen && state.lastFocus && document.contains(state.lastFocus)) state.lastFocus.focus();
      }

      async function loadDetail(id, announceErrors) {
        try {
          const d = await api('/api/torrents/' + encodeURIComponent(id));
          if (state.detailId !== id) return;
          renderDetail(d);
        } catch (err) {
          if (state.detailId !== id) return;
          if (err.status === 404) {
            $('drawer-live').replaceChildren(el('p', 'muted', 'This torrent is no longer in Torrentia.'));
            $('drawer-controls').replaceChildren();
          } else if (announceErrors && err.status !== 401) {
            $('drawer-live').replaceChildren(el('p', 'form-error', err.message));
          }
        }
      }

      function renderDetail(d) {
        $('drawer-title').textContent = d.name;
        const facts = el('dl', 'facts');
        const add = (label, value) => { facts.append(el('dt', null, label), el('dd', null, value)); };
        add('State', STATE_LABELS[d.state] || d.state);
        add('Progress', formatPercent(d.progress));
        add('Size', formatBytes(d.size));
        add('Downloaded', formatBytes(d.downloaded));
        add('Uploaded', formatBytes(d.uploaded));
        add('Speed', '↓ ' + formatSpeed(d.downloadRate) + '  ↑ ' + formatSpeed(d.uploadRate));
        const eta = formatEta(d.eta);
        if (eta) add('Time left', eta);
        add('Ratio', formatRatio(d.ratio));
        add('Peers', (d.peersCount || 0) + ' (' + (d.seedsCount || 0) + ' seeds)');
        add('Saved in', d.savePath || '–');
        add('Added', formatDate(d.addedDate));
        if (d.completedDate) add('Completed', formatDate(d.completedDate));
        if (d.error) add('Error', d.error);

        $('drawer-live').replaceChildren(facts);
      }

      // ---------- Add ----------

      function readFileAsBase64(file) {
        return new Promise((resolve, reject) => {
          const reader = new FileReader();
          reader.onload = () => {
            const result = String(reader.result || '');
            const comma = result.indexOf(',');
            resolve(comma >= 0 ? result.slice(comma + 1) : result);
          };
          reader.onerror = () => reject(new Error('The file couldn’t be read.'));
          reader.readAsDataURL(file);
        });
      }

      async function submitAdd(event) {
        event.preventDefault();
        const link = $('add-link').value.trim();
        const file = $('add-file').files[0];
        const error = $('add-error');
        error.textContent = '';
        let body;
        if (file) {
          if (file.size > 4 * 1024 * 1024) { error.textContent = 'Torrent files must be smaller than 4 MB.'; return; }
          try { body = { torrentBase64: await readFileAsBase64(file) }; } catch (err) { error.textContent = err.message; return; }
        } else if (/^magnet:\?/i.test(link)) {
          body = { magnet: link };
        } else if (/^https:\/\//i.test(link)) {
          body = { url: link };
        } else if (link) {
          error.textContent = 'Enter a magnet link or an https:// URL.';
          return;
        } else {
          error.textContent = 'Enter a magnet link or choose a torrent file.';
          return;
        }
        const submit = $('add-form').querySelector('button[type="submit"]');
        submit.disabled = true;
        try {
          await api('/api/torrents/add', { method: 'POST', body });
          $('add-dialog').close();
          toast('Torrent added.');
          await refresh();
        } catch (err) {
          if (err.status !== 401) error.textContent = err.message;
        } finally {
          submit.disabled = false;
        }
      }

      // ---------- Wiring ----------

      // ---------- Controls (same calls as Transmission's protocol) ----------

      const KB = 1000;

      async function rpc(method, args) {
        const reply = await api('/api/rpc', { method: 'POST', body: { method, arguments: args || {} } });
        if (!reply || reply.result !== 'success') throw new ApiError(400, (reply && reply.result) || 'The request failed.');
        return reply.arguments || {};
      }

      async function act(method, args, done) {
        try {
          const result = await rpc(method, args);
          if (done) toast(done);
          await refresh();
          return result;
        } catch (err) {
          if (err.status !== 401) toast(err.message, true);
          return null;
        }
      }

      const CONTROL_FIELDS = ['id', 'name', 'downloadDir', 'downloadLimit', 'downloadLimited', 'uploadLimit', 'uploadLimited',
        'bandwidthPriority', 'honorsSessionLimits', 'sequential_download', 'labels', 'seedRatioMode', 'seedRatioLimit',
        'files', 'fileStats', 'trackerList', 'status'];

      async function loadControls(id) {
        try {
          const result = await rpc('torrent-get', { ids: [id], fields: CONTROL_FIELDS });
          if (state.detailId !== id) return;
          const t = (result.torrents || [])[0];
          if (t) renderControls(id, t);
        } catch (err) {
          if (state.detailId === id && err.status !== 401) $('drawer-controls').replaceChildren(el('p', 'form-error', err.message));
        }
      }

      function button(label, onClick, className) {
        const b = el('button', className || null, label);
        b.type = 'button';
        b.addEventListener('click', onClick);
        return b;
      }

      function field(id, label, input) {
        input.id = id;
        const l = el('label', null, label);
        l.htmlFor = id;
        return [l, input];
      }

      function numberInput(value, min, step, placeholder) {
        const i = document.createElement('input');
        i.type = 'number'; i.min = String(min); i.step = String(step || 1);
        if (placeholder) i.placeholder = placeholder;
        if (value !== null && value !== undefined) i.value = String(value);
        return i;
      }

      function selectInput(options, value) {
        const s = document.createElement('select');
        for (const [v, label] of options) {
          const o = el('option', null, label);
          o.value = String(v);
          s.append(o);
        }
        s.value = String(value);
        return s;
      }

      function checkbox(id, label, checked) {
        const wrap = el('label', 'check');
        const box = document.createElement('input');
        box.type = 'checkbox'; box.id = id; box.checked = !!checked;
        wrap.append(box, el('span', null, label));
        return [wrap, box];
      }

      function inlineForm(placeholder, value, submitLabel, onSubmit) {
        const form = el('form', 'inline-form');
        const input = document.createElement('input');
        input.type = 'text'; input.value = value || ''; input.placeholder = placeholder;
        input.spellcheck = false; input.autocapitalize = 'off';
        const submit = el('button', 'primary', submitLabel);
        submit.type = 'submit';
        const cancel = button('Cancel', () => form.remove());
        form.append(input, submit, cancel);
        form.addEventListener('submit', (event) => { event.preventDefault(); onSubmit(input.value.trim(), form); });
        setTimeout(() => input.focus(), 0);
        return form;
      }

      function renderControls(id, t) {
        const sections = [];
        const ids = [id];

        // Actions
        const actions = el('section');
        actions.append(el('h3', null, 'Actions'));
        const row = el('div', 'button-row');
        const holder = el('div');
        row.append(
          button('Start now', () => act('torrent-start-now', { ids }, 'Started.')),
          button('Verify data', () => act('torrent-verify', { ids }, 'Checking data.')),
          button('Ask for peers', () => act('torrent-reannounce', { ids }, 'Asked the trackers.')),
          button('Queue: top', () => act('queue-move-top', { ids })),
          button('Queue: bottom', () => act('queue-move-bottom', { ids })),
          button('Rename…', () => holder.replaceChildren(inlineForm('New name', t.name, 'Rename', async (name) => {
            if (!name) return;
            const top = ((t.files || [])[0] || {}).name || t.name;
            if (await act('torrent-rename-path', { ids, path: top.split('/')[0], name }, 'Renamed.')) { holder.replaceChildren(); loadControls(id); }
          }))),
          button('Move…', () => holder.replaceChildren(inlineForm('Folder on the Mac', t.downloadDir, 'Move', async (location) => {
            if (location && await act('torrent-set-location', { ids, location, move: true }, 'Moving.')) holder.replaceChildren();
          }))),
          button('Locate data…', () => holder.replaceChildren(inlineForm('Folder that has the data', t.downloadDir, 'Use folder', async (location) => {
            if (location && await act('torrent-set-location', { ids, location, move: false }, 'Checking data there.')) holder.replaceChildren();
          })))
        );
        actions.append(row, holder);
        sections.push(actions);

        // Options
        const options = el('section');
        options.append(el('h3', null, 'Options'));
        const grid = el('div', 'field-grid');
        const down = numberInput(t.downloadLimited ? t.downloadLimit : 0, 0, 1);
        const up = numberInput(t.uploadLimited ? t.uploadLimit : 0, 0, 1);
        const priority = selectInput([[1, 'High'], [0, 'Normal'], [-1, 'Low']], t.bandwidthPriority || 0);
        const ratio = numberInput(t.seedRatioMode === 1 ? t.seedRatioLimit : null, 0, 0.1, 'Use the global setting');
        const labels = document.createElement('input');
        labels.type = 'text'; labels.value = (t.labels || []).join(', '); labels.placeholder = 'Comma-separated';
        grid.append(...field('o-down', 'Download limit (kB/s)', down), ...field('o-up', 'Upload limit (kB/s)', up),
          ...field('o-priority', 'Priority', priority), ...field('o-ratio', 'Stop seeding at ratio', ratio),
          ...field('o-labels', 'Labels', labels));
        const [ignoreWrap, ignore] = checkbox('o-ignore', 'Ignore global speed limits', t.honorsSessionLimits === false);
        const [seqWrap, seq] = checkbox('o-seq', 'Download in order', t.sequential_download);
        const checks = el('div', 'checks');
        checks.append(ignoreWrap, seqWrap);
        const save = button('Save options', async () => {
          const d = Math.max(0, Number(down.value) || 0), u = Math.max(0, Number(up.value) || 0);
          const args = {
            ids, downloadLimited: d > 0, downloadLimit: d, uploadLimited: u > 0, uploadLimit: u,
            bandwidthPriority: Number(priority.value), honorsSessionLimits: !ignore.checked,
            sequential_download: seq.checked,
            labels: labels.value.split(',').map((x) => x.trim()).filter(Boolean)
          };
          if (ratio.value === '') { args.seedRatioMode = 0; } else { args.seedRatioMode = 1; args.seedRatioLimit = Math.max(0, Number(ratio.value)); }
          if (await act('torrent-set', args, 'Options saved.')) loadControls(id);
        }, 'primary');
        options.append(grid, checks, el('div', 'button-row'));
        options.lastChild.append(save);
        sections.push(options);

        // Files
        const files = t.files || [], stats = t.fileStats || [];
        if (files.length) {
          const section = el('section');
          section.append(el('h3', null, 'Files (' + files.length + ')'));
          const list = el('ul', 'rows');
          files.slice(0, 300).forEach((f, index) => {
            const st = stats[index] || {};
            const li = el('li', 'file');
            const value = st.wanted === false ? 'skip' : (st.priority > 0 ? 'high' : (st.priority < 0 ? 'low' : 'normal'));
            const pick = selectInput([['high', 'High'], ['normal', 'Normal'], ['low', 'Low'], ['skip', 'Skip']], value);
            pick.setAttribute('aria-label', 'Priority for ' + f.name);
            pick.addEventListener('change', () => {
              const args = { ids };
              if (pick.value === 'skip') args['files-unwanted'] = [index];
              else { args['files-wanted'] = [index]; args['priority-' + pick.value] = [index]; }
              act('torrent-set', args);
            });
            const done = f.length > 0 ? f.bytesCompleted / f.length : 1;
            const bar = el('div', 'bar');
            const fill = el('span');
            fill.style.width = Math.round(done * 100) + '%';
            bar.append(fill);
            bar.classList.toggle('complete', done >= 1);
            li.append(el('span', 'label', f.name), el('span', 'value', formatBytes(f.length) + ' · ' + formatPercent(done)), pick, bar);
            list.append(li);
          });
          section.append(list);
          if (files.length > 300) section.append(el('p', 'muted', 'and ' + (files.length - 300) + ' more…'));
          sections.push(section);
        }

        // Trackers
        const trackers = el('section');
        trackers.append(el('h3', null, 'Trackers'));
        const area = document.createElement('textarea');
        area.rows = 5; area.value = t.trackerList || ''; area.spellcheck = false;
        area.setAttribute('aria-label', 'Trackers, one per line, blank line between tiers');
        trackers.append(area, el('p', 'muted', 'One per line. A blank line starts the next tier.'));
        const trackerRow = el('div', 'button-row');
        trackerRow.append(button('Save trackers', () => act('torrent-set', { ids, trackerList: area.value }, 'Trackers saved.')));
        trackers.append(trackerRow);
        sections.push(trackers);

        $('drawer-controls').replaceChildren(...sections);
      }

      // ---------- Settings ----------

      async function openSettings() {
        $('settings-error').textContent = '';
        try {
          const s = await rpc('session-get', {});
          $('s-down').value = s['speed-limit-down-enabled'] ? s['speed-limit-down'] : 0;
          $('s-up').value = s['speed-limit-up-enabled'] ? s['speed-limit-up'] : 0;
          $('s-alt-down').value = s['alt-speed-down'];
          $('s-alt-up').value = s['alt-speed-up'];
          $('s-dq').value = s['download-queue-size'];
          $('s-sq').value = s['seed-queue-size'];
          $('s-ratio').value = s.seedRatioLimited ? s.seedRatioLimit : '';
          $('s-idle').value = s['idle-seeding-limit-enabled'] ? s['idle-seeding-limit'] : '';
          $('s-port').value = s['peer-port'];
          $('s-enc').value = s.encryption;
          $('s-dht').checked = !!s['dht-enabled'];
          $('s-pex').checked = !!s['pex-enabled'];
          $('s-lpd').checked = !!s['lpd-enabled'];
          $('s-utp').checked = !!s['utp-enabled'];
          $('s-fwd').checked = !!s['port-forwarding-enabled'];
          $('s-start').checked = !!s['start-added-torrents'];
          $('s-part').checked = !!s['rename-partial-files'];
          $('settings-dialog').showModal();
        } catch (err) {
          if (err.status !== 401) toast(err.message, true);
        }
      }

      async function saveSettings(event) {
        event.preventDefault();
        const n = (id) => Math.max(0, Number($(id).value) || 0);
        const down = n('s-down'), up = n('s-up');
        const args = {
          'speed-limit-down-enabled': down > 0, 'speed-limit-down': down,
          'speed-limit-up-enabled': up > 0, 'speed-limit-up': up,
          'alt-speed-down': n('s-alt-down'), 'alt-speed-up': n('s-alt-up'),
          'download-queue-size': Math.max(1, n('s-dq')), 'seed-queue-size': n('s-sq'),
          seedRatioLimited: $('s-ratio').value !== '', 'idle-seeding-limit-enabled': $('s-idle').value !== '',
          'peer-port': n('s-port'), encryption: $('s-enc').value,
          'dht-enabled': $('s-dht').checked, 'pex-enabled': $('s-pex').checked, 'lpd-enabled': $('s-lpd').checked,
          'utp-enabled': $('s-utp').checked, 'port-forwarding-enabled': $('s-fwd').checked,
          'start-added-torrents': $('s-start').checked, 'rename-partial-files': $('s-part').checked
        };
        if ($('s-ratio').value !== '') args.seedRatioLimit = Number($('s-ratio').value);
        if ($('s-idle').value !== '') args['idle-seeding-limit'] = Math.max(1, n('s-idle'));
        try {
          await rpc('session-set', args);
          $('settings-dialog').close();
          toast('Settings saved.');
        } catch (err) {
          if (err.status !== 401) $('settings-error').textContent = err.message;
        }
      }

      async function refreshAltSpeed() {
        try {
          const s = await rpc('session-get', { fields: ['alt-speed-enabled'] });
          $('alt-toggle').setAttribute('aria-pressed', s['alt-speed-enabled'] ? 'true' : 'false');
        } catch (err) { /* shown elsewhere */ }
      }

      async function toggleAltSpeed() {
        const on = $('alt-toggle').getAttribute('aria-pressed') !== 'true';
        if (await act('session-set', { 'alt-speed-enabled': on }, on ? 'Alternative speeds on.' : 'Alternative speeds off.')) {
          $('alt-toggle').setAttribute('aria-pressed', on ? 'true' : 'false');
        }
      }

      function init() {
        $('tab-password').addEventListener('click', () => selectMethod(false));
        $('tab-pair').addEventListener('click', () => selectMethod(true));

        $('password-form').addEventListener('submit', (event) => {
          event.preventDefault();
          const password = $('password').value;
          if (!password) { $('login-error').textContent = 'Enter the password.'; return; }
          signIn('/api/login', { password }, event.target);
        });
        $('pair-form').addEventListener('submit', (event) => {
          event.preventDefault();
          const code = $('pair-code').value.replace(/[^0-9]/g, '');
          if (code.length !== 8) { $('login-error').textContent = 'Pairing codes have 8 digits.'; return; }
          signIn('/api/pair', { code }, event.target);
        });

        $('logout').addEventListener('click', async () => {
          try { await api('/api/logout', { method: 'POST', body: {} }); } catch (err) { /* signed out either way */ }
          signedOut();
        });

        let searchTimer = null;
        $('search').addEventListener('input', (event) => {
          clearTimeout(searchTimer);
          searchTimer = setTimeout(() => {
            state.search = event.target.value.trim().slice(0, 200);
            tick();
          }, 250);
        });

        $('select-all').addEventListener('change', (event) => {
          if (event.target.checked) state.torrents.forEach((t) => state.selected.add(t.id));
          else state.selected.clear();
          updateSelection();
        });
        $('bulk-start').addEventListener('click', () => runCommand('start', Array.from(state.selected)));
        $('bulk-pause').addEventListener('click', () => runCommand('pause', Array.from(state.selected)));
        $('bulk-remove').addEventListener('click', (event) => openRemove(Array.from(state.selected), event.target));
        $('bulk-verify').addEventListener('click', () => act('torrent-verify', { ids: Array.from(state.selected) }, 'Checking data.'));
        $('bulk-reannounce').addEventListener('click', () => act('torrent-reannounce', { ids: Array.from(state.selected) }, 'Asked the trackers.'));
        $('settings-open').addEventListener('click', openSettings);
        $('settings-cancel').addEventListener('click', () => $('settings-dialog').close());
        $('settings-form').addEventListener('submit', saveSettings);
        $('alt-toggle').addEventListener('click', toggleAltSpeed);

        $('add-open').addEventListener('click', () => {
          $('add-form').reset();
          $('add-error').textContent = '';
          $('add-dialog').showModal();
          $('add-link').focus();
        });
        $('add-cancel').addEventListener('click', () => $('add-dialog').close());
        $('add-form').addEventListener('submit', submitAdd);

        $('remove-data').addEventListener('change', (event) => {
          $('remove-warning').hidden = !event.target.checked;
          $('remove-confirm').textContent = event.target.checked ? 'Remove and delete data' : 'Remove';
        });
        $('remove-cancel').addEventListener('click', () => $('remove-dialog').close());
        $('remove-dialog').addEventListener('close', () => {
          if (state.lastFocus && document.contains(state.lastFocus)) state.lastFocus.focus();
        });
        $('remove-form').addEventListener('submit', async (event) => {
          event.preventDefault();
          const ids = state.removeIds.slice();
          const deleteData = $('remove-data').checked;
          $('remove-dialog').close();
          ids.forEach((id) => state.selected.delete(id));
          await runCommand('remove', ids, deleteData ? { deleteData: true, confirm: 'delete' } : { deleteData: false });
        });

        $('drawer-close').addEventListener('click', closeDrawer);
        document.addEventListener('keydown', (event) => {
          if (event.key === 'Escape' && !$('drawer').hidden && !document.querySelector('dialog[open]')) closeDrawer();
        });

        api('/api/session', { auth: true })
          .then((session) => { state.csrf = session.csrfToken; showApp(); })
          .catch(() => showLogin());
      }

      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init);
      else init();
    })();
    """#
}
