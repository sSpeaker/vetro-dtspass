'use strict';
// Vetro Shard "DTS passthrough": auto-switches the eARC HDMI-RX loopback by what is on screen.
// A detached root watcher (watch.sh) arms the loopback once per boot and flips it per the active source
// (vconf memory/system/source_type + memory/pm/state). The shard starts/stops it and shows status.
// The watcher runs while the RUN token exists; removing it stops the watcher (TV-app sound restored). The watcher
// touches the TV only while the screen is on, so a stop that arrives in standby is carried out after wake.
// The token holds the shard version: a watcher left over from another version sees the mismatch and leaves.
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
    var LOG = ctx.dir + '/dtspass.log';         // watcher + shard write human-readable events here
    var VER = '0';
    try { VER = String(JSON.parse(fs.readFileSync(ctx.dir + '/manifest.json', 'utf8')).version || '0'); } catch (e) { /* keep '0' */ }
    var MARK = 'dtspass-watch-' + VER;          // argv0 of the detached watcher, for the ps guard (per version)
    var UNIT = 'vetro-dtspass-watch-' + VER.replace(/[^A-Za-z0-9]/g, '-');   // transient systemd unit of the watcher

    function slog(line) {
        try {
            var d = new Date(), p = function (n) { return (n < 10 ? '0' : '') + n; };
            fs.appendFileSync(LOG, p(d.getHours()) + ':' + p(d.getMinutes()) + ':' + p(d.getSeconds()) + ' ' + line + '\n');
        } catch (e) { /* dir gone */ }
    }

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
        try { fs.writeFileSync(RUN, VER); } catch (e) { /* dir gone */ }
        var inner;
        try { inner = fs.readFileSync(WATCH, 'utf8'); } catch (e) { return Promise.resolve('no watch.sh'); }
        // The watcher runs as its own transient systemd unit, NOT as a child of the root agent: the agent lives in
        // sdbd's cgroup, which the TV tears down around standby, killing every process started from it (measured
        // 2026-12-09: a setsid watcher was gone after the first wake). Same approach as Vetro's dock and tuner.
        // The script goes in as base64 and is eval'ed, so systemd never sees a '$' or '%' to expand.
        // If systemd-run is missing or refuses, the old detached start is used.
        var args = MARK + ' ' + shq(RUN) + ' ' + shq(CONF) + ' ' + shq(ST) + ' ' + shq(LOG) + ' ' + shq(VER);
        var start = '{ systemd-run --unit=' + UNIT + ' --collect -p StandardOutput=null -p StandardError=null ' +
            '/bin/sh -c \'eval "$(echo \'"$W"\' | base64 -d)"\' ' + args + ' >/dev/null 2>&1 || ' +
            '{ setsid sh -c "$(echo "$W" | base64 -d)" ' + args + ' >/dev/null 2>&1 </dev/null & }; }; echo started';
        var script = 'W=' + b64(inner) + '; if ps -eo args 2>/dev/null | grep -q "[' + MARK.charAt(0) + ']' + MARK.slice(1) + ' "; ' +
            'then echo running; else ' + start + '; fi';
        return exec(script, 10000).then(function (o) { var s = o.trim(); if (s === 'started') slog('watcher start requested'); return s; });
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
    function readLog(maxBytes) {
        try {
            var sz = fs.statSync(LOG).size, from = Math.max(0, sz - (maxBytes || 16384));
            var fd = fs.openSync(LOG, 'r'), b = buf(new Array(sz - from + 1).join(' '), 'utf8');
            fs.readSync(fd, b, 0, sz - from, from); fs.closeSync(fd);
            var s = b.toString('utf8'); if (from > 0) s = s.replace(/^[^\n]*\n/, '');   // drop a partial first line
            return s;
        } catch (e) { return ''; }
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

    // Dashboard tab: Auto-switch toggle, live state, and which HDMI inputs get the loopback.
    var PAGE = '<!doctype html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">' +
        '<style>body{font:15px system-ui,sans-serif;margin:20px;max-width:760px}' +
        'table{border-collapse:collapse;width:100%;margin:8px 0}td,th{padding:6px;border-bottom:1px solid #8884;text-align:left}' +
        'button{padding:6px 12px;margin:4px 4px 4px 0}label{display:block;margin:8px 0}.muted{opacity:.7}.err{color:#d33}.ok{color:#2a2}' +
        '.mono{font-family:ui-monospace,Menlo,monospace;font-size:13px}.on{color:#2a2;font-weight:600}.off{opacity:.7}</style></head><body>' +
        '<h2>DTS passthrough</h2>' +
        '<p class="muted">When a ticked HDMI input is on screen, the TV sends that input\'s raw audio bitstream (DTS, DTS-HD, Dolby) ' +
        'straight to the soundbar over eARC. Anything else (TV apps, other inputs, screen off) keeps the TV\'s own sound.</p>' +
        '<label><input type="checkbox" id="en"> Auto-switch</label>' +
        '<table><tr><th>Now on screen</th><td id="src" class="mono">&hellip;</td></tr>' +
        '<tr><th>Bitstream to soundbar</th><td id="lb">&hellip;</td></tr>' +
        '<tr><th>Watcher</th><td id="w" class="muted">&hellip;</td></tr></table>' +
        '<h3>Inputs</h3><table id="tb"></table>' +
        '<button id="save">Save</button><span id="msg" class="muted"></span>' +
        '<p class="muted">Tested on HDMI 4. Other inputs are not verified yet: tick one, play something with DTS or Dolby on it and check what the soundbar shows.</p>' +
        '<h3>Log</h3><pre id="log" class="mono" style="max-height:320px;overflow:auto;border:1px solid #8884;padding:8px;white-space:pre-wrap"></pre>' +
        '<script>' +
        'function $(i){return document.getElementById(i)}function j(r){return r.json()}' +
        'var C={enabled:false,off:"lpset0",map:{}};' +
        'function name(s){s=+s;if(s>=13&&s<=16)return "HDMI "+(s-12);if(s===0)return "TV tuner";return "TV app / other ("+s+")"}' +
        'function draw(){var h="";for(var n=1;n<=4;n++){var k=String(12+n);' +
        'h+="<tr><td><label style=\\"margin:0\\"><input type=\\"checkbox\\" data-k=\\""+k+"\\""+(C.map[k]?" checked":"")+"> HDMI "+n+"</label></td>"+' +
        '"<td class=\\"muted\\">"+(n===4?"verified":"not tested")+"</td></tr>"}$("tb").innerHTML=h;$("en").checked=!!C.enabled}' +
        'function load(){fetch("config").then(j).then(function(c){C=c;if(!C.map)C.map={};draw()})}' +
        'function poll(){fetch("status").then(j).then(function(d){var s=d.status||{};var now=Date.now()/1000;' +
        'var alive=s.ts&&(now-(+s.ts))<10&&!/stopped/.test(JSON.stringify(s));' +
        '$("src").textContent=s.src?name(s.src):"-";' +
        'var on=s.loopback&&s.loopback!==(C.off||"lpset0")&&s.loopback!=="off";' +
        '$("lb").innerHTML=on?"<span class=on>on</span>":"<span class=off>off</span>";' +
        '$("w").textContent=d.cfg&&d.cfg.enabled?(alive?"running":"starting\\u2026"):"off"}).catch(function(){})}' +
        '$("save").onclick=function(){var m={};var bs=document.querySelectorAll("#tb input");for(var i=0;i<bs.length;i++)if(bs[i].checked)m[bs[i].getAttribute("data-k")]="lpset1";' +
        '$("msg").textContent=" saving\\u2026";fetch("config",{method:"POST",headers:{"Content-Type":"application/json"},' +
        'body:JSON.stringify({enabled:$("en").checked,off:C.off||"lpset0",map:m})}).then(j).then(function(r){' +
        'if(r.ok){C=r.cfg;$("msg").textContent=" saved";draw();poll()}else $("msg").textContent=" "+(r.note||"failed")})};' +
        'function plog(){fetch("log").then(j).then(function(d){var e=$("log"),b=e.scrollTop+e.clientHeight>=e.scrollHeight-4;' +
        'e.textContent=d.log||"(empty)";if(b)e.scrollTop=e.scrollHeight}).catch(function(){})}' +
        'load();poll();plog();setInterval(poll,2000);setInterval(plog,2000);' +
        '</script></body></html>';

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
        // GET ui | GET config | GET status | GET log | POST config {enabled, off, map}
        route: function (req, res, sub) {
            if (sub === 'ui' && req.method === 'GET') {
                res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
                res.end(PAGE); return true;
            }
            if (sub === 'config' && req.method === 'GET') { load(); jsonRes(res, cfg); return true; }
            if (sub === 'status' && req.method === 'GET') { load(); jsonRes(res, { cfg: cfg, status: status() }); return true; }
            if (sub === 'log' && req.method === 'GET') { jsonRes(res, { log: readLog(16384) }); return true; }
            if (sub === 'config' && req.method === 'POST') {
                var body = '';
                req.on('data', function (d) { body += d; });
                req.on('end', function () {
                    try {
                        var b = JSON.parse(body || '{}');
                        load();
                        var was = cfg.enabled;
                        if (typeof b.enabled === 'boolean') cfg.enabled = b.enabled;
                        if (typeof b.off === 'string' && b.off) cfg.off = b.off;
                        if (b.map && typeof b.map === 'object') cfg.map = b.map;
                        save();
                        slog('config: auto-switch ' + (cfg.enabled ? 'ON' : 'OFF') + ', inputs ' + mapSummary());
                        if (was && !cfg.enabled) slog('disabled by user');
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
