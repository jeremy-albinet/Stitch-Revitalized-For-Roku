#!/usr/bin/env node
// Roku Cloud Emulator (RCE) smoke test: boots a virtual Roku on real firmware, sideloads the
// package, drives a short key sequence, reads the BrightScript console and fails on errors.
// Usage:
//   node tools/rce-smoke.js <zip> [--firmware 16.0] [--out out]   run the smoke test
//   node tools/rce-smoke.js --stop-all                            stop every stitch-ci-* device
// Env: RCE_TOKEN (Personal Access Token; falls back to ~/.rce_token), RCE_DEV_PASSWORD (device
// developer password, default "rcesmoke"), RCE_SNAPSHOT (snapshot name to boot from).
//
// One-time setup, because the RCE API cannot do it: the REST API has no "activate device" or
// "enable developer mode" call, and RCE has no device-delete call either. So the test reuses one
// device, "stitch-ci-stb". Boot it once from the RCE web UI, finish activation, click "Dev Mode",
// set the developer password to RCE_DEV_PASSWORD, and save a snapshot named "ci-ready".
// Docs: https://developer.roku.com/dev/docs/rce-api-guide, http://docs.rce.roku.com/
const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const CORE = 'https://api.rce.roku.com';
const DEVICE_NAME = 'stitch-ci-stb';
const MAX_RUNTIME_S = 900; // RCE kills the device itself if this script dies
const ERROR_RE = /BRIGHTSCRIPT: ERROR|runtime error|\bcrash(ed)?\b|backtrace/i;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const token = (
    process.env.RCE_TOKEN ||
    (fs.existsSync(os.homedir() + '/.rce_token') && fs.readFileSync(os.homedir() + '/.rce_token', 'utf8')) ||
    ''
).trim();
const devPassword = process.env.RCE_DEV_PASSWORD || 'rcesmoke';
const auth = { Authorization: `Bearer ${token}` };

async function core(method, p, body) {
    const res = await fetch(CORE + p, {
        method,
        headers: { ...auth, 'Content-Type': 'application/json' },
        body: body ? JSON.stringify(body) : undefined,
    });
    const text = await res.text();
    if (!res.ok) throw new Error(`${method} ${p} -> ${res.status} ${text.slice(0, 200)}`);
    return text ? JSON.parse(text) : null;
}

async function waitStatus(id, want, timeoutS) {
    for (let t = 0; t < timeoutS; t += 3) {
        const d = await core('GET', `/api/v1/devices/${id}`);
        if (d.status === want) return d;
        await sleep(3000);
    }
    throw new Error(`device ${id} did not reach ${want} in ${timeoutS}s`);
}

async function stopAll() {
    for (const d of (await core('GET', '/api/v1/devices')).filter((x) => x.name.startsWith('stitch-ci-'))) {
        if (d.status !== 'shutdown') {
            await core('POST', `/api/v1/devices/${d.id}/stop`).catch((e) => console.log(`WARN ${e.message}`));
            console.log(`stopped device ${d.id} (${d.name})`);
        }
    }
}

