/**
 * Rounds the Hz to a whole number for grouping while `exact` keeps the reported rate for the apply string, or returns null when it is not WxH@HZHz.
 */
function parseMode(raw) {
    var m = raw.match(/^(\d+)x(\d+)@([\d.]+)Hz$/);
    if (!m)
        return null;
    return {
        w: parseInt(m[1], 10),
        h: parseInt(m[2], 10),
        hz: Math.round(parseFloat(m[3])),
        exact: m[3],
        raw: raw
    };
}

/**
 * Rounds refresh like a mode's Hz so the current mode matches an entry in its list, dropping modes that do not parse. Feed it `hyprctl monitors all -j` so disabled screens are listed too.
 */
function parse(jsonText) {
    var data;
    try {
        data = JSON.parse(jsonText);
    } catch (e) {
        return [];
    }
    if (!Array.isArray(data))
        return [];

    return data.map(function (mon) {
        var modes = (mon.availableModes || [])
            .map(parseMode)
            .filter(function (m) { return m !== null; });
        var hw = mon.hardwareDetails || {};
        var fmt = String(mon.currentFormat || "");
        return {
            name: mon.name,
            description: mon.description || "",
            width: mon.width,
            height: mon.height,
            refresh: Math.round(mon.refreshRate),
            refreshExact: mon.refreshRate,
            scale: mon.scale,
            x: mon.x,
            y: mon.y,
            transform: mon.transform || 0,
            tenBit: /2101010|30$/.test(fmt),
            vrrActive: mon.vrr === true,
            cm: mon.colorManagementPreset || "",
            sdrBrightness: mon.sdrBrightness,
            sdrSaturation: mon.sdrSaturation,
            sdrMinLuminance: mon.sdrMinLuminance,
            sdrMaxLuminance: mon.sdrMaxLuminance,
            mirrorOf: mon.mirrorOf && mon.mirrorOf !== "none" ? mon.mirrorOf : "",
            disabled: mon.disabled === true,
            hdrCapable: hw.hdr === true,
            wideCapable: hw.bt2020 === true,
            vrrCapable: hw.vrrCapable === true,
            modes: modes
        };
    });
}

/**
 * Size a screen takes on the desktop: rotated a quarter turn (odd transforms) it swaps width and height, then scale shrinks it.
 */
function logicalSize(w, h, scale, transform) {
    var turned = (transform || 0) % 2 === 1;
    var s = scale > 0 ? scale : 1;
    return {
        w: Math.round((turned ? h : w) / s),
        h: Math.round((turned ? w : h) / s)
    };
}

/**
 * The scale Hyprland really uses when asked for `scale`: it works in steps of 1/120 and takes the nearest one that leaves
 * whole pixels both ways. Asked for another, it warns at every reload and falls back to this.
 */
function fitScale(w, h, scale) {
    var whole = function (n) {
        return n > 0 && (w * 120) % n === 0 && (h * 120) % n === 0;
    };
    var want = Math.round(scale * 120);
    for (var i = 0; i <= 90; i++) {
        if (whole(want + i))
            return (want + i) / 120;
        if (whole(want - i))
            return (want - i) / 120;
    }
    return scale;
}

/**
 * Finds the `hl.monitor({ ... })` block whose output is `output`: `{ start, end }` with end on the closing `})`, or null.
 */
function findBlock(luaText, output) {
    var outRe = new RegExp('output\\s*=\\s*"' + escapeRe(output) + '"');
    var outMatch = outRe.exec(luaText);
    if (!outMatch)
        return null;
    var start = luaText.lastIndexOf("hl.monitor({", outMatch.index);
    var end = luaText.indexOf("})", outMatch.index);
    if (start === -1 || end === -1)
        return null;
    return { start: start, end: end };
}

/**
 * Reads every `name = value` in the block for `output` into a plain object (strings unquoted, numbers and booleans typed), or null when there is no block.
 */
function readMonitor(luaText, output) {
    var b = findBlock(luaText, output);
    if (!b)
        return null;
    var body = luaText.slice(b.start + "hl.monitor({".length, b.end);
    var re = /([A-Za-z_][A-Za-z0-9_]*)\s*=\s*("[^"]*"|[^,}\n]+)/g;
    var out = {};
    var m;
    while ((m = re.exec(body)) !== null)
        out[m[1]] = luaValue(m[2].trim());
    return out;
}

