// Vimeo Viewer pre Windows – hlavný proces (Electron)
'use strict';
const { app, BrowserWindow, ipcMain, session, shell, dialog, Menu, clipboard, safeStorage } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const { execFile, spawn } = require('child_process');

const REPO = 's6f8ws6nmf-wq/VimeoViewer';
let win = null;
let pendingURL = null;
const diag = [];

function log(src, msg) {
  const t = new Date().toTimeString().slice(0, 8);
  diag.push(`[${t}] ${src}: ${msg}`);
  if (diag.length > 400) diag.shift();
}

// ---------- Nastavenia ----------
const settingsFile = () => path.join(app.getPath('userData'), 'settings.json');
let settings = {};
function loadSettings() { try { settings = JSON.parse(fs.readFileSync(settingsFile(), 'utf8')); } catch { settings = {}; } }
function saveSettings() { try { fs.writeFileSync(settingsFile(), JSON.stringify(settings, null, 2)); } catch (e) { log('Nastavenia', e.message); } }

// ---------- Odkazy ----------
function isVimeoHost(h) { h = (h || '').toLowerCase(); return h === 'vimeo.com' || h.endsWith('.vimeo.com'); }

function videoRef(raw) {
  let u;
  try { u = new URL(raw); } catch { return null; }
  if (!/^https?:$/.test(u.protocol) || !isVimeoHost(u.hostname)) return null;
  const c = u.pathname.split('/').filter(Boolean);
  const num = s => /^\d+$/.test(s || '');
  const hex = s => /^[0-9a-f]{6,24}$/i.test(s || '');
  let id = null, hash = null;
  if (u.hostname === 'player.vimeo.com') {
    if (c[0] === 'video' && num(c[1])) { id = c[1]; if (hex(c[2])) hash = c[2]; }
  } else if (num(c[0])) { id = c[0]; if (hex(c[1])) hash = c[1]; }
  else if (c[0] === 'channels' && num(c[2])) id = c[2];
  else for (let i = 0; i < c.length - 1; i++) {
    if ((c[i] === 'video' || c[i] === 'videos') && num(c[i + 1])) { id = c[i + 1]; if (hex(c[i + 2])) hash = c[i + 2]; break; }
  }
  if (!id) return null;
  if (!hash && hex(u.searchParams.get('h'))) hash = u.searchParams.get('h');
  return { id, hash };
}

function normalize(raw) {
  let s = String(raw || '').trim();
  if (s.toLowerCase().startsWith('vimeoviewer:')) {
    try {
      const u = new URL(s);
      const inner = u.searchParams.get('url');
      if (inner) s = inner;
      else s = 'https://' + s.replace(/^vimeoviewer:\/*/i, '');
    } catch { s = 'https://' + s.replace(/^vimeoviewer:\/*/i, ''); }
  }
  for (let i = 0; i < 4; i++) {
    try {
      const u = new URL(s);
      const h = u.hostname.toLowerCase();
      let next = null;
      if (h.endsWith('safelinks.protection.outlook.com')) next = u.searchParams.get('url');
      else if (/^(www\.)?google\./.test(h) && u.pathname === '/url') next = u.searchParams.get('q') || u.searchParams.get('url');
      else if (h === 'l.facebook.com') next = u.searchParams.get('u');
      if (!next) break;
      s = next;
    } catch { break; }
  }
  return s;
}

function findURL(argv) {
  return argv.find(a => /^(https?|vimeoviewer):/i.test(a));
}

function route(raw) {
  const url = normalize(raw);
  const ref = videoRef(url);
  if (ref) {
    if (win) { win.webContents.send('open-video', ref); focusWin(); } else pendingURL = url;
    return;
  }
  try {
    const u = new URL(url);
    if (isVimeoHost(u.hostname)) { openBrowse(url); return; }
  } catch {}
  openInBrowser(url);
}

function focusWin() {
  if (!win) return;
  if (win.isMinimized()) win.restore();
  win.show();
  win.focus();
}

// ---------- Predvolený prehliadač (Windows) ----------
function reg(args) {
  return new Promise(res => execFile('reg', args, { windowsHide: true }, (err, out) => res(err ? '' : String(out))));
}

async function currentDefaultProgId() {
  const out = await reg(['query', 'HKCU\\Software\\Microsoft\\Windows\\Shell\\Associations\\UrlAssociations\\https\\UserChoice', '/v', 'ProgId']);
  const m = out.match(/ProgId\s+REG_SZ\s+(\S+)/);
  return m ? m[1] : null;
}

async function commandForProgId(progId) {
  const out = await reg(['query', `HKCR\\${progId}\\shell\\open\\command`, '/ve']);
  const m = out.match(/REG_SZ\s+(.+)/);
  if (!m) return null;
  const cmd = m[1].trim();
  const exe = cmd.startsWith('"') ? cmd.slice(1, cmd.indexOf('"', 1)) : cmd.split(' ')[0];
  return exe && fs.existsSync(exe) ? exe : null;
}

async function rememberFallbackBrowser() {
  if (process.platform !== 'win32') return;
  const prog = await currentDefaultProgId();
  if (prog && prog !== 'VimeoViewerURL') {
    const exe = await commandForProgId(prog);
    if (exe) { settings.fallbackBrowser = exe; settings.fallbackProgId = prog; saveSettings(); }
  }
}

async function isDefaultBrowser() {
  if (process.platform !== 'win32') return false;
  return (await currentDefaultProgId()) === 'VimeoViewerURL';
}

function openInBrowser(url) {
  if (process.platform === 'win32') {
    isDefaultBrowser().then(isDef => {
      if (!isDef) { shell.openExternal(url); return; }
      const exe = settings.fallbackBrowser;
      if (exe && fs.existsSync(exe)) spawn(exe, [url], { detached: true, stdio: 'ignore' }).unref();
      else shell.openExternal('microsoft-edge:' + url);
    });
  } else shell.openExternal(url);
}

// ---------- Vimeo API (relácia prihláseného používateľa) ----------
let jwt = null, jwtTime = 0;
async function getJwt() {
  if (jwt && Date.now() - jwtTime < 240000) return jwt;
  for (const p of ['/_next/viewer', '/_rv/viewer']) {
    try {
      const r = await session.defaultSession.fetch('https://vimeo.com' + p, {
        headers: { Accept: 'application/json', 'X-Requested-With': 'XMLHttpRequest' } });
      if (r.ok) {
        const j = await r.json();
        if (j && j.jwt) { jwt = j.jwt; jwtTime = Date.now(); return jwt; }
      }
    } catch (e) { log('Relácia', p + ' → ' + e.message); }
  }
  throw new Error('Vimeo nevrátilo prístupový kľúč');
}

