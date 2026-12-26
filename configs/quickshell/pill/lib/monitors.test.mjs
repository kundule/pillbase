import { createRequire } from "node:module";
const require = createRequire(import.meta.url);
const { parse, setMonitor, setWorkspaceLoops, setFields, readMonitor, spec, logicalSize, fitScale, snapPosition, draftFrom, diffFields, fullSpec, exactRate } = require("./monitors.js");

let failed = 0;
function eq(actual, expected, msg) {
    const a = JSON.stringify(actual);
    const e = JSON.stringify(expected);
    if (a === e) console.log("PASS " + msg);
    else { failed++; console.log("FAIL " + msg + "\n  expected " + e + "\n  got      " + a); }
}
function ok(cond, msg) { eq(!!cond, true, msg); }

const lua = `hl.monitor({
    output   = "DP-1",
    mode     = "2560x1440@280",
    position = "2560x0",
    scale    = 1,
})

hl.monitor({
    output   = "HDMI-A-1",
    mode     = "2560x1440@144",
    position = "0x0",
    scale    = 1,
})

for i = 1, 5 do
    hl.workspace_rule({ workspace = tostring(i), monitor = "HDMI-A-1" })
end

for i = 6, 10 do
    hl.workspace_rule({ workspace = tostring(i), monitor = "DP-1" })
end
`;

const moved = setMonitor(lua, "DP-1", "1920x1080@60", "0x0", 1.25);
ok(moved.ok, "setMonitor rewrites existing block");
ok(moved.text.includes('mode     = "1920x1080@60"'), "mode replaced");
ok(moved.text.includes('position = "0x0"'), "position replaced");
ok(moved.text.includes("scale    = 1.25"), "scale replaced");
ok(moved.text.includes('output   = "HDMI-A-1"'), "other block untouched");

const appended = setMonitor(lua, "DP-3", "2560x1440@280", "2560x0", 1);
ok(appended.ok, "setMonitor appends unknown output");
ok(appended.text.includes('output = "DP-3"'), "new block carries the output");
ok(appended.text.indexOf('output = "DP-3"') > appended.text.indexOf("for i = 6, 10"), "block lands after the loops");
ok(appended.text.includes('output   = "DP-1"'), "stale block left intact");

const loops = setWorkspaceLoops(lua, "DP-3", "HDMI-A-1");
ok(loops.ok, "setWorkspaceLoops accepts the two loops");
eq(loops.mainRange, [1, 5], "main range follows the workspace-1 loop");
eq(loops.otherRange, [6, 10], "other range");
ok(loops.text.includes('monitor = "DP-3" })\nend\n\nfor i = 6, 10'), "workspace-1 loop points at the new main");
ok(loops.text.includes('monitor = "HDMI-A-1" })\nend'), "second loop points at the other real output");
ok(!loops.text.includes('monitor = "DP-1"'), "stale name purged from loops");

const swappedBack = setWorkspaceLoops(loops.text, "HDMI-A-1", "DP-3");
ok(swappedBack.ok, "swap is reversible");
ok(swappedBack.text.includes('monitor = "HDMI-A-1" })\nend\n\nfor i = 6, 10'), "workspace-1 loop back on HDMI");

const noLoops = setWorkspaceLoops("hl.monitor({ output = \"DP-1\" })\n", "A", "B");
ok(!noLoops.ok, "missing loops report failure");

const parsed = parse(JSON.stringify([{
    name: "DP-3", width: 2560, height: 1440, refreshRate: 279.96, scale: 1, x: 0, y: 0,
    availableModes: ["2560x1440@279.96Hz", "bogus"]
}]));
eq(parsed.length, 1, "parse keeps the monitor");
eq(parsed[0].refresh, 280, "refresh rounds like mode hz");
eq(parsed[0].modes.length, 1, "unparseable modes drop out");