// Device API: key presses and the ECP/HTTP proxy.
const deviceApi = (uuid) => {
    const base = `https://device.rce.roku.com/instance/${uuid}`;
    const call = (method, p, opts = {}) => fetch(base + p, { method, headers: { ...auth, ...opts.headers }, body: opts.body });
    return {
        base,
        key: (k) => call('POST', `/api/v0/input/keypress/${k}`),
        ecp: (method, p) => call(method, `/api/v0/ports/8060/http/${p}`).then((r) => r.text().then((t) => [r.status, t])),
        // Port 80 wants HTTP digest (rokudev + dev password) AND our token in X-Authorization.
        async digest(method, p, makeBody) {
            const url = `/api/v0/ports/80/http/${p}`;
            const headers = { 'X-Authorization': auth.Authorization };
            let res = await call(method, url, { headers, body: makeBody && makeBody() });
            if (res.status !== 401) return res;
            const ch = Object.fromEntries([...(res.headers.get('www-authenticate') || '').matchAll(/(\w+)="?([^",]+)"?/g)].map((m) => [m[1], m[2]]));
            // RFC 2617 Digest HA1, not password storage: the Roku dev server on port 80 offers only Digest/MD5.
            const md5 = (s) => crypto.createHash('md5').update(s).digest('hex'); // codeql[js/insufficient-password-hash]
            const nc = '00000001', cnonce = crypto.randomBytes(8).toString('hex');
            const ha1 = md5(`rokudev:${ch.realm}:${devPassword}`);
            const uri = `${new URL(base).pathname}${url}`;
            const resp2 = md5(`${ha1}:${ch.nonce}:${nc}:${cnonce}:auth:${md5(`${method}:${uri}`)}`);
            headers.Authorization = `Digest username="rokudev", realm="${ch.realm}", nonce="${ch.nonce}", uri="${uri}", algorithm=MD5, qop=auth, nc=${nc}, cnonce="${cnonce}", response="${resp2}"${ch.opaque ? `, opaque="${ch.opaque}"` : ''}`;
            return call(method, url, { headers, body: makeBody && makeBody() });
        },
    };
};

// Read-only console over WebSocket (Node's built-in undici WebSocket accepts a headers option).
function openConsole(uuid, lines) {
    const ws = new WebSocket(`wss://device.rce.roku.com/instance/${uuid}/api/v0/ports/8085`, { headers: auth });
    ws.onmessage = async (e) => lines.push(typeof e.data === 'string' ? e.data : await e.data.text());
    ws.onerror = () => lines.push('[console websocket error]');
    return ws;
}

async function run(zip, wantFw, outDir) {
    let id;
    const consoleChunks = [];
    const fails = [];
    // Record the exit code the moment a failure is known, so nothing after it can lose the status.
    const fail = (m) => { fails.push(m); process.exitCode = 1; };
    let ws;
    try {
        const fws = (await core('GET', '/api/v1/firmwareVersions')).filter((f) => f.device_type === 'stb');
        // Newest release build by default; builds marked " P" are the preview of the next release.
        const rank = (f) => f.display_name.match(/v([\d.]+)/)[1].split('.').map(Number).reduce((a, n) => a * 1000 + n, 0);
        const fw = wantFw
            ? fws.find((f) => f.display_name.includes(wantFw))
            : fws.filter((f) => !/ P$/.test(f.display_name)).sort((a, b) => rank(b) - rank(a))[0];
        if (!fw) throw new Error(`no stb firmware matching "${wantFw}"; have ${fws.map((f) => f.display_name).join(', ')}`);

        let dev = (await core('GET', '/api/v1/devices')).find((d) => d.name === DEVICE_NAME);
        dev = dev || (await core('POST', '/api/v1/devices', { name: DEVICE_NAME, device_type: 'stb' }));
        id = dev.id;
        if (dev.status !== 'shutdown') {
            await core('POST', `/api/v1/devices/${id}/stop`);
            await waitStatus(id, 'shutdown', 90);
        }
        const snaps = await core('GET', `/api/v1/devices/${id}/snapshots`);
        const snap = snaps.find((s) => s.name === (process.env.RCE_SNAPSHOT || 'ci-ready')) || snaps.find((s) => s.live) || snaps[0];

        await core('POST', `/api/v1/devices/${id}/start`, { snapshot_id: snap.id, firmware_version_id: fw.firmware_version_id, max_runtime: MAX_RUNTIME_S });
        const running = await waitStatus(id, 'running', 180);
        const api = deviceApi(running.running_device.instance_uuid);
        console.log(`PASS boot: device ${id}, firmware ${fw.display_name}, snapshot "${snap.name}"`);

        for (let i = 0; i < 40; i++) { // input channel comes up a little after "running"
            const r = await fetch(api.base + '/api/v0/input/ready', { headers: auth }).then((x) => x.json()).catch(() => ({}));
            if (r.ready) break;
            await sleep(3000);
        }
        const [, info] = await api.ecp('GET', 'query/device-info');
        if (/<ecp-setting-mode>limited</.test(info)) {
            throw new Error('device not set up (ECP is in Limited mode): do the one-time setup described at the top of tools/rce-smoke.js');
        }

        ws = openConsole(running.running_device.instance_uuid, consoleChunks);
        await sleep(2000);

        const form = () => { const f = new FormData(); f.append('mysubmit', 'Install'); f.append('archive', new Blob([fs.readFileSync(zip)]), path.basename(zip)); return f; };
        const inst = await api.digest('POST', 'plugin_install', form);
        const instText = await inst.text();
        if (!inst.ok || !/Install Success|Identical to previous version/i.test(instText)) {
            throw new Error(`sideload failed (${inst.status}): ${instText.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').slice(0, 300)}`);
        }
        console.log('PASS sideload');

        const [lc] = await api.ecp('POST', 'launch/dev');
        if (lc !== 200) throw new Error(`launch/dev -> ${lc}`);
        await sleep(15000); // Home tab loads
        const [, active] = await api.ecp('GET', 'query/active-app');
        if (!/id="dev"/.test(active)) fail(`dev channel not active after launch: ${active.replace(/\s+/g, ' ')}`);
        else console.log('PASS launch');

        for (const k of ['Down', 'Right', 'Select']) { await api.key(k); await sleep(1500); }
        await sleep(20000); // in the player
        const [, mp] = await api.ecp('GET', 'query/media-player');
        const state = (mp.match(/<player[^>]*state="([^"]+)"/) || [])[1] || 'none';
        const playing = state === 'play' || state === 'buffer' || /Playing|VIDEO_PLAYING/i.test(consoleChunks.join(''));
        console.log(`${playing ? 'INFO' : 'WARN'} playback: media-player state=${state} (not a failure; RCE runs on AWS IPs)`);

        await api.key('Back'); await sleep(1500);
        await api.key('Back'); await sleep(3000);

        fs.mkdirSync(outDir, { recursive: true });
        await api.digest('POST', 'plugin_inspect', () => { const f = new FormData(); f.append('mysubmit', 'Screenshot'); return f; });
        const shot = await api.digest('GET', 'pkgs/dev.jpg');
        const buf = Buffer.from(await shot.arrayBuffer());
        if (shot.ok && buf.length > 1000) { fs.writeFileSync(path.join(outDir, 'rce-screenshot.jpg'), buf); console.log('PASS screenshot'); }
        else console.log(`WARN screenshot unavailable (${shot.status}, ${buf.length} bytes)`);
    } catch (e) {
        fail(e.message || String(e));
    } finally {
        if (ws) ws.close();
        if (id) await core('POST', `/api/v1/devices/${id}/stop`).then(() => console.log(`stopped device ${id}`)).catch((e) => console.log(`WARN stop failed: ${e.message}`));
    }

    const log = consoleChunks.join('');
    fs.mkdirSync(outDir, { recursive: true });
    fs.writeFileSync(path.join(outDir, 'rce-console.log'), log);
    const all = log.split('\n');
    all.forEach((l, i) => {
        if (ERROR_RE.test(l)) {
            fail(`console: ${l.trim()}`);
            console.log(`--- console excerpt around line ${i + 1} ---\n${all.slice(Math.max(0, i - 5), i + 15).join('\n')}\n---`);
        }
    });
    if (fails.length) { fails.forEach((f) => console.log(`FAIL ${f}`)); return; }
    console.log('PASS no BrightScript errors in console');
}

(async () => {
    const args = process.argv.slice(2);
    if (!token) { console.log('FAIL no RCE_TOKEN'); process.exitCode = 1; return; }
    const opt = (n) => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : undefined; };
    if (args.includes('--stop-all')) return stopAll();
    const zip = args.find((a) => a.endsWith('.zip'));
    if (!zip || !fs.existsSync(zip)) { console.log('usage: rce-smoke.js <zip> [--firmware 16.0] [--out dir] | --stop-all'); process.exitCode = 2; return; }
    await run(zip, opt('--firmware'), opt('--out') || 'out');
})().catch((e) => { console.log(`FAIL ${e && e.message || e}`); process.exitCode = 1; });
