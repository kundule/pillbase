function haystacks(e) {
    var parts = [];
    if (e.name) parts.push(String(e.name));
    if (e.genericName) parts.push(String(e.genericName));
    if (e.keywords) for (var i = 0; i < e.keywords.length; i++) parts.push(String(e.keywords[i]));
    return parts;
}

function subsequence(needle, hay) {
    var j = 0;
    for (var i = 0; i < hay.length && j < needle.length; i++)
        if (hay[i] === needle[j]) j++;
    return j === needle.length;
}

function score(e, q) {
    var name = (e.name || "").toLowerCase();
    if (name.indexOf(q) === 0) return 0;
    var fields = haystacks(e);
    var best = 99;
    for (var i = 0; i < fields.length; i++) {
        var f = fields[i].toLowerCase();
        if (f.indexOf(q) !== -1) { best = Math.min(best, 1); continue; }
        if (subsequence(q, f)) best = Math.min(best, 2);
    }
    return best;
}

function uses(usage, e) {
    if (!usage || !e || !e.id) return 0;
    var c = usage[e.id];
    return typeof c === "number" ? c : 0;
}

function rank(entries, query, usage) {
    usage = usage || {};
    var visible = [];
    for (var i = 0; i < entries.length; i++)
        if (!entries[i].noDisplay) visible.push(entries[i]);

    var q = (query || "").trim().toLowerCase();
    if (q.length === 0)
        return visible.slice().sort(function (a, b) {
            var ua = uses(usage, a);
            var ub = uses(usage, b);
            if (ua !== ub) return ub - ua;
            return (a.name || "").toLowerCase().localeCompare((b.name || "").toLowerCase());
        });

    var scored = [];
    for (var k = 0; k < visible.length; k++) {
        var s = score(visible[k], q);
        if (s < 99) scored.push({ e: visible[k], s: s });
    }
    scored.sort(function (a, b) {
        if (a.s !== b.s) return a.s - b.s;
        var ua = uses(usage, a.e);
        var ub = uses(usage, b.e);
        if (ua !== ub) return ub - ua;
        return (a.e.name || "").toLowerCase().localeCompare((b.e.name || "").toLowerCase());
    });
    return scored.map(function (x) { return x.e; });
}

/** Named actions of an app ("New private window"), in the app's own order. */
function actionsOf(e) {
    var out = [];
    var all = e && e.actions ? e.actions : [];
    for (var i = 0; i < all.length; i++)
        if (all[i] && all[i].name) out.push(all[i]);
    return out;
}

/** Actions with every typed word in their or their app's name, and at least one in their own: [{ app, action }]. */
function rankActions(entries, query, usage) {
    var q = (query || "").trim().toLowerCase();
    if (q.length < 3)
        return [];
    var words = q.split(/\s+/);
    var found = [];
    for (var i = 0; i < entries.length; i++) {
        if (entries[i].noDisplay) continue;
        var app = (entries[i].name || "").toLowerCase();
        var actions = actionsOf(entries[i]);
        for (var k = 0; k < actions.length; k++) {
            var name = String(actions[k].name).toLowerCase();
            var own = false, all = true;
            for (var w = 0; w < words.length && all; w++) {
                if (name.indexOf(words[w]) !== -1) own = true;
                else if (app.indexOf(words[w]) === -1) all = false;
            }
            if (own && all) found.push({ app: entries[i], action: actions[k], n: found.length });
        }
    }
    found.sort(function (a, b) { return uses(usage, b.app) - uses(usage, a.app) || a.n - b.n; });
    return found.map(function (x) { return { app: x.app, action: x.action }; });
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = { rank, score, subsequence, actionsOf, rankActions };
}