// one-line blocks, the shape the desktop's monitors.lua uses
const oneLine = `hl.monitor({ output = "HDMI-A-2", mode = "2560x1440@59.951", position = "0x0", scale = 1, transform = 3 })
hl.monitor({ output = "DP-1", mode = "2560x1440@239.972", position = "1440x0", scale = 1, vrr = 3, bitdepth = 10 })
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })
`;
eq(readMonitor(oneLine, "DP-1"), { output: "DP-1", mode: "2560x1440@239.972", position: "1440x0", scale: 1, vrr: 3, bitdepth: 10 }, "readMonitor types every field");
eq(readMonitor(oneLine, "DP-9"), null, "readMonitor null for unknown output");
const hdr = setFields(oneLine, "DP-1", { cm: "hdr", sdrbrightness: 1.2, vrr: null, bitdepth: 10 });
ok(hdr.ok, "setFields ok");
ok(hdr.text.includes('hl.monitor({ output = "DP-1", mode = "2560x1440@239.972", position = "1440x0", scale = 1, bitdepth = 10, cm = "hdr", sdrbrightness = 1.2 })'), "one-line add/remove keeps the layout: " + hdr.text.split("\n")[1]);
ok(hdr.text.startsWith('hl.monitor({ output = "HDMI-A-2", mode = "2560x1440@59.951", position = "0x0", scale = 1, transform = 3 })'), "other block untouched");
const unrot = setFields(oneLine, "HDMI-A-2", { transform: null });
ok(unrot.text.includes('hl.monitor({ output = "HDMI-A-2", mode = "2560x1440@59.951", position = "0x0", scale = 1 })'), "remove last field");
const multi = setFields(lua, "DP-1", { transform: 1, scale: null });
ok(multi.text.includes('    position = "2560x0",\n    transform = 1,\n})'), "multi-line add goes on its own line: " + JSON.stringify(multi.text.slice(0, 120)));
ok(!multi.text.slice(0, 100).includes("scale"), "multi-line remove drops the line");
eq(readMonitor(multi.text, "DP-1"), { output: "DP-1", mode: "2560x1440@280", position: "2560x0", transform: 1 }, "multi-line round trip");
eq(spec("DP-1", { mode: "2560x1440@240", scale: 1, cm: null, disabled: false, mirror: "HDMI-A-2" }),
    'hl.monitor({ output = "DP-1", mode = "2560x1440@240", scale = 1, disabled = false, mirror = "HDMI-A-2" })', "spec skips nulls");

eq(logicalSize(2560, 1440, 1, 3), { w: 1440, h: 2560 }, "quarter turn swaps");
eq(logicalSize(2560, 1440, 1.25, 2), { w: 2048, h: 1152 }, "half turn keeps, scale shrinks");

const land = { x: 1440, y: 0, w: 2560, h: 1440 };
const portrait = { x: 0, y: 0, w: 1440, h: 2560 };
eq(snapPosition({ x: 1500, y: 30, w: 2560, h: 1440 }, [portrait], 50), { x: 1440, y: 0 }, "snaps flush right and onto the top edge");
eq(snapPosition({ x: 1440, y: 500, w: 2560, h: 1440 }, [portrait], 50), { x: 1440, y: 500 }, "free offset along the edge stays");
eq(snapPosition({ x: 1440, y: 590, w: 2560, h: 1440 }, [portrait], 50), { x: 1440, y: 560 }, "centre snap");
eq(snapPosition({ x: 1440, y: 2500, w: 2560, h: 1440 }, [portrait], 50).y, 2560 - 144, "keeps a shared strip");
eq(snapPosition({ x: 600, y: 30, w: 1440, h: 2560 }, [land], 50), { x: 0, y: 0 }, "dragged into the other lands beside it");
eq(snapPosition({ x: 3, y: 4, w: 10, h: 10 }, [], 5), { x: 3, y: 4 }, "alone stays put");

