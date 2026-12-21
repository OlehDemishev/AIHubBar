// The Mini App's views without a browser: the page's script runs in a bare context with a stub DOM, then each view is
// drawn for a state like an old Mac's (sends free space, «Не спать», quick commands) and a new one's (sends none of them).

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

function loadPage() {
  const html = readFileSync(new URL("../src/app.html", import.meta.url), "utf8");
  const script = html.slice(html.lastIndexOf("<script>") + "<script>".length, html.lastIndexOf("</script>"));
  const element = () => ({ innerHTML: "", textContent: "", className: "", value: "", dataset: {},
    classList: { add() {}, remove() {} }, addEventListener() {}, focus() {} });
  const elements = new Map();
  const context = vm.createContext({
    window: {}, navigator: { language: "ru" }, location: { search: "", protocol: "file:" }, URLSearchParams,
    document: { documentElement: { dataset: {} }, hidden: true, addEventListener() {},
      getElementById: (id) => elements.get(id) ?? elements.set(id, element()).get(id) },
    setInterval() {}, setTimeout() {}, clearTimeout() {}, Promise, console,
  });
  vm.runInContext(script, context);
  return (code) => vm.runInContext(code, context);
}

const page = loadPage();
const base = {
  mac: "Mac mini", canAnswer: true, tasksAllowed: true, sessions: [], requests: [], services: [], projects: [], runs: [],
  commands: [], commandsAllowed: false, events: [], quiet: null, quietPresets: [], mutedUntil: null,
};
const draw = (view, state) => page(`state = ${JSON.stringify(state)}; ${view}()`);
const tiles = (html) => (html.match(/class="tile[" ]/g) || []).length;

test("an old Mac's free space shows as a tile and a row of its block", () => {
  const old = { ...base, freeBytes: 182e9, keepAwake: false };
  const home = draw("homeView", old);
  assert.equal(tiles(home), 4);
  assert.match(home, /💾 Свободно<\/div><div class="big">182 GB/);
  const more = draw("moreView", old);
  assert.match(more, /<h2>🖥 Mac mini<\/h2>/);
  assert.match(more, /data-toggle="keepAwake"/);
  assert.match(more, /<b>182 GB<\/b>/);
});

test("a new Mac's state draws no free space, no «🖥» block and no quick commands", () => {
  const home = draw("homeView", base);
  assert.equal(tiles(home), 3);
  assert.doesNotMatch(home, /💾|Свободно/);
  const more = draw("moreView", base);
  assert.doesNotMatch(more, /🖥|💾|Свободно|Не спать|keepAwake/);
  assert.doesNotMatch(more, /▶️|Быстрые команды|включите на Маке/);
  assert.match(more, /🔔/);
});

test("the «🖥» block shows with just one of its rows", () => {
  const awake = draw("moreView", { ...base, keepAwake: true });
  assert.match(awake, /<h2>🖥 Mac mini<\/h2>/);
  assert.doesNotMatch(awake, /💾/);
  const disk = draw("moreView", { ...base, freeBytes: 2.5e12 });
  assert.match(disk, /<h2>🖥 Mac mini<\/h2>/);
  assert.match(disk, /<b>2\.5 TB<\/b>/);
  assert.doesNotMatch(disk, /keepAwake/);
});

test("an odd last tile spans the whole row, so three tiles leave no hole", () => {
  const html = readFileSync(new URL("../src/app.html", import.meta.url), "utf8");
  assert.match(html, /\.tiles > \.tile:last-child:nth-child\(odd\) \{ grid-column: 1 \/ -1; \}/);
});

test("the demo still shows everything", () => {
  page(`state = null; demoCall.state = null`);
  const demo = page(`demoCall("state").then((r) => { state = r.state; return [homeView(), moreView()]; })`);
  return demo.then(([home, more]) => {
    assert.equal(tiles(home), 4);
    assert.match(more, /🖥 Mac mini/);
    assert.match(more, /Быстрые команды/);
  });
});
