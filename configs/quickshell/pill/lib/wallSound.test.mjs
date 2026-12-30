import { createRequire } from "node:module";
const require = createRequire(import.meta.url);
const { mainOf, decide, mayBeGap, isMuted, setMuted } = require("./wallSound.js");

let failed = 0;
function eq(actual, expected, msg) {
    const a = JSON.stringify(actual), e = JSON.stringify(expected);
    if (a === e) console.log("PASS " + msg);
    else { failed++; console.log("FAIL " + msg + "\n  expected " + e + "\n  got      " + a); }
}
const scr = (output, sounds = true, muted = false, path = output) => ({ output, path, sounds, muted });

eq(mainOf(["HDMI-A-2", "DP-1"], ""), "DP-1", "DP-1 is the main screen until one is chosen");
eq(mainOf(["HDMI-A-2", "DP-1"], "HDMI-A-2"), "HDMI-A-2", "the chosen one is");
eq(mainOf(["eDP-1", "DP-3"], "HDMI-A-2"), "DP-3", "the first by name when neither is connected");
eq(mainOf([], "DP-1"), "", "none without screens");

let d = decide([scr("A"), scr("B"), scr("M")], false, "M");
eq([d.player, d.held, d.waits], ["M", ["A", "B"], { A: "M", B: "M" }], "the main one plays, the others wait for it");
d = decide([scr("A"), scr("B"), scr("M", false)], false, "M");
eq([d.player, d.held, d.waits], ["A", ["M", "B"], { B: "A" }], "with a silent main one only the next plays");
d = decide([scr("A", false), scr("B"), scr("M", true, true)], false, "M");
eq([d.player, d.held, d.waits], ["B", ["M", "A"], {}], "nor does a muted or a silent one hold anything up");
d = decide([scr("A", true, true), scr("M", false)], false, "M");
eq([d.player, d.held], ["", ["A"]], "a muted one stays muted when nothing plays");
d = decide([scr("A"), scr("M")], true, "M");
eq([d.player, d.held], ["", []], "all of them play when asked to");
d = decide([scr("A", true, false, "x"), scr("B", true, true), scr("M", true, false, "x")], true, "M");
eq([d.held, d.waits], [["A", "B"], { A: "M" }], "the same wallpaper sounds once, and mutes count");
d = decide([scr("A", true, false, "x"), scr("M", true, true, "x")], false, "M");
eq([d.player, d.held], ["A", ["M"]], "the same wallpaper muted on the main one plays on the other");

const was = { player: "M", path: "M" };
const gap = (screens, main = "M", w = was) => mayBeGap(w, screens, decide(screens, false, main), main);
eq(gap([scr("A"), scr("M", false)]), true, "the main one went quiet: maybe between songs");
eq(gap([scr("A"), scr("M", true, true)]), false, "it was muted: hand over now");
eq(gap([scr("A"), scr("M", false, false, "other")]), false, "it is another wallpaper: now");
eq(gap([scr("A")]), false, "it is gone: now");
eq(gap([scr("A", false), scr("M")], "M", { player: "A", path: "A" }), false, "back to the main one: now");
eq(gap([scr("A"), scr("M")], "A"), false, "another main screen was chosen: now");

let it = { volume: 5 };
setMuted(it, "A", true, ["A"]);
eq(it, { volume: 5, muted: true }, "on one screen it is the plain mute");
setMuted(it, "B", false, ["A", "B"]);
eq([it, isMuted(it, "A"), isMuted(it, "B")], [{ volume: 5, mutedOn: ["A"] }, true, false], "unmuted on one of two");
setMuted(it, "B", true, ["A", "B"]);
eq(it, { volume: 5, muted: true }, "muted on both");
setMuted(it, "A", false, ["A"]);
eq(it, { volume: 5 }, "nothing is left behind");

process.exit(failed ? 1 : 0);