const rich = parse(JSON.stringify([{ name: "DP-1", width: 2560, height: 1440, refreshRate: 239.972, scale: 1, x: 1440, y: 0,
    transform: 0, currentFormat: "XRGB2101010", vrr: false, colorManagementPreset: "srgb", mirrorOf: "none", disabled: false,
    hardwareDetails: { hdr: true, bt2020: true, vrrCapable: true }, availableModes: ["2560x1440@239.97Hz"] }]));
eq([rich[0].tenBit, rich[0].hdrCapable, rich[0].vrrCapable, rich[0].mirrorOf, rich[0].modes[0].exact], [true, true, true, "", "239.97"], "parse reads caps and format");

const lum = setFields('hl.monitor({ output = "DP-1", sdr_max_luminance = 250 })', "DP-1", { max_luminance: 1000 });
eq(lum.text, 'hl.monitor({ output = "DP-1", sdr_max_luminance = 250, max_luminance = 1000 })', "suffix-named field is not confused");
eq(setFields(lum.text, "DP-1", { max_luminance: null }).text, 'hl.monitor({ output = "DP-1", sdr_max_luminance = 250 })', "removes only the exact field");
const live = parse(JSON.stringify([{
    name: "HDMI-A-2", width: 2560, height: 1440, refreshRate: 59.951, scale: 1, x: 0, y: 0, transform: 3,
    availableModes: ["2560x1440@59.95Hz", "2560x1440@143.97Hz", "1920x1080@60.00Hz"], mirrorOf: "none", disabled: false
}, {
    name: "DP-9", width: 0, height: 0, refreshRate: 0, scale: 1, x: 0, y: 0, disabled: true,
    availableModes: ["1920x1080@60.00Hz", "3840x2160@60.00Hz", "3840x2160@30.00Hz"]
}]))[0];
const luaB = { output: "HDMI-A-2", mode: "2560x1440@59.951", position: "0x0", scale: 1, transform: 3, vrr: 3, icc: "/x.icm" };
const base = draftFrom(live, luaB);
eq(base.exact, "59.95", "exact rate comes from the mode list");
eq(base.vrr, 3, "vrr comes from the lua block");
eq(diffFields(base, Object.assign({}, base)), {}, "an untouched draft has no diff");
eq(diffFields(base, Object.assign({}, base, { transform: 0, vrr: null })), { transform: 0, vrr: null }, "diff lists changed and removed fields");
eq(diffFields(base, Object.assign({}, base, { hz: 144, exact: exactRate(live, 2560, 1440, 144) })), { mode: "2560x1440@143.97" }, "rate change rewrites the mode");
ok(fullSpec("HDMI-A-2", luaB, base).includes('icc = "/x.icm"'), "full spec keeps unmanaged fields");
ok(!fullSpec("HDMI-A-2", luaB, base).includes("bitdepth"), "full spec leaves unset fields out");
ok(fullSpec("HDMI-A-2", luaB, Object.assign({}, base, { disabled: true })).includes("disabled = true"), "full spec carries disabled");
const off = draftFrom(parse(JSON.stringify([{ name: "DP-9", width: 0, height: 0, refreshRate: 0, scale: 0, x: 0, y: 0, disabled: true,
    availableModes: ["1920x1080@60.00Hz", "3840x2160@60.00Hz", "3840x2160@30.00Hz"] }]))[0], null);
eq([off.w, off.h, off.hz, off.scale, off.disabled], [3840, 2160, 60, 1, true], "disabled screen starts on its largest mode");
eq(logicalSize(2560, 1440, 1, 3), { w: 1440, h: 2560 }, "portrait screen is tall on the map");
eq([1, 1.25, 1.5, 2].map(v => Number(fitScale(2240, 1400, v).toFixed(4))), [1, 1.25, 1.4583, 2], "a scale that leaves part pixels becomes the one Hyprland falls back to");
eq([1.25, 1.5].map(v => Number(fitScale(2560, 1440, v).toFixed(4))), [1.25, 1.6], "the same at 2560x1440");
eq(fitScale(1920, 1080, 1.5), 1.5, "a scale that fits stays");
process.exit(failed === 0 ? 0 : 1);