async function api(method, p, body) {
  try {
    const token = await getJwt();
    const url = p.startsWith('http') ? p : 'https://api.vimeo.com' + p;
    const headers = { Authorization: 'jwt ' + token, Accept: 'application/vnd.vimeo.*+json;version=3.4' };
    if (body) headers['Content-Type'] = 'application/json';
    const r = await fetch(url, { method, headers, body: body ? JSON.stringify(body) : undefined });
    const text = await r.text();
    let json = {};
    try { json = text ? JSON.parse(text) : {}; } catch { json = {}; }
    if (r.status === 401) jwt = null;
    const error = r.ok ? null : ((json && (json.developer_message || json.error)) || ('HTTP ' + r.status));
    if (!r.ok) log('API', `${method} ${p} → ${r.status} ${error}`);
    return { ok: r.ok, status: r.status, json, error };
  } catch (e) {
    log('API', `${method} ${p} → ${e.message}`);
    return { ok: false, status: 0, json: {}, error: e.message };
  }
}

// ---------- Prepis: titulky cez konfiguráciu prehrávača alebo zachytené z prehrávača ----------
let lastTrackURL = null;
async function playerTracks(ref) {
  const url = `https://player.vimeo.com/video/${ref.id}/config` + (ref.hash ? `?h=${ref.hash}` : '');
  try {
    const r = await session.defaultSession.fetch(url, { headers: { Referer: 'https://vimeo.com/' } });
    if (!r.ok) throw new Error('HTTP ' + r.status);
    const j = await r.json();
    const tt = (j.request && j.request.text_tracks) || [];
    return { ok: true, tracks: tt.map(t => ({ label: t.label || t.lang, lang: t.lang || '', url: new URL(t.url, 'https://player.vimeo.com').href, kind: t.kind || 'captions' })) };
  } catch (e) {
    log('Prepis', 'config → ' + e.message);
    return { ok: false, tracks: [], error: e.message };
  }
}

async function fetchText(url) {
  try {
    const r = await session.defaultSession.fetch(url, { headers: { Referer: 'https://player.vimeo.com/' } });
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return { ok: true, text: await r.text() };
  } catch (e) {
    log('Prepis', url.slice(0, 80) + ' → ' + e.message);
    return { ok: false, error: e.message };
  }
}

// ---------- Prenosy (nahrávanie tus, sťahovanie) ----------
const transfers = [];
function pushTransfers() { if (win) win.webContents.send('transfers', transfers.map(t => ({ ...t, cancel: undefined }))); }

async function tusUpload(t, uploadLink, file, size) {
  const chunk = 16 * 1024 * 1024;
  let offset = 0;
  const fh = await fs.promises.open(file, 'r');
  try {
    while (offset < size) {
      if (t.cancelled) throw new Error('Zrušené');
      const len = Math.min(chunk, size - offset);
      const buf = Buffer.alloc(len);
      await fh.read(buf, 0, len, offset);
      let ok = false, lastErr = '';
      for (let attempt = 0; attempt < 4 && !ok; attempt++) {
        try {
          const r = await fetch(uploadLink, { method: 'PATCH', body: buf, headers: {
            'Tus-Resumable': '1.0.0', 'Upload-Offset': String(offset), 'Content-Type': 'application/offset+octet-stream' } });
          if (r.ok) { offset = Number(r.headers.get('upload-offset') || offset + len); ok = true; }
          else {
            lastErr = 'HTTP ' + r.status;
            const h = await fetch(uploadLink, { method: 'HEAD', headers: { 'Tus-Resumable': '1.0.0' } });
            offset = Number(h.headers.get('upload-offset') || offset);
          }
        } catch (e) { lastErr = e.message; await new Promise(res => setTimeout(res, 3000)); }
      }
      if (!ok) throw new Error(lastErr || 'Nahrávanie zlyhalo');
      t.progress = offset / size;
      t.status = `Nahrávam ${(offset / 1048576).toFixed(0)} z ${(size / 1048576).toFixed(0)} MB`;
      pushTransfers();
    }
  } finally { await fh.close(); }
}

async function startUpload({ kind, file, owner, folder, ref, title, name: customName }) {
  const size = fs.statSync(file).size;
  const name = path.basename(file);
  const videoName = (customName && customName.trim()) || name.replace(/\.[^.]+$/, '');
  const t = { id: Date.now() + Math.random(), type: 'upload', name: kind === 'replace' ? `Nahradenie: ${title} ← ${name}` : videoName,
              file, progress: 0, status: 'Pripravujem…', done: false, failed: false };
  transfers.unshift(t); pushTransfers();
  try {
    const body = { upload: { approach: 'tus', size } };
    let res;
    if (kind === 'replace') { body.file_name = name; res = await api('POST', `/videos/${ref.id}/versions`, body); }
    else {
      body.name = videoName;
      if (folder) body.folder_uri = folder;
      res = await api('POST', `${owner}/videos`, body);
      if (!res.ok && folder && /400/.test(String(res.status || res.error))) { delete body.folder_uri; res = await api('POST', `${owner}/videos`, body); }
    }
    if (!res.ok) throw new Error(res.error);
    if (kind !== 'replace' && folder && res.json.uri) {
      const mv0 = await api('PUT', `${folder}/videos/${res.json.uri.split('/').pop()}`);
      if (!mv0.ok) log('Nahrávanie', 'zaradenie do priečinka → ' + mv0.error);
    }
    const link = res.json.upload && res.json.upload.upload_link;
    if (!link) throw new Error('Vimeo nevrátilo adresu na nahrávanie');
    await tusUpload(t, link, file, size);
    if (kind !== 'replace' && folder && res.json.uri) {
      const vid = res.json.uri.split('/').pop();
      const mv = await api('PUT', `${folder}/videos/${vid}`);
      if (!mv.ok) { log('Nahrávanie', 'presun do priečinka → ' + mv.error); t.warn = 'Nahraté, ale presun do priečinka zlyhal: ' + mv.error; }
    }
    t.done = true; t.progress = 1;
    t.status = t.warn || (kind === 'replace' ? 'Video nahradené – Vimeo spracúva novú verziu' : 'Nahraté – Vimeo video spracúva');
  } catch (e) {
    t.failed = true; t.status = 'Chyba: ' + e.message;
    log('Nahrávanie', e.message);
  }
  pushTransfers();
  if (win) win.webContents.send('upload-finished');
}

