'use strict';
// Vetro Shard "DTS passthrough": auto-switches the eARC HDMI-RX loopback by what is on screen.
// A detached root watcher (watch.sh) arms the loopback once per boot and flips it per the active source
// (vconf memory/system/source_type + memory/pm/state). The shard starts/stops it and shows status.
// The watcher runs while the RUN token exists; removing it stops the watcher (TV-app sound restored).
// Plain ES5: Vetro's host runs on Node 4.x on older TVs. Firmware T-PTMCDEUC-2220.4 only (modules self-guard).
var fs = require('fs');

function buf(s, enc) {
    return (typeof Buffer.from === 'function' && Buffer.from !== Uint8Array.from) ? Buffer.from(s, enc) : new Buffer(s, enc);
}
function b64(s) { return buf(s, 'utf8').toString('base64'); }
function shq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

module.exports = function (ctx) {
    var WATCH = ctx.dir + '/watch.sh';          // script source shipped with the plugin
    var RUN = ctx.dir + '/dtspass.run';         // token: watcher runs while this exists
    var CONF = ctx.dir + '/dtspass.conf';       // source_type -> module map for the watcher
    var ST = ctx.dir + '/dtspass.status';       // watcher writes status here
    var MARK = 'dtspass-watch';                 // argv0 of the detached watcher, for the ps guard

    var cfg = { enabled: false, off: 'lpset0', map: {} };

    function load() {
        var c = ctx.config.get() || {};
        cfg = {
            enabled: c.enabled === true,
            off: typeof c.off === 'string' && c.off ? c.off : 'lpset0',
            map: (c.map && typeof c.map === 'object') ? c.map : {}
        };
    }
    function save() {
        var c = ctx.config.get() || {};
        c.enabled = cfg.enabled; c.off = cfg.off; c.map = cfg.map;
        ctx.config.set(c);
    }
    function exec(script, ms) {
        return ctx.execute('echo ' + b64(script) + ' | base64 -d | sh', ms || 10000)
            .then(function (r) { return String((r && r.stdout) || ''); });
    }

    function writeConf() {
        var lines = ['off ' + cfg.off];
        Object.keys(cfg.map).forEach(function (k) {
            if (/^-?\d+$/.test(k) && cfg.map[k]) lines.push('map ' + k + ' ' + cfg.map[k]);
        });
        try { fs.writeFileSync(CONF, lines.join('\n') + '\n'); } catch (e) { /* dir gone */ }
    }

    // Idempotent: writes the token+config and starts the watcher detached unless one is already running.
    function ensureRunning() {
        writeConf();
        try { fs.writeFileSync(RUN, String(Date.now())); } catch (e) { /* dir gone */ }
        var inner;
        try { inner = fs.readFileSync(WATCH, 'utf8'); } catch (e) { return Promise.resolve('no watch.sh'); }
        var start = 'setsid sh -c "$(echo ' + b64(inner) + ' | base64 -d)" ' + MARK + ' ' +
            shq(RUN) + ' ' + shq(CONF) + ' ' + shq(ST) + ' >/dev/null 2>&1 </dev/null & echo started';
        var script = 'if ps -eo args 2>/dev/null | grep -q "[' + MARK.charAt(0) + ']' + MARK.slice(1) + '"; ' +
            'then echo running; else ' + start + '; fi';
        return exec(script, 10000).then(function (o) { return o.trim(); });
    }
    function stop() {
        try { fs.unlinkSync(RUN); } catch (e) { /* already gone */ }   // watcher exits within its poll interval
    }

    function status() {
        var s = '';
        try { s = fs.readFileSync(ST, 'utf8'); } catch (e) { s = ''; }
        var o = {};
        String(s).replace(/(\w+)=(\S+)/g, function (_, k, v) { o[k] = v; return ''; });
        return o;
    }
    function mapSummary() {
        var ks = Object.keys(cfg.map);
        if (!ks.length) return 'none set';
        return ks.map(function (k) { return k + '->' + cfg.map[k]; }).join(', ');
    }

    function card() {
        load();
        if (cfg.enabled) ensureRunning();
        var st = status();
        var lb = st.loopback || (cfg.enabled ? '?' : 'off');
        return {
            title: 'DTS passthrough',
            rows: [
                { id: 'toggle', label: 'Auto-switch', value: cfg.enabled ? 'on' : 'off' },
                { id: 'state', label: 'Loopback', value: lb },
                { id: 'src', label: 'Source type', value: st.src || '-' },
                { id: 'map', label: 'Map', value: mapSummary() }
            ]
        };
    }
    function cardSelect(rowId) {
        load();
        if (rowId === 'toggle') {
            cfg.enabled = !cfg.enabled; save();
            if (cfg.enabled) return ensureRunning().then(function () { return { ok: true }; });
            stop(); return Promise.resolve({ ok: true });
        }
        return Promise.resolve({ ok: true });
    }

    load();

    function jsonRes(res, r) {
        res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
        res.end(JSON.stringify(r));
    }

    return {
        // Vetro calls start() on enable and on service start / TV boot: restart the watcher if left enabled.
        start: function () { load(); if (cfg.enabled) { try { ensureRunning(); } catch (e) { /* retry on card() */ } } },
        stop: function () { stop(); },
        status: function () { load(); var st = status(); return { watcher: cfg.enabled ? 'on' : 'off', loopback: st.loopback || 'off', source: st.src || '-', map: mapSummary() }; },
        card: card,
        cardSelect: cardSelect,
        // GET config | GET status | POST config {enabled, off, map}
        route: function (req, res, sub) {
            if (sub === 'config' && req.method === 'GET') { load(); jsonRes(res, cfg); return true; }
            if (sub === 'status' && req.method === 'GET') { load(); jsonRes(res, { cfg: cfg, status: status() }); return true; }
            if (sub === 'config' && req.method === 'POST') {
                var body = '';
                req.on('data', function (d) { body += d; });
                req.on('end', function () {
                    try {
                        var b = JSON.parse(body || '{}');
                        load();
                        if (typeof b.enabled === 'boolean') cfg.enabled = b.enabled;
                        if (typeof b.off === 'string' && b.off) cfg.off = b.off;
                        if (b.map && typeof b.map === 'object') cfg.map = b.map;
                        save();
                        (cfg.enabled ? ensureRunning() : Promise.resolve(stop()))
                            .then(function () { jsonRes(res, { ok: true, cfg: cfg }); }, function (e) { jsonRes(res, { ok: false, note: e.message }); });
                    } catch (e) { jsonRes(res, { ok: false, note: 'bad json' }); }
                });
                return true;
            }
            return false;
        }
    };
};
