/** A window as `hyprctl clients` describes it. Native games may say what they are with their content type only. */
function isGame(win) {
    return !!win && (/^(steam_app_\d+|gamescope)$/.test(win.class || "") || win.contentType === "game");
}

/** Hyprland's events write addresses without the 0x that its window list has. */
function key(address) {
    return String(address || "").replace(/^0x/, "").toLowerCase();
}

/**
 * True the first time a window turns out to be a game. `handled` holds the addresses that already did.
 */
function isNew(handled, address, win) {
    var k = key(address);
    if (!k || handled[k] || !isGame(win))
        return false;
    handled[k] = true;
    return true;
}

/**
 * For the data of an openwindow event: address,workspace,class,title. Addresses get used again, so what was known about
 * this one is forgotten here. Not at closewindow: a window list still on its way then would count the closed game again.
 */
function opened(handled, data) {
    var parts = data.split(",");
    delete handled[key(parts[0])];
    return isNew(handled, parts[0], { class: parts[2] });
}

if (typeof module !== "undefined" && module.exports) {
    module.exports = { isGame, isNew, opened };
}
