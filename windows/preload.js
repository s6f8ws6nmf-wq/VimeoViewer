'use strict';
const { contextBridge, ipcRenderer } = require('electron');

const inv = (ch, ...a) => ipcRenderer.invoke(ch, ...a);

contextBridge.exposeInMainWorld('vv', {
  api: (method, path, body) => inv('api', method, path, body),
  resetSession: () => inv('reset-session'),
  login: () => inv('login'),
  logout: () => inv('logout'),
  playerTracks: ref => inv('player-tracks', ref),
  fetchText: url => inv('fetch-text', url),
  lastTrackURL: () => inv('last-track-url'),
  openExternal: url => inv('open-external', url),
  openBrowse: url => inv('open-browse', url),
  route: url => inv('route', url),
  copy: text => inv('copy', text),
  chooseFiles: opts => inv('choose-files', opts),
  readFile: file => inv('read-file', file),
  writeTemp: (name, text) => inv('write-temp', name, text),
  saveText: (name, text) => inv('save-text', name, text),
  upload: opts => inv('upload', opts),
  download: (url, name) => inv('download', url, name),
  transferCancel: id => inv('transfer-cancel', id),
  transferShow: file => inv('transfer-show', file),
  transfersClear: () => inv('transfers-clear'),
  uploadSubtitles: (ref, file, lang, kind, name) => inv('upload-subtitles', ref, file, lang, kind, name),
  translate: (texts, target) => inv('translate', texts, target),
  settingsGet: () => inv('settings-get'),
  settingsSet: patch => inv('settings-set', patch),
  diag: () => inv('diag'),
  diagLog: (src, msg) => inv('diag-log', src, msg),
  diagClear: () => inv('diag-clear'),
  emailDeveloper: withLog => inv('email-developer', withLog),
  checkUpdates: () => inv('check-updates'),
  defaultBrowserStatus: () => inv('default-browser-status'),
  makeDefaultBrowser: () => inv('make-default-browser'),
  appInfo: () => inv('app-info'),
  menu: items => inv('menu', items),
  aiTranscribe: (ref, lang) => inv('ai-transcribe', ref, lang),
  aiSummarize: (cues, title, lang) => inv('ai-summarize', cues, title, lang),
  updateRestart: () => inv('update-restart'),
  accountsList: () => inv('accounts-list'),
  accountSave: name => inv('account-save', name),
  accountSwitch: id => inv('account-switch', id),
  accountAdd: () => inv('account-add'),
  accountRemove: id => inv('account-remove', id),
  accountApi: (id, method, path, body) => inv('account-api', id, method, path, body),
  on: (channel, cb) => {
    const ok = ['open-video', 'transfers', 'upload-finished', 'translate-progress', 'ai-progress', 'summary-progress', 'update-progress', 'update-ready'];
    if (ok.includes(channel)) ipcRenderer.on(channel, (e, ...a) => cb(...a));
  },
});
