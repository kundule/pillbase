import { createRequire } from "node:module";
const require = createRequire(import.meta.url);
const b = require("./binds.js");

let failed = 0;
function ok(cond, msg) {
    if (cond) console.log("PASS " + msg);
    else { failed++; console.log("FAIL " + msg); }
}

const base = 'local mod = "SUPER"\nhl.bind(mod .. " + Return", hl.dsp.exec_cmd("ghostty"))\n';
let r = b.add(base, "SUPER + N", 'notify-send "1) done"', "note");
ok(r.ok, "add a bind whose command has quotes and a paren");
let entries = b.parse(r.text);
const note = entries.find(e => e.combo === "SUPER + N");
ok(note && b.execCmd(note.action) === 'notify-send "1) done"', "parse reads the escaped command back");

r = b.editCmd(r.text, note.lineIndex, 'notify-send "2) (again)"');
ok(r.ok, "edit that bind");
entries = b.parse(r.text);
ok(entries.length === 2, "both binds survive the edit");
ok(r.text.split("\n").every(l => !l.startsWith("hl.bind") || b.balanceOk(l)), "every bind line stays balanced");
ok(b.execCmd(entries[1].action) === 'notify-send "2) (again)"', "edited command round-trips");

r = b.rebind(r.text, note.lineIndex, "SUPER + M");
ok(r.ok && b.parse(r.text).some(e => e.combo === "SUPER + M"), "rebind past an escaped string");
ok(!b.balanceOk('hl.dsp.exec_cmd("open'), "unterminated string is unbalanced");

const reveal = base + 'hl.bind("Super_L",  hl.dsp.global("quickshell:reveal"), { non_consuming = true }) -- Show it\n-- hl.bind("F1", hl.dsp.global("quickshell:reveal"))\n';
const held = t => b.holdLines(t, "reveal").map(e => e.combo).join();
ok(held(reveal) === "Super_L", "the held key is read, a commented line isn't");
let h = b.setHold(reveal, "reveal", "Control_L", "Show it");
ok(h === reveal.replace("Super_L\",  ", "Control_L\", "), "a lone modifier replaces it and still reaches the window");
h = b.setHold(h, "reveal", "F9", "Show it");
ok(held(h) === "F9" && !h.includes("non_consuming"), "another key is the pill's alone");
ok(held(b.setHold(h, "reveal", "SUPER + F9")) === "SUPER + F9", "a combo with the main modifier");
ok(b.setHold(h, "reveal", "mouse:275").includes("non_consuming"), "a mouse button is shared");
h = b.setHold(base, "reveal", "Control_L", "Show it");
ok(held(h) === "Control_L" && h.startsWith(base) && h.endsWith("-- Show it\n"), "a file without the line gets it at the end");
h = b.setHold(reveal + 'hl.bind("F2", hl.dsp.global("quickshell:reveal"))\n', "reveal", "Alt_L");
ok(held(h) === "Alt_L" && h.includes('-- hl.bind("F1"'), "a second key goes, the comment stays");

const c = require("./keychord.js");
ok(c.loneModifier(0x01000021, 37) === "Control_L" && c.loneModifier(0x01000021, 105) === "Control_R" && c.loneModifier(0x41, 38) === null, "left and right Ctrl");
ok(c.holdChord(0x41, 0, 38).error && c.holdChord(0x41, 0x02000000, 38).error && c.holdChord(0x01000012, 0x04000000, 113).error, "typing keys are refused");
ok(c.holdChord(0x20, 0x04000000, 65).combo === "CTRL + Space" && c.holdChord(0x01000038, 0, 75).combo === "F9", "a combo and a function key");
ok(c.holdChord(0x01000055, 0, 135).combo === "code:135", "a key without a name goes by number");
ok(c.heldMods("Control_L") === "CTRL" && c.heldMods("SUPER + CTRL + F9") === "SUPER + CTRL" && c.heldMods("F9") === "" && c.heldMods("mouse:275") === "", "the modifiers down meanwhile");
ok(c.pretty("Control_L") === "Left Ctrl" && c.pretty("SUPER + mouse:275") === "Super + Mouse back button" && c.pretty("code:135") === "Key 135", "names people use");

process.exit(failed ? 1 : 0);