function startDownload(url, name) {
  dialog.showSaveDialog(win, { defaultPath: path.join(app.getPath('downloads'), name) }).then(r => {
    if (r.canceled || !r.filePath) return;
    const t = { id: Date.now() + Math.random(), type: 'download', name, file: r.filePath, progress: 0, status: 'Sťahujem…', done: false, failed: false };
    transfers.unshift(t); pushTransfers();
    pendingDownloads.push({ t, path: r.filePath });
    win.webContents.downloadURL(url);
  });
}
const pendingDownloads = [];

// ---------- Okná ----------
function createWindow() {
  win = new BrowserWindow({
    width: 1440, height: 900, minWidth: 420, minHeight: 320,
    title: 'Vimeo Viewer', backgroundColor: '#f5f6f8',
    icon: path.join(__dirname, 'build', 'icon.ico'),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false },
  });
  win.removeMenu();
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  win.webContents.setWindowOpenHandler(({ url }) => { route(url); return { action: 'deny' }; });
  win.webContents.on('will-navigate', (e, url) => { if (!url.startsWith('file:')) { e.preventDefault(); route(url); } });
  win.webContents.once('did-finish-load', () => { if (pendingURL) { const u = pendingURL; pendingURL = null; route(u); } });
  win.on('closed', () => { win = null; });

  session.defaultSession.on('will-download', (e, item) => {
    const p = pendingDownloads.shift();
    if (!p) return;
    item.setSavePath(p.path);
    p.t.cancel = () => item.cancel();
    item.on('updated', () => {
      const total = item.getTotalBytes();
      if (total > 0) { p.t.progress = item.getReceivedBytes() / total; p.t.status = `${(item.getReceivedBytes() / 1048576).toFixed(0)} z ${(total / 1048576).toFixed(0)} MB`; }
      pushTransfers();
    });
    item.once('done', (ev, state) => {
      if (state === 'completed') { p.t.done = true; p.t.progress = 1; p.t.status = 'Hotovo'; }
      else { p.t.failed = true; p.t.status = state === 'cancelled' ? 'Zrušené' : 'Sťahovanie zlyhalo'; }
      pushTransfers();
    });
  });
}

let browseWin = null;
function openBrowse(url) {
  if (!browseWin) {
    browseWin = new BrowserWindow({ width: 1280, height: 860, title: 'Vimeo', icon: path.join(__dirname, 'build', 'icon.ico'),
      webPreferences: { contextIsolation: true } });
    browseWin.removeMenu();
    browseWin.on('closed', () => { browseWin = null; });
    const check = (e, u) => {
      const ref = videoRef(u);
      if (ref && !(browseWin.allowVideo === ref.id)) {
        if (e && e.preventDefault) e.preventDefault();
        if (win) { win.webContents.send('open-video', ref); focusWin(); }
        return true;
      }
      return false;
    };
    browseWin.webContents.on('will-navigate', (e, u) => check(e, u));
    browseWin.webContents.on('did-navigate-in-page', (e, u) => { if (check(null, u) && browseWin.webContents.canGoBack()) browseWin.webContents.goBack(); });
    browseWin.webContents.setWindowOpenHandler(({ url: u }) => {
      try { if (isVimeoHost(new URL(u).hostname) || /accounts\.google\.com|appleid\.apple\.com/.test(u)) return { action: 'allow' }; } catch {}
      openInBrowser(u); return { action: 'deny' };
    });
  }
  const ref = videoRef(url);
  browseWin.allowVideo = ref ? ref.id : null;
  browseWin.loadURL(url);
  browseWin.show();
  browseWin.focus();
}

function openLogin() {
  return new Promise(resolve => {
    const lw = new BrowserWindow({ width: 560, height: 780, title: 'Prihlásenie do Vimea', parent: win, modal: false,
      icon: path.join(__dirname, 'build', 'icon.ico'), webPreferences: { contextIsolation: true } });
    lw.removeMenu();
    lw.webContents.setWindowOpenHandler(() => ({ action: 'allow' }));
    let done = false;
    const check = async () => {
      if (done) return;
      jwt = null;
      const me = await api('GET', '/me?fields=name,uri');
      if (me.ok && me.json.name) { done = true; resolve({ ok: true, name: me.json.name }); if (!lw.isDestroyed()) lw.close(); }
    };
    lw.webContents.on('did-navigate', check);
    lw.webContents.on('did-navigate-in-page', check);
    lw.on('closed', () => { if (!done) { done = true; jwt = null; api('GET', '/me?fields=name').then(me => resolve({ ok: me.ok && !!me.json.name, name: me.json.name })); } });
    lw.loadURL('https://vimeo.com/log_in');
  });
}

// ---------- Aktualizácie ----------
function isNewer(a, b) {
  const pa = a.split('.').map(Number), pb = b.split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] || 0, y = pb[i] || 0;
    if (x !== y) return x > y;
  }
  return false;
}

let pendingInstaller = null;   // stiahnutý inštalátor novej verzie
let updateVersion = null;
let updateBusy = false;