function luaValue(s) {
    if (s.charAt(0) === '"')
        return s.slice(1, -1);
    if (s === "true")
        return true;
    if (s === "false")
        return false;
    var n = Number(s);
    return isNaN(n) ? s : n;
}

function luaLiteral(v) {
    if (typeof v === "boolean" || typeof v === "number")
        return String(v);
    return '"' + String(v).replace(/\\/g, "\\\\").replace(/"/g, '\\"') + '"';
}

/**
 * Sets fields in the block for `output`: a value replaces or adds the field, null removes it, and anything not named stays byte-identical. Adds follow the block's own layout (one line or one field per line). An output with no block gets a new one appended.
 */
function setFields(luaText, output, fields) {
    var b = findBlock(luaText, output);
    if (!b)
        return appendBlock(luaText, output, fields);

    var block = luaText.slice(b.start, b.end);
    var multiline = block.indexOf("\n") !== -1;
    var names = Object.keys(fields);
    for (var i = 0; i < names.length; i++) {
        var name = names[i];
        var v = fields[name];
        var re = new RegExp("(\\b" + name + "\\s*=\\s*)(\"[^\"]*\"|[^,}\\s]*)");
        if (re.test(block)) {
            if (v === null || v === undefined)
                block = removeField(block, name, multiline);
            else
                block = block.replace(re, function (all, head) { return head + luaLiteral(v); });
        } else if (v !== null && v !== undefined) {
            block = addField(block, name, luaLiteral(v), multiline);
        }
    }
    return { text: luaText.slice(0, b.start) + block + luaText.slice(b.end), ok: true, error: "" };
}

function removeField(block, name, multiline) {
    if (multiline) {
        var lineRe = new RegExp("\\n[ \\t]*" + name + "\\s*=\\s*(\"[^\"]*\"|[^,}\\s]*),?[ \\t]*(?=\\n)");
        if (lineRe.test(block))
            return block.replace(lineRe, "");
    }
    var inlineRe = new RegExp(",\\s*\\b" + name + "\\s*=\\s*(\"[^\"]*\"|[^,}\\s]*)");
    if (inlineRe.test(block))
        return block.replace(inlineRe, "");
    var leadRe = new RegExp("\\b" + name + "\\s*=\\s*(\"[^\"]*\"|[^,}\\s]*)\\s*,\\s*");
    return block.replace(leadRe, "");
}

/** `block` ends just before the closing `})`. */
function addField(block, name, literal, multiline) {
    if (multiline) {
        var trimmed = block.replace(/\s*$/, "");
        var sep = trimmed.charAt(trimmed.length - 1) === "," ? "" : ",";
        var pad = (name + "        ").slice(0, Math.max(name.length, 8));
        return trimmed + sep + "\n    " + pad + " = " + literal + ",\n";
    }
    var t = block.replace(/\s*$/, "");
    var comma = t.charAt(t.length - 1) === "," ? " " : ", ";
    return t + comma + name + " = " + literal + " ";
}

function appendBlock(luaText, output, fields) {
    var text = luaText;
    if (text.length > 0 && text.charAt(text.length - 1) !== "\n")
        text += "\n";
    var parts = ['output = "' + output + '"'];
    var names = Object.keys(fields);
    for (var i = 0; i < names.length; i++)
        if (fields[names[i]] !== null && fields[names[i]] !== undefined)
            parts.push(names[i] + " = " + luaLiteral(fields[names[i]]));
    text += "hl.monitor({ " + parts.join(", ") + " })\n";
    return { text: text, ok: true, error: "" };
}

/**
 * One-line `hl.monitor({...})` for `hyprctl eval`, fields in the given order and null ones left out; Hyprland treats a left-out field as its default.
 */
function spec(output, fields) {
    var parts = ['output = "' + output + '"'];
    var names = Object.keys(fields);
    for (var i = 0; i < names.length; i++)
        if (names[i] !== "output" && fields[names[i]] !== null && fields[names[i]] !== undefined)
            parts.push(names[i] + " = " + luaLiteral(fields[names[i]]));
    return "hl.monitor({ " + parts.join(", ") + " })";
}

/** Old name kept for callers that only touch mode, position and scale. */
function setMonitor(luaText, output, mode, position, scale) {
    return setFields(luaText, output, { mode: mode, position: position, scale: scale });
}

function appendMonitor(luaText, output, mode, position, scale) {
    return appendBlock(luaText, output, { mode: mode, position: position, scale: scale });
}

function overlaps(a, b) {
    return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
}

/**
 * Where a dragged screen `r` ({x, y, w, h}) lands: flush against the nearest side of one of `others`, sharing at least a strip of that edge so the cursor can cross, and pulled onto a matching edge or centre when within `thr`. Spots that would overlap another screen are skipped; with no other screens it stays where it is.
 */
function snapPosition(r, others, thr) {
    if (!others || others.length === 0)
        return { x: Math.round(r.x), y: Math.round(r.y) };
    var best = null;
    var bestD = Infinity;

    function alignAxis(pos, size, oPos, oSize) {
        var minShare = Math.max(1, Math.round(Math.min(size, oSize) * 0.1));
        var lo = oPos - size + minShare;
        var hi = oPos + oSize - minShare;
        var v = Math.max(lo, Math.min(hi, pos));
        var marks = [oPos, oPos + oSize - size, oPos + (oSize - size) / 2];
        var snapped = v;
        var near = thr;
        for (var i = 0; i < marks.length; i++) {
            var m = Math.max(lo, Math.min(hi, marks[i]));
            var d = Math.abs(v - m);
            if (d <= near) {
                near = d;
                snapped = m;
            }
        }
        return Math.round(snapped);
    }

    for (var i = 0; i < others.length; i++) {
        var o = others[i];
        var cands = [
            { x: o.x - r.w, y: alignAxis(r.y, r.h, o.y, o.h) },
            { x: o.x + o.w, y: alignAxis(r.y, r.h, o.y, o.h) },
            { x: alignAxis(r.x, r.w, o.x, o.w), y: o.y - r.h },
            { x: alignAxis(r.x, r.w, o.x, o.w), y: o.y + o.h }
        ];
        for (var c = 0; c < cands.length; c++) {
            var p = { x: Math.round(cands[c].x), y: Math.round(cands[c].y), w: r.w, h: r.h };
            var clash = false;
            for (var j = 0; j < others.length; j++)
                if (overlaps(p, others[j])) {
                    clash = true;
                    break;
                }
            if (clash)
                continue;
            var d = Math.hypot(p.x - r.x, p.y - r.y);
            if (d < bestD) {
                bestD = d;
                best = { x: p.x, y: p.y };
            }
        }
    }
    return best || { x: Math.round(r.x), y: Math.round(r.y) };
}

/**
 * Takes a quoted value whole so a comma inside the quotes is not read as the field end.
 */
function replaceField(block, name, value) {
    var re = new RegExp("(\\b" + name + "\\s*=\\s*)(\"[^\"]*\"|[^,}\\s]*)");
    if (!re.test(block))
        return { text: block, ok: false };
    return { text: block.replace(re, "$1" + value), ok: true };
}

function escapeRe(s) {
    return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

/**
 * Points the loop covering workspace 1 at `mainName` and the other at `otherName`, returning each loop's range so the caller can move live workspaces, and ok false unless exactly two loops exist.
 */
function setWorkspaceLoops(luaText, mainName, otherName) {
    var re = /(for\s+i\s*=\s*(\d+)\s*,\s*(\d+)\s+do\s*\n\s*hl\.workspace_rule\(\{[^}]*monitor\s*=\s*")([^"]+)(")/g;
    var hits = [];
    var m;
    while ((m = re.exec(luaText)) !== null)
        hits.push({ start: m.index + m[1].length, end: m.index + m[1].length + m[4].length,
            from: parseInt(m[2], 10), to: parseInt(m[3], 10) });
    if (hits.length !== 2)
        return { text: luaText, ok: false, error: "expected 2 workspace_rule loops, found " + hits.length };
    var firstIsMain = hits[0].from <= 1 && hits[0].to >= 1;
    var mainHit = firstIsMain ? hits[0] : hits[1];
    var otherHit = firstIsMain ? hits[1] : hits[0];
    var edits = [
        { start: mainHit.start, end: mainHit.end, name: mainName },
        { start: otherHit.start, end: otherHit.end, name: otherName }
    ].sort(function (a, b) { return b.start - a.start; });
    var text = luaText;
    for (var i = 0; i < edits.length; i++)
        text = text.slice(0, edits[i].start) + edits[i].name + text.slice(edits[i].end);
    return { text: text, ok: true, error: "",
        mainRange: [mainHit.from, mainHit.to], otherRange: [otherHit.from, otherHit.to] };
}

/** Lua field names the Display page manages; anything else in a block (icc, reserved...) rides along untouched. */
var MANAGED = ["mode", "position", "scale", "transform", "bitdepth", "vrr", "cm", "sdrbrightness", "sdrsaturation",
    "sdr_min_luminance", "sdr_max_luminance", "min_luminance", "max_luminance", "max_avg_luminance", "mirror", "disabled"];

/** The reported rate string for w×h at the rounded `hz`, so a written mode matches what the screen offers. */
function exactRate(mon, w, h, hz) {
    for (var i = 0; i < mon.modes.length; i++) {
        var m = mon.modes[i];
        if (m.w === w && m.h === h && m.hz === hz)
            return m.exact;
    }
    return (Math.round((mon.refreshExact || hz) * 1000) / 1000).toString();
}

function pick(lua, name) {
    return lua && lua[name] !== undefined && lua[name] !== "" ? lua[name] : null;
}

/**
 * Editable state for one screen: mode, place, scale and rotation from what is live, the rest from its monitors.lua block (`lua`, may be null) because Hyprland does not report those settings. A disabled screen reports no size, so it starts on its largest mode.
 */
function draftFrom(mon, lua) {
    var w = mon.width, h = mon.height, hz = mon.refresh;
    if (!(w > 0 && h > 0) && mon.modes.length > 0) {
        var big = mon.modes.reduce(function (a, m) { return m.w * m.h > a.w * a.h || (m.w * m.h === a.w * a.h && m.hz > a.hz) ? m : a; });
        w = big.w; h = big.h; hz = big.hz;
    }
    return {
        w: w, h: h, hz: hz, exact: exactRate(mon, w, h, hz),
        x: mon.x, y: mon.y,
        scale: mon.scale > 0 ? mon.scale : 1,
        transform: mon.transform || 0,
        bitdepth: pick(lua, "bitdepth"),
        vrr: pick(lua, "vrr"),
        cm: pick(lua, "cm"),
        sdrbrightness: pick(lua, "sdrbrightness"),
        sdrsaturation: pick(lua, "sdrsaturation"),
        sdr_min_luminance: pick(lua, "sdr_min_luminance"),
        sdr_max_luminance: pick(lua, "sdr_max_luminance"),
        min_luminance: pick(lua, "min_luminance"),
        max_luminance: pick(lua, "max_luminance"),
        max_avg_luminance: pick(lua, "max_avg_luminance"),
        mirror: mon.mirrorOf || pick(lua, "mirror"),
        disabled: mon.disabled === true || pick(lua, "disabled") === true
    };
}

/** A draft as monitors.lua fields; unset ones are null so writing them removes the field. */
function luaFields(d) {
    return {
        mode: d.w + "x" + d.h + "@" + d.exact,
        position: d.x + "x" + d.y,
        scale: d.scale,
        transform: d.transform,
        bitdepth: d.bitdepth,
        vrr: d.vrr,
        cm: d.cm,
        sdrbrightness: d.sdrbrightness,
        sdrsaturation: d.sdrsaturation,
        sdr_min_luminance: d.sdr_min_luminance,
        sdr_max_luminance: d.sdr_max_luminance,
        min_luminance: d.min_luminance,
        max_luminance: d.max_luminance,
        max_avg_luminance: d.max_avg_luminance,
        mirror: d.mirror || null,
        disabled: d.disabled ? true : null
    };
}

/** Only the fields that differ between two drafts, null meaning remove. */
function diffFields(base, draft) {
    var a = luaFields(base), b = luaFields(draft), out = {};
    for (var i = 0; i < MANAGED.length; i++) {
        var k = MANAGED[i];
        var av = a[k] === undefined ? null : a[k];
        var bv = b[k] === undefined ? null : b[k];
        if (av !== bv)
            out[k] = bv;
    }
    return out;
}

/** The whole `hl.monitor` call for a draft: the block's other fields first, then the managed ones, so an eval of it leaves nothing at a surprise default. */
function fullSpec(output, lua, d) {
    var f = {};
    var keys = lua ? Object.keys(lua) : [];
    for (var i = 0; i < keys.length; i++)
        if (keys[i] !== "output" && MANAGED.indexOf(keys[i]) === -1)
            f[keys[i]] = lua[keys[i]];
    var m = luaFields(d);
    for (var j = 0; j < MANAGED.length; j++)
        f[MANAGED[j]] = m[MANAGED[j]];
    return spec(output, f);
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = { parseMode, parse, logicalSize, fitScale, readMonitor, setFields, spec, setMonitor, appendMonitor,
        snapPosition, replaceField, setWorkspaceLoops, exactRate, draftFrom, luaFields, diffFields, fullSpec };
}
