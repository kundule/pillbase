/**
 * Which screens' wallpapers keep quiet. A screen here is { output, path, sounds, muted }: `sounds` says that its wallpaper
 * plays something, or would if it weren't held.
 */

/** The main screen: the chosen one while connected, else DP-1, else the first by name. Compositors here have no primary one. */
function mainOf(names, chosen) {
    if (names.indexOf(chosen) >= 0)
        return chosen;
    return names.indexOf("DP-1") >= 0 ? "DP-1" : names.slice().sort()[0] || "";
}

/** The main screen first, the others by name. */
function ranked(screens, main) {
    return screens.slice().sort((a, b) => (b.output === main) - (a.output === main) || (a.output < b.output ? -1 : 1));
}

/**
 * { player, held, waits }: `held` lists the outputs to keep quiet, `waits` maps those that would play to the output they
 * wait for. With `all` every wallpaper plays, but the same one on two screens only once, as an echo helps nobody.
 */
function decide(screens, all, main) {
    const order = ranked(screens, main), can = order.filter(s => s.sounds && !s.muted), waits = {};
    for (const s of can) {
        const first = all ? can.find(o => o.path === s.path) : can[0];
        if (first !== s)
            waits[s.output] = first.output;
    }
    const player = !all && can.length > 0 ? can[0].output : "";
    return { player: player, waits: waits,
        held: order.filter(s => s.muted || waits[s.output] || (player && s.output !== player)).map(s => s.output) };
}

/**
 * True when the sound moves to a less important screen only because the player went quiet: between two songs it does so for
 * a moment, and that is no reason to let the other one in.
 */
function mayBeGap(was, screens, next, main) {
    const old = was && was.player ? screens.find(s => s.output === was.player) : null;
    if (!old || old.muted || old.sounds || old.path !== was.path)
        return false;
    const order = ranked(screens, main).map(s => s.output);
    return !next.player || order.indexOf(next.player) > order.indexOf(was.player);
}

/**
 * The mute of one screen's wallpaper. `item` is the wallpaper's entry in wallpaper-engine.json: `muted` mutes it wherever it
 * shows, `mutedOn` only on the outputs listed, which takes the same wallpaper on several screens.
 */
function isMuted(item, output) {
    return item.muted === true || (item.mutedOn || []).indexOf(output) >= 0;
}

/** Changes `item`; `shownOn` are the outputs that show this wallpaper now. */
function setMuted(item, output, muted, shownOn) {
    const on = shownOn.filter(o => o === output ? muted : isMuted(item, o));
    delete item.muted;
    delete item.mutedOn;
    if (on.length > 0 && on.length === shownOn.length)
        item.muted = true;
    else if (on.length > 0)
        item.mutedOn = on;
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = { mainOf, decide, mayBeGap, isMuted, setMuted };
}