/// Kontrola + automatické stiahnutie novej verzie na pozadí. Nainštaluje sa pri zatvorení
/// aplikácie alebo hneď po kliknutí na „Reštartovať“ v aplikácii.
async function checkUpdates(userInitiated) {
  if (updateBusy) return;
  if (pendingInstaller) { if (win) win.webContents.send('update-ready', updateVersion); return; }
  updateBusy = true;
  try {
    const r = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, { headers: { 'User-Agent': 'VimeoViewer', Accept: 'application/vnd.github+json' } });
    const j = await r.json();
    const latest = String(j.tag_name || '').replace(/^v/, '');
    const asset = (j.assets || []).find(a => a.name === 'VimeoViewer-Setup.exe');
    if (!asset || !isNewer(latest, app.getVersion())) {
      if (userInitiated) dialog.showMessageBox(win, { message: 'Máte najnovšiu verziu', detail: `Vimeo Viewer ${app.getVersion()} je aktuálny.` });
      return;
    }
    log('Aktualizácie', `sťahujem ${app.getVersion()} → ${latest}`);
    if (win) win.webContents.send('update-progress', { version: latest, p: 0 });
    const d = await fetch(asset.browser_download_url);
    if (!d.ok || !d.body) throw new Error('HTTP ' + d.status);
    const total = Number(d.headers.get('content-length')) || asset.size || 0;
    const file = path.join(os.tmpdir(), `VimeoViewer-Setup-${latest}.exe`);
    const out = fs.createWriteStream(file);
    let got = 0, last = -1;
    const reader = d.body.getReader();
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      got += value.length;
      if (!out.write(Buffer.from(value))) await new Promise(res => out.once('drain', res));
      const pct = total ? Math.floor(got / total * 100) : 0;
      if (pct !== last) { last = pct; if (win) win.webContents.send('update-progress', { version: latest, p: pct / 100 }); }
    }
    await new Promise(res => out.end(res));
    if (total && got < total) throw new Error('Sťahovanie sa prerušilo.');
    pendingInstaller = file;
    updateVersion = latest;
    if (win) win.webContents.send('update-ready', latest);
  } catch (e) {
    log('Aktualizácie', e.message);
    if (userInitiated) dialog.showMessageBox(win, { type: 'warning', message: 'Aktualizácie sa nepodarilo overiť', detail: e.message });
  } finally { updateBusy = false; }
}

function installUpdate(restart) {
  if (!pendingInstaller || !fs.existsSync(pendingInstaller)) return false;
  // Inštalátor sa spustí až po úplnom zatvorení aplikácie (cmd počká ~3 s).
  // NSIS: /S = tichá inštalácia, --force-run = po inštalácii znova spustiť aplikáciu.
  const cmd = `ping -n 4 127.0.0.1 >nul & "${pendingInstaller}" /S${restart ? ' --force-run' : ''}`;
  try {
    spawn('cmd.exe', ['/d', '/c', cmd], { detached: true, stdio: 'ignore', windowsHide: true }).unref();
    log('Aktualizácie', `spúšťam inštalátor ${updateVersion}${restart ? ' (s reštartom)' : ''}`);
  } catch (e) {
    log('Aktualizácie', 'inštalátor sa nepodarilo spustiť: ' + e.message);
    return false;
  }
  pendingInstaller = null;
  return true;
}

// ---------- IPC ----------
ipcMain.handle('api', (e, method, p, body) => api(method, p, body));
ipcMain.handle('reset-session', () => { jwt = null; return true; });
ipcMain.handle('login', () => openLogin());
ipcMain.handle('logout', async () => {
  const cookies = await session.defaultSession.cookies.get({});
  for (const c of cookies) if ((c.domain || '').includes('vimeo')) {
    const url = `https://${c.domain.replace(/^\./, '')}${c.path}`;
    await session.defaultSession.cookies.remove(url, c.name);
  }
  jwt = null;
  return true;
});

// ---------- Viac Vimeo účtov (bez obmedzenia počtu) ----------
// Prihlásenie je v cookies vimeo.com. Každému účtu uložíme jeho cookies a pri prepnutí ich vymeníme.
// Súbor accounts.json je šifrovaný cez Windows (safeStorage), ak je dostupný.
const accountsFile = () => path.join(app.getPath('userData'), 'accounts.json');
let accData = null;
function accLoad() {
  if (accData) return accData;
  accData = { accounts: [], active: null };
  try {
    const raw = JSON.parse(fs.readFileSync(accountsFile(), 'utf8'));
    const txt = raw.enc ? safeStorage.decryptString(Buffer.from(raw.data, 'base64')) : raw.data;
    const d = JSON.parse(txt);
    if (d && Array.isArray(d.accounts)) accData = d;
  } catch {}
  return accData;
}
function accSave() {
  try {
    const txt = JSON.stringify(accData);
    const out = safeStorage.isEncryptionAvailable()
      ? { enc: true, data: safeStorage.encryptString(txt).toString('base64') }
      : { enc: false, data: txt };
    fs.writeFileSync(accountsFile(), JSON.stringify(out));
  } catch (e) { log('Účty', 'uloženie zlyhalo: ' + e.message); }
}
const cookieUrl = c => `https://${(c.domain || '').replace(/^\./, '')}${c.path || '/'}`;
async function vimeoCookies() {
  return (await session.defaultSession.cookies.get({})).filter(c => (c.domain || '').includes('vimeo'));
}
async function clearVimeoCookies() {
  for (const c of await vimeoCookies()) { try { await session.defaultSession.cookies.remove(cookieUrl(c), c.name); } catch {} }
}
async function installCookies(list) {
  for (const c of list) {
    try {
      await session.defaultSession.cookies.set({ url: cookieUrl(c), name: c.name, value: c.value, domain: c.domain, path: c.path,
        secure: !!c.secure, httpOnly: !!c.httpOnly, expirationDate: c.expirationDate || (Date.now() / 1000 + 180 * 86400), sameSite: c.sameSite });
    } catch {}
  }
}
const slimCookie = c => ({ name: c.name, value: c.value, domain: c.domain, path: c.path, secure: c.secure, httpOnly: c.httpOnly, expirationDate: c.expirationDate, sameSite: c.sameSite });
async function snapshotActive() {
  const d = accLoad(), a = d.accounts.find(x => x.id === d.active);
  if (!a) return;
  const cks = await vimeoCookies();
  if (cks.length) a.cookies = cks.map(slimCookie);
  accSave();
}
const accList = () => { const d = accLoad(); return { accounts: d.accounts.map(a => ({ id: a.id, name: a.name })), active: d.active }; };

