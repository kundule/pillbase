import { createRequire } from "node:module";
const require = createRequire(import.meta.url);
const { isGame, isNew, opened } = require("./games.js");

let failed = 0;
function eq(actual, expected, msg) {
    if (actual === expected) console.log("PASS " + msg);
    else { failed++; console.log("FAIL " + msg + "\n  expected " + expected + "\n  got      " + actual); }
}

const win = (cls, contentType = "none", more = {}) => Object.assign({ class: cls, contentType }, more);
/** What GameModels did before: only the class in the openwindow event counted. */
const before = data => /^(steam_app_\d+|gamescope)$/.test(data.split(",")[2] || "");

let h = {};
eq(opened(h, "55aa,10,steam_app_480,Spacewar"), true, "Proton game counts at openwindow");
eq(isNew(h, "0x55aa", win("steam_app_480")), false, "and not again from the window list, whose address has 0x");
eq(opened(h, "55ab,10,gamescope,"), true, "gamescope counts at openwindow");
eq(opened(h, "55ac,1,steam_app_x,Not a game"), false, "a class that only looks alike doesn't");

h = {};
eq(before("66aa,10,native,Game, the"), false, "a game known by content type was missed before");
eq(opened(h, "66aa,10,native,Game, the"), false, "the openwindow event can't tell it either");
eq(isNew(h, "66aa", {}), false, "nor an empty window object, before the list has arrived");
eq(isNew(h, "66aa", null), false, "nor a missing one");
eq(isNew(h, "66aa", win("native", "game")), true, "the window list does");

h = {};
opened(h, "77aa,1,native,Late");
eq(isNew(h, "77aa", win("native")), false, "content type not set yet");
eq(isNew(h, "77aa", win("native", "game")), true, "content type set late");
let again = 0;
for (const more of [{ fullscreen: 2 }, { fullscreen: 0 }, { focusHistoryID: 1 }, { focusHistoryID: 0 }])
    again += isNew(h, "77aa", win("native", "game", more));
again += isNew(h, "77aa", win("native", "none")) + isNew(h, "77aa", win("native", "game"));
eq(again, 0, "focus, fullscreen and content type changes don't count it again");

eq(opened(h, "77aa,1,native,Late"), false, "reopened at the same address");
eq(isNew(h, "77aa", win("native", "game")), true, "counts again");
opened(h, "77aa,1,kitty,Terminal");
eq(isNew(h, "77aa", win("kitty")), false, "an ordinary window at a game's old address doesn't");

h = {};
let ordinary = opened(h, "88aa,1,zen,Browser");
for (const type of ["none", "photo", "video"])
    ordinary = isNew(h, "88aa", win("zen", type, { fullscreen: 2 })) || ordinary;
eq(ordinary, false, "ordinary windows never count, playing a video neither");
eq(isNew(h, "", win("native", "game")), false, "no address yet");
eq(isGame(win("gamescope")) && isGame(win("x", "game")) && !isGame(win("x")) && !isGame(undefined), true, "isGame by itself");

process.exit(failed ? 1 : 0);
