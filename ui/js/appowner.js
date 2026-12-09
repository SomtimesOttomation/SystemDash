// Which installed app a problem belongs to, and the Repair / Uninstall actions for it.
// A service, startup item or device is tied to an app by its program's folder (the strongest match), else by the app's
// name in it, else by maker. Repair and Uninstall are the only things in SystemDash that change the PC: each one is
// shown, with the exact command, in a confirm dialog every time, and the backend reads the command again itself.
import * as S from './store.js';
import * as bridge from './bridge.js';
import { h } from './util.js';
import { overlay } from './views/settings.js';

const folderOf = (cmd) => {
  let t = String(cmd || '').trim();
  if (!t) return '';
  if (t.startsWith('"')) t = t.slice(1, t.indexOf('"', 1) > 0 ? t.indexOf('"', 1) : undefined);
  else { const m = t.match(/^(.+?\.(exe|dll|sys))\b/i); if (m) t = m[1]; }
  t = t.toLowerCase();
  const i = t.lastIndexOf('\\');
  return /^[a-z]:\\/.test(t) && i > 2 ? t.slice(0, i) : '';
};
const words = (s) => String(s || '').toLowerCase().replace(/\(.*?\)/g, ' ').split(/[^a-z0-9+]+/).filter((w) => w.length >= 3 && !['inc', 'ltd', 'llc', 'corporation', 'corp', 'co', 'the', 'service', 'driver', 'standard'].includes(w));

function itemFor(ref) {
  const [kind, ...rest] = String(ref || '').split(':'); const key = rest.join(':');
  const rows = (id) => (S.result(id)?.sections || []).filter((s) => s.kind === 'table').flatMap((s) => s.rows || []);
  if (kind === 'service') { const r = rows('services').find((x) => x.svc === key); return r ? { kind, name: r.name, path: r.path, maker: '' } : null; }
  if (kind === 'device') { const r = rows('devices').find((x) => x.name === key); return r ? { kind, name: r.name, path: '', maker: r.maker } : null; }
  if (kind === 'startup') { const r = rows('startup').find((x) => x.name === key); return r ? { kind, name: r.name, path: r.command, maker: '' } : null; }
  return null;
}

// -> { app, how } or null
export function ownerOf(ref) {
  const item = itemFor(ref);
  const owners = S.result('apps')?.extra?.owners || [];
  if (!item || !owners.length) return null;
  const dir = folderOf(item.path);
  if (dir) {
    let best = null;
    owners.forEach((o) => (o.folders || []).forEach((f) => { if ((dir === f || dir.startsWith(`${f}\\`)) && (!best || f.length > best.f.length)) best = { app: o, f }; }));
    if (best) return { app: best.app, how: 'matched by its program folder' };
  }
  const iw = new Set(words(item.name));
  const byName = owners.map((o) => ({ o, w: words(o.name) })).filter((x) => x.w.length && x.w.every((w) => iw.has(w))).sort((a, b) => b.w.length - a.w.length)[0];
  if (byName) return { app: byName.o, how: 'matched by name' };
  const mw = words(item.maker)[0];
  if (mw && mw.length >= 4) { const o = owners.find((x) => words(x.publisher)[0] === mw); if (o) return { app: o, how: 'matched by maker (weak)' }; }
  return null;
}

function confirmAction(app, action) {
  overlay((close) => {
    const body = h('div', null, h('p', null, 'Reading the command...'));
    bridge.request('app.plan', { key: app.key, action }).then((plan) => {
      const verb = action === 'repair' ? 'Repair' : 'Uninstall';
      body.replaceChildren(
        h('p', null, `${verb} `, h('b', null, plan.name), '?'),
        h('p', null, h('small', null, 'SystemDash will start this, exactly as the app registered it with Windows:')),
        h('pre', { class: 'cmd' }, plan.command),
        h('p', null, h('small', null, action === 'uninstall'
          ? 'The app\u2019s own uninstaller opens in its own window, where you can still cancel. If it needs admin, Windows asks you; SystemDash never does.'
          : 'The repair runs in the app\u2019s own installer window. If it needs admin, Windows asks you; SystemDash never does.')),
        h('div', { class: 'confirm-row' },
          h('button', { class: 'btn', type: 'button', onclick: close }, 'Cancel'),
          h('button', { class: `btn ${action === 'uninstall' ? 'danger' : 'primary'}`, type: 'button', onclick: async (e) => {
            e.target.disabled = true;
            try { await bridge.request('app.run', { key: app.key, action, confirmed: true }); body.replaceChildren(h('p', null, `${verb} started for `, h('b', null, plan.name), '. Re-check this page when it has finished.'), h('div', { class: 'confirm-row' }, h('button', { class: 'btn primary', type: 'button', onclick: close }, 'Done'))); }
            catch (err) { body.append(h('p', { class: 'warn-text' }, err.message)); e.target.disabled = false; }
          } }, `${verb} ${plan.name}`)));
    }).catch((err) => body.replaceChildren(h('p', { class: 'warn-text' }, err.message), h('div', { class: 'confirm-row' }, h('button', { class: 'btn', type: 'button', onclick: close }, 'Close'))));
    return h('div', null, h('h2', null, action === 'repair' ? 'Repair app' : 'Uninstall app'), body);
  });
}

// The "Belongs to" line with its buttons, under an issue.
export function ownerActions(ref) {
  const own = ownerOf(ref);
  const isService = String(ref).startsWith('service:');
  const paused = S.state.halted;
  const openWin = (page) => (e) => { e.stopPropagation(); bridge.request('open.windows', { page }).catch(() => {}); };
  return h('div', { class: 'owner' },
    own ? h('span', { class: 'owner-name' }, 'Belongs to: ', h('b', null, own.app.name), h('small', null, ` (${own.how})`)) : h('span', { class: 'owner-name muted' }, 'No installed app found for this.'),
    h('span', { class: 'owner-btns' },
      h('button', { class: 'btn sm', type: 'button', onclick: openWin('apps') }, 'Open Installed apps'),
      isService ? h('button', { class: 'btn sm', type: 'button', onclick: openWin('services') }, 'Open Services') : null,
      own && own.app.repair ? h('button', { class: 'btn sm', type: 'button', disabled: paused ? true : null, title: paused ? 'Paused: resume first' : '', onclick: (e) => { e.stopPropagation(); confirmAction(own.app, 'repair'); } }, 'Repair\u2026') : null,
      own && own.app.uninstall ? h('button', { class: 'btn sm danger', type: 'button', disabled: paused ? true : null, title: paused ? 'Paused: resume first' : '', onclick: (e) => { e.stopPropagation(); confirmAction(own.app, 'uninstall'); } }, 'Uninstall\u2026') : null));
}