// Volanie API v mene iného (neaktívneho) účtu: JWT sa získa z uložených cookies tohto účtu.
const acctJwts = {};
async function acctGetJwt(a, force) {
  const c = acctJwts[a.id];
  if (!force && c && Date.now() - c.t < 240000) return c.jwt;
  const cookie = (a.cookies || []).filter(k => (k.domain || '').replace(/^\./, '').endsWith('vimeo.com')).map(k => `${k.name}=${k.value}`).join('; ');
  for (const p of ['/_next/viewer', '/_rv/viewer']) {
    try {
      const r = await fetch('https://vimeo.com' + p, { headers: { Accept: 'application/json', 'X-Requested-With': 'XMLHttpRequest', Cookie: cookie, 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36' } });
      if (r.ok) { const j = await r.json(); if (j && j.jwt) { acctJwts[a.id] = { jwt: j.jwt, t: Date.now() }; return j.jwt; } }
    } catch (e) { log('Účty', p + ' → ' + e.message); }
  }
  throw new Error('Vimeo nevrátilo prístupový kľúč pre tento účet (prihláste sa do neho znova).');
}
async function accountApi(id, method, p, body) {
  const d = accLoad(), a = d.accounts.find(x => x.id === id);
  if (!a) return { ok: false, status: 0, json: {}, error: 'Neznámy účet' };
  if (d.active === id) return api(method, p, body);
  const url = p.startsWith('http') ? p : 'https://api.vimeo.com' + p;
  try {
    for (let attempt = 0; attempt < 2; attempt++) {
      const token = await acctGetJwt(a, attempt > 0);
      const headers = { Authorization: 'jwt ' + token, Accept: 'application/vnd.vimeo.*+json;version=3.4' };
      if (body) headers['Content-Type'] = 'application/json';
      const r = await fetch(url, { method, headers, body: body ? JSON.stringify(body) : undefined });
      const text = await r.text();
      let json = {}; try { json = text ? JSON.parse(text) : {}; } catch {}
      if (r.status === 401 && attempt === 0) continue;
      const error = r.ok ? null : ((json && (json.developer_message || json.error)) || ('HTTP ' + r.status));
      return { ok: r.ok, status: r.status, json, error };
    }
  } catch (e) { return { ok: false, status: 0, json: {}, error: e.message }; }
}
ipcMain.handle('account-api', (e, id, method, p, body) => accountApi(id, method, p, body));
ipcMain.handle('accounts-list', () => accList());
ipcMain.handle('account-save', async (e, name) => {
  const d = accLoad(), cks = (await vimeoCookies()).map(slimCookie);
  let a = d.accounts.find(x => x.name === name), error = null;
  if (a) { a.cookies = cks; d.active = a.id; }
  else { a = { id: require('crypto').randomUUID(), name, cookies: cks }; d.accounts.push(a); d.active = a.id; }
  accSave();
  return { ...accList(), error };
});
ipcMain.handle('account-switch', async (e, id) => {
  const d = accLoad(), t = d.accounts.find(x => x.id === id);
  if (!t) return false;
  await snapshotActive(); await clearVimeoCookies(); await installCookies(t.cookies || []);
  d.active = id; accSave(); jwt = null;
  return true;
});
ipcMain.handle('account-add', async () => {
  const d = accLoad();
  await snapshotActive(); await clearVimeoCookies(); d.active = null; accSave(); jwt = null;
  return null;
});
ipcMain.handle('account-remove', async (e, id) => {
  const d = accLoad();
  d.accounts = d.accounts.filter(x => x.id !== id);
  if (d.active === id) { d.active = null; await clearVimeoCookies(); jwt = null; }
  accSave();
  return true;
});

ipcMain.handle('player-tracks', (e, ref) => playerTracks(ref));
ipcMain.handle('fetch-text', (e, url) => fetchText(url));
ipcMain.handle('last-track-url', () => lastTrackURL);
ipcMain.handle('open-external', (e, url) => { if (/^mailto:/i.test(url)) shell.openExternal(url); else openInBrowser(url); return true; });
ipcMain.handle('open-browse', (e, url) => { openBrowse(url); return true; });
ipcMain.handle('route', (e, url) => { route(url); return true; });
ipcMain.handle('copy', (e, text) => { clipboard.writeText(text); return true; });
ipcMain.handle('choose-files', async (e, opts) => {
  const r = await dialog.showOpenDialog(win, { properties: opts.multiple ? ['openFile', 'multiSelections'] : ['openFile'],
    filters: opts.filters, title: opts.title });
  return r.canceled ? [] : r.filePaths;
});
ipcMain.handle('write-temp', (e, name, text) => { const p = path.join(os.tmpdir(), name.replace(/[\\/:*?"<>|]/g, '-')); fs.writeFileSync(p, text, 'utf8'); return p; });
ipcMain.handle('read-file', (e, file) => { try { return fs.readFileSync(file, 'utf8'); } catch { return null; } });
ipcMain.handle('save-text', async (e, name, text) => {
  const r = await dialog.showSaveDialog(win, { defaultPath: path.join(app.getPath('documents'), name) });
  if (r.canceled || !r.filePath) return false;
  fs.writeFileSync(r.filePath, text, 'utf8');
  return true;
});
ipcMain.handle('upload', (e, opts) => { startUpload(opts); return true; });
ipcMain.handle('download', (e, url, name) => { startDownload(url, name); return true; });
ipcMain.handle('transfer-cancel', (e, id) => {
  const t = transfers.find(x => x.id === id);
  if (t) { t.cancelled = true; if (t.cancel) t.cancel(); }
  return true;
});
ipcMain.handle('transfer-show', (e, file) => { shell.showItemInFolder(file); return true; });
ipcMain.handle('transfers-clear', () => { for (let i = transfers.length - 1; i >= 0; i--) if (transfers[i].done || transfers[i].failed) transfers.splice(i, 1); pushTransfers(); return true; });
ipcMain.handle('upload-subtitles', async (e, ref, file, language, kind, name) => {
  const res = await api('POST', `/videos/${ref.id}/texttracks`, { type: kind, language, name });
  if (!res.ok) return { ok: false, error: res.error };
  try {
    const data = fs.readFileSync(file);
    const r = await fetch(res.json.link, { method: 'PUT', body: data, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
    if (!r.ok) return { ok: false, error: 'HTTP ' + r.status };
    await api('PATCH', res.json.uri, { active: true });
    return { ok: true };
  } catch (err) { return { ok: false, error: err.message }; }
});
ipcMain.handle('translate', async (e, texts, target) => translate(texts, target));
ipcMain.handle('settings-get', () => ({ ...settings, hasBuiltinGroq: true }));
ipcMain.handle('settings-set', (e, patch) => { Object.assign(settings, patch); saveSettings(); return settings; });
ipcMain.handle('diag', () => diag.join('\n'));
ipcMain.handle('diag-log', (e, src, msg) => { log(src, msg); return true; });
// ---------- Kontakt na vývojára ----------
const DEV_EMAIL = 'dusan.domansky@icloud.com';
ipcMain.handle('email-developer', async (e, withLog) => {
  const subject = `Vimeo Viewer ${app.getVersion()}` + (withLog ? ' – diagnostika' : '');
  let body = 'Dobrý deň,\n\n(popíšte, čo nefungovalo)\n\n';
  let file = null;
  if (withLog) {
    const report = `Vimeo Viewer ${app.getVersion()} · Windows ${os.release()} · Electron ${process.versions.electron}\n\n` + (diag.join('\n') || '(zatiaľ žiadne záznamy)');
    clipboard.writeText(report);
    try { file = path.join(app.getPath('desktop'), 'VimeoViewer-diagnostika.txt'); fs.writeFileSync(file, report, 'utf8'); } catch { file = null; }
    body += 'Celý diagnostický záznam je skopírovaný v schránke (vložte ho sem Ctrl+V)' + (file ? ' a uložený na ploche ako VimeoViewer-diagnostika.txt (môžete ho priložiť).' : '.') + '\n\n------\n' + report.slice(-1200);
  }
  const url = `mailto:${DEV_EMAIL}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`;
  try { await shell.openExternal(url); return { ok: true, file }; } catch (err) { return { ok: false, error: err.message, file }; }
});
ipcMain.handle('diag-clear', () => { diag.length = 0; return true; });
ipcMain.handle('check-updates', () => checkUpdates(true));
ipcMain.handle('update-restart', () => { if (installUpdate(true)) app.exit(0); return true; });
ipcMain.handle('default-browser-status', async () => ({ isDefault: await isDefaultBrowser(), fallback: settings.fallbackBrowser || null }));
ipcMain.handle('make-default-browser', async () => {
  await rememberFallbackBrowser();
  shell.openExternal('ms-settings:defaultapps?registeredAppUser=VimeoViewer');
  return true;
});
ipcMain.handle('app-info', () => ({ version: app.getVersion(), platform: process.platform, electron: process.versions.electron }));
ipcMain.handle('menu', (e, items) => new Promise(resolve => {
  let picked = false;
  const tpl = items.map(i => i === '-' ? { type: 'separator' } : { label: i.label, enabled: i.enabled !== false,
    click: () => { picked = true; resolve(i.id); } });
  Menu.buildFromTemplate(tpl).popup({ window: win, callback: () => setTimeout(() => { if (!picked) resolve(null); }, 80) });
}));

// ---------- AI prepis (Groq Whisper) ----------
const GROQ_BASE = 'https://api.groq.com/openai';
const AI_CHUNK = 900;   // sekúnd na jednu časť
function ffmpegPath() {
  try { return require('ffmpeg-static').replace('app.asar', 'app.asar.unpacked'); } catch { return null; }
}
const aiSend = (text, p) => { if (win) win.webContents.send('ai-progress', { text, p }); };

async function aiMediaURL(ref) {
  const ap = ref.hash ? `/videos/${ref.id}:${ref.hash}` : `/videos/${ref.id}`;
  const r = await api('GET', `${ap}?fields=duration,download,play,files`);
  if (!r.ok) throw new Error('Súbor videa sa nepodarilo zistiť: ' + r.error);
  const c = [];
  for (const d of r.json.download || []) if (d.link) c.push([d.size || 1e12, d.link]);
  for (const p of (r.json.play && r.json.play.progressive) || []) if (p.link) c.push([p.width || 1e6, p.link]);
  for (const f of r.json.files || []) if (f.link && f.quality !== 'hls' && f.quality !== 'dash') c.push([f.size || 1e12, f.link]);
  if (!c.length) throw new Error('Vimeo k tomuto videu neposkytuje súbor na spracovanie (sťahovanie je vypnuté alebo nemáte oprávnenie). AI prepis potrebuje prístup k súboru videa.');
  c.sort((a, b) => a[0] - b[0]);
  return { url: c[0][1], duration: r.json.duration || 0 };
}

function runFfmpeg(args, duration) {
  return new Promise((resolve, reject) => {
    const bin = ffmpegPath();
    if (!bin || !fs.existsSync(bin)) return reject(new Error('Chýba ffmpeg v aplikácii.'));
    const p = spawn(bin, args, { windowsHide: true });
    let err = '';
    p.stdout.on('data', d => {
      const m = String(d).match(/out_time_ms=(\d+)/g);
      if (m && duration) {
        const t = Number(m[m.length - 1].split('=')[1]) / 1e6;
        aiSend(`Spracúvam zvuk videa… ${Math.min(100, Math.round(t / duration * 100))} %`, 0.05 + 0.3 * Math.min(1, t / duration));
      }
    });
    p.stderr.on('data', d => { err += d; if (err.length > 4000) err = err.slice(-4000); });
    p.on('error', reject);
    p.on('close', code => code === 0 ? resolve() : reject(new Error('Spracovanie zvuku zlyhalo: ' + err.trim().split('\n').pop())));
  });
}

async function groqPart(file, key, language, prompt) {
  for (let attempt = 0; ; attempt++) {
    const form = new FormData();
    form.append('file', new Blob([fs.readFileSync(file)], { type: 'audio/ogg' }), 'part.ogg');
    form.append('model', 'whisper-large-v3-turbo');
    form.append('response_format', 'verbose_json');
    form.append('timestamp_granularities[]', 'segment');
    form.append('temperature', '0');
    if (language) form.append('language', language);
    if (prompt) form.append('prompt', prompt.slice(-600));
    let r;
    try {
      r = await fetch(GROQ_BASE + '/v1/audio/transcriptions', { method: 'POST', headers: { Authorization: 'Bearer ' + key }, body: form, signal: AbortSignal.timeout(300000) });
    } catch (e) {
      if (attempt < 3) { await new Promise(res => setTimeout(res, 5000)); continue; }
      throw new Error('Groq: bez spojenia (' + e.message + ').');
    }
    const body = await r.json().catch(() => ({}));
    if (r.status === 429 || r.status >= 500) {
      if (attempt < 6) { aiSend(r.status === 429 ? 'Groq: dosiahnutý bezplatný limit – čakám a skúsim znova…' : 'Groq je preťažený – skúsim znova…', -1); await new Promise(res => setTimeout(res, r.status === 429 ? 30000 : 8000)); continue; }
      throw new Error(r.status === 429 ? 'Groq: vyčerpaný bezplatný limit (za hodinu / deň). Skúste neskôr.' : 'Groq je nedostupný (HTTP ' + r.status + ').');
    }
    if (!r.ok) {
      const msg = (body.error && body.error.message) || 'HTTP ' + r.status;
      log('AI prepis', 'Groq → ' + r.status + ' ' + msg);
      throw new Error(r.status === 401 ? 'Neplatný Groq API kľúč – skontrolujte ho v Nastaveniach.' : 'Groq: ' + msg);
    }
    return (body.segments || [])
      .filter(s => s && typeof s.text === 'string' && s.text.trim() && !(s.no_speech_prob > 0.6 && s.avg_logprob < -0.8))
      .map(s => ({ start: Number(s.start) || 0, end: Number(s.end) || 0, text: s.text.trim() }));
  }
}

async function aiTranscribe(ref, language) {
  const key = groqKey();
  if (!key) return { ok: false, error: 'Chýba Groq API kľúč. Zadajte ho v ☰ → Nastavenia – je zadarmo na console.groq.com.' };
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'vv-ai-'));
  try {
    aiSend('Zisťujem súbor videa…', 0.02);
    const { url, duration } = await aiMediaURL(ref);
    aiSend('Spracúvam zvuk videa…', 0.05);
    await runFfmpeg(['-hide_banner', '-nostats', '-loglevel', 'error', '-progress', 'pipe:1', '-y', '-i', url, '-vn', '-ac', '1', '-ar', '16000',
      '-c:a', 'libopus', '-b:a', '24k', '-f', 'segment', '-segment_time', String(AI_CHUNK), '-reset_timestamps', '1',
      path.join(work, 'part%03d.ogg')], duration);
    const parts = fs.readdirSync(work).filter(f => f.endsWith('.ogg')).sort();
    if (!parts.length) throw new Error('Video nemá zvukovú stopu.');
    const all = [];
    let prompt = '';
    for (let i = 0; i < parts.length; i++) {
      aiSend(`AI prepisuje (časť ${i + 1} z ${parts.length})…`, 0.35 + 0.65 * i / parts.length);
      const segs = await groqPart(path.join(work, parts[i]), key, language, prompt);
      for (const s of segs) all.push({ start: s.start + i * AI_CHUNK, end: s.end + i * AI_CHUNK, text: s.text });
      prompt = segs.map(s => s.text).join(' ');
    }
    aiSend('Hotovo', 1);
    return { ok: true, cues: all };
  } catch (e) {
    log('AI prepis', e.message);
    return { ok: false, error: e.message };
  } finally {
    fs.rm(work, { recursive: true, force: true }, () => {});
  }
}
ipcMain.handle('ai-transcribe', (e, ref, language) => aiTranscribe(ref, language));

// ---------- AI zhrnutie (Groq Llama) ----------
const SUM_MODELS = ['llama-3.3-70b-versatile', 'openai/gpt-oss-120b', 'llama-3.1-8b-instant'];
let sumModel = 0;
function sumSend(text) { if (win && !win.isDestroyed()) win.webContents.send('summary-progress', text); }
const fmtT = t => { t = Math.max(0, Math.floor(t)); const h = Math.floor(t / 3600), m = Math.floor(t % 3600 / 60), s = t % 60;
  return h ? `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}` : `${m}:${String(s).padStart(2, '0')}`; };

async function groqChat(key, system, user, maxTokens) {
  let modelTries = 0;
  for (let attempt = 0; ; attempt++) {
    const model = SUM_MODELS[sumModel % SUM_MODELS.length];
    let r;
    try {
      r = await fetch(GROQ_BASE + '/v1/chat/completions', { method: 'POST', signal: AbortSignal.timeout(180000),
        headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
        body: JSON.stringify({ model, temperature: 0.3, max_tokens: maxTokens, messages: [{ role: 'system', content: system }, { role: 'user', content: user }] }) });
    } catch (e) {
      if (attempt < 3) { await new Promise(res => setTimeout(res, 4000)); continue; }
      throw new Error('Groq: bez spojenia (' + e.message + ').');
    }
    const body = await r.json().catch(() => ({}));
    const msg = (body.error && body.error.message) || 'HTTP ' + r.status;
    if (r.status === 429 || r.status === 413 || r.status >= 500) {
      if (attempt < 8) {
        const wait = Math.min(60, Math.max(2, Number(r.headers.get('retry-after')) || (r.status === 429 ? 20 : 8)));
        sumSend(`Groq: bezplatný limit – čakám ${Math.round(wait)} s a pokračujem…`);
        await new Promise(res => setTimeout(res, wait * 1000)); continue;
      }
      throw new Error('Groq: vyčerpaný bezplatný limit. Skúste o chvíľu.');
    }
    if ((r.status === 404 || (r.status === 400 && /model/i.test(msg))) && modelTries < SUM_MODELS.length - 1) { sumModel++; modelTries++; continue; }
    const text = body.choices && body.choices[0] && body.choices[0].message && body.choices[0].message.content;
    if (!r.ok || typeof text !== 'string') {
      log('AI zhrnutie', 'Groq → ' + r.status + ' ' + msg);
      throw new Error(r.status === 401 ? 'Neplatný Groq API kľúč – skontrolujte ho v Nastaveniach.' : 'Groq: ' + msg);
    }
    return text;
  }
}

async function aiSummarize(cues, title, language) {
  const key = groqKey();
  if (!key) return { ok: false, error: 'Chýba Groq API kľúč. Zadajte ho v ☰ → Nastavenia – je zadarmo na console.groq.com.' };
  try {
    const chunks = []; let cur = '';
    for (const c of cues || []) {
      const l = `[${fmtT(c.start)}] ${c.text}`;
      if (cur.length + l.length > 11000 && cur) { chunks.push(cur); cur = ''; }
      cur += l + '\n';
    }
    if (cur) chunks.push(cur);
    if (!chunks.length) throw new Error('Prepis je prázdny.');
    const system = 'Si skúsený televízny dramaturg a strihač. Analyzuješ prepis videa s časmi vo formáte [m:ss] alebo [h:mm:ss]. Píšeš vecne, stručne a presne. Nikdy si nevymýšľaj obsah ani časy, ktoré v prepise nie sú.';
    let material = chunks[0];
    if (chunks.length > 1) {
      const notes = [];
      for (let i = 0; i < chunks.length; i++) {
        sumSend(`AI číta prepis (časť ${i + 1} z ${chunks.length})…`);
        notes.push(await groqChat(key, system, `Toto je časť ${i + 1} z ${chunks.length} prepisu videa. Vypíš 6 až 12 najdôležitejších momentov tejto časti, každý na nový riadok vo formáte „- [čas] opis“ (jazyk: ${language}). Časy preber presne z prepisu.\n\nPREPIS:\n${chunks[i]}`, 900));
      }
      material = notes.join('\n');
    }
    sumSend('AI píše zhrnutie…');
    const prompt = `Video: „${title}“
Napíš analýzu videa v jazyku: ${language}.
Použi presne tento formát (nadpisy veľkými písmenami, bez hviezdičiek a bez markdownu):

ZHRNUTIE
3 až 6 viet o čom je video, kto v ňom vystupuje a ako sa dej vyvíja.

KĽÚČOVÉ MOMENTY
- [čas] stručný opis dôležitého momentu (8 až 15 bodov, chronologicky)

KAPITOLY
- [čas] názov kapitoly (4 až 10 kapitol, chronologicky)

POSTAVY A TÉMY
- meno alebo téma – krátky opis

Časy preber presne z podkladu.

PODKLAD:
${material}`;
    const text = await groqChat(key, system, prompt, 2000);
    return { ok: true, text: text.replace(/\*\*/g, '').replace(/##/g, '').trim() };
  } catch (e) {
    log('AI zhrnutie', e.message);
    return { ok: false, error: e.message };
  }
}
ipcMain.handle('ai-summarize', (e, cues, title, language) => aiSummarize(cues, title, language));

// ---------- Preklad ----------
// Zabudovaný Groq kľúč aplikácie (vlastný kľúč v Nastaveniach má prednosť).
const BUILTIN_GROQ = [9, 43, 30, 11, 17, 54, 40, 52, 106, 12, 21, 3, 57, 108, 42, 19, 98, 59, 3, 108, 56, 2, 50, 62, 3, 28, 105, 56, 35, 62, 29, 13, 62, 106, 21, 17, 17, 107, 20, 25, 40, 10, 54, 51, 59, 63, 60, 18, 104, 9, 25, 52, 5, 49, 41, 61];
function groqKey() { return (settings.groqKey || '').trim() || Buffer.from(BUILTIN_GROQ.slice().reverse().map(b => b ^ 0x5A)).toString('utf8'); }

// Preklad – úplne zadarmo, bez kľúča: Google Prekladač, pri výpadku Lingva Translate (open-source).
async function translate(texts, target) {
  const out = texts.slice();
  try {
    const batches = [];
    let cur = [], chars = 0;
    texts.forEach((t, i) => {
      if (cur.length && (chars + t.length > 1500 || cur.length >= 200)) { batches.push(cur); cur = []; chars = 0; }
      cur.push(i); chars += t.length + 1;
    });
    if (cur.length) batches.push(cur);
    const google = async q => {
      const u = 'https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&dt=t&tl=' + encodeURIComponent(target) + '&q=' + encodeURIComponent(q);
      const r = await fetch(u);
      if (!r.ok) throw new Error('Prekladač HTTP ' + r.status);
      const j = await r.json();
      return (j[0] || []).map(s => s[0]).join('');
    };
    const lingva = async q => {
      for (const h of ['https://lingva.ml', 'https://lingva.lunar.icu', 'https://translate.plausibility.cloud']) {
        try {
          const r = await fetch(`${h}/api/v1/auto/${encodeURIComponent(target)}/${encodeURIComponent(q)}`, { signal: AbortSignal.timeout(20000) });
          if (r.ok) { const j = await r.json(); if (typeof j.translation === 'string') return j.translation; }
        } catch {}
      }
      throw new Error('Prekladač je nedostupný');
    };
    const g = async q => {
      for (let a = 0; a < 3; a++) { try { return await google(q); } catch (e) { if (a < 2) await new Promise(r => setTimeout(r, 1500)); } }
      return lingva(q);
    };
    for (let b = 0; b < batches.length; b++) {
      const idx = batches[b];
      const res = (await g(idx.map(i => texts[i].replace(/\n/g, ' ')).join('\n'))).split('\n').map(s => s.trim());
      if (res.length === idx.length) idx.forEach((i, k) => { out[i] = res[k]; });
      else for (const i of idx) out[i] = (await g(texts[i])).trim();
      if (win) win.webContents.send('translate-progress', (b + 1) / batches.length);
    }
    return { ok: true, texts: out };
  } catch (e) {
    log('Preklad', e.message);
    return { ok: false, error: e.message };
  }
}

// ---------- Štart ----------
if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', (e, argv) => {
    const u = findURL(argv);
    if (u) route(u); else focusWin();
  });
  app.on('open-url', (e, url) => { e.preventDefault(); route(url); });
  app.setAsDefaultProtocolClient('vimeoviewer');

  app.whenReady().then(() => {
    loadSettings();
    // Vystupovať ako bežný Chrome (prihlasovanie cez Google odmieta Electron).
    const ua = session.defaultSession.getUserAgent().replace(/ Electron\/\S+/, '').replace(/ vimeo-viewer\/\S+/i, '');
    session.defaultSession.setUserAgent(ua);
    app.userAgentFallback = ua;
    // Prehrávač vo vnútri aplikácie sa tvári ako vložený na vimeo.com (kvôli obmedzeniam vkladania).
    session.defaultSession.webRequest.onBeforeSendHeaders({ urls: ['*://player.vimeo.com/*'] }, (d, cb) => {
      if (!d.requestHeaders.Referer || d.requestHeaders.Referer.startsWith('file:')) d.requestHeaders.Referer = 'https://vimeo.com/';
      cb({ requestHeaders: d.requestHeaders });
    });
    // Zachytenie adresy titulkov, ktoré si stiahne prehrávač (pre prepis).
    session.defaultSession.webRequest.onCompleted({ urls: ['*://captions.vimeo.com/*', '*://*.vimeo.com/*texttrack*', '*://*.vimeocdn.com/*.vtt*'] }, d => {
      if (d.statusCode < 400) lastTrackURL = d.url;
    });
    createWindow();
    const u = findURL(process.argv);
    if (u) pendingURL = normalize(u);
    setTimeout(() => checkUpdates(false), 5000);
    setInterval(() => checkUpdates(false), 6 * 3600 * 1000);
  });
  app.on('window-all-closed', () => app.quit());
  // Stiahnutá aktualizácia sa nainštaluje pri zatvorení aplikácie.
  app.on('will-quit', () => { installUpdate(false); });
}
