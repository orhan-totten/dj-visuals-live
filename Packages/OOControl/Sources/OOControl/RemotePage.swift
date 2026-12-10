/// The page a phone or iPad opens. Self-contained: no fonts, scripts or images from the internet.
/// It can only list saved presets and ask for one to load.
enum RemotePage {
    static let html = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
<meta name="theme-color" content="#0b0b10">
<title>On One · Presets</title>
<style>
  :root { color-scheme: dark; --bg: #0b0b10; --card: #17171f; --line: #2a2a36; --text: #f2f2f5; --dim: #8d8d9c; --live: #2fd27a; --accent: #ff4f8b; }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.3 -apple-system, system-ui, sans-serif;
         padding: env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left); }
  header { position: sticky; top: 0; z-index: 2; background: var(--bg); padding: 12px 14px 8px; border-bottom: 1px solid var(--line); }
  h1 { margin: 0 0 8px; font-size: 17px; font-weight: 650; display: flex; align-items: center; gap: 8px; }
  h1 .mode { margin-left: auto; font-size: 12px; font-weight: 500; color: var(--dim); }
  .tabs { display: flex; gap: 6px; overflow-x: auto; scrollbar-width: none; }
  .tabs::-webkit-scrollbar { display: none; }
  .tabs button { flex: none; background: var(--card); color: var(--dim); border: 1px solid var(--line); border-radius: 999px;
                 padding: 7px 13px; font: inherit; font-size: 14px; }
  .tabs button.on { color: var(--text); border-color: var(--text); }
  main { padding: 12px; }
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr)); gap: 10px; }
  .pad { position: relative; background: var(--card); border: 2px solid var(--line); border-radius: 12px; overflow: hidden;
         aspect-ratio: 16 / 11; padding: 0; color: inherit; font: inherit; text-align: left; display: flex; flex-direction: column; }
  .pad img { width: 100%; flex: 1; min-height: 0; object-fit: cover; display: block; background: #000; }
  .pad .noimg { flex: 1; background: linear-gradient(135deg, #222230, #121218); }
  .pad .name { padding: 6px 8px; font-size: 14px; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .pad .num { position: absolute; top: 6px; left: 8px; font-size: 11px; color: #fff; background: #0008; border-radius: 6px; padding: 1px 5px; }
  .pad.live { border-color: var(--live); box-shadow: 0 0 0 2px #2fd27a44; }
  .pad.live::after { content: "LIVE"; position: absolute; top: 6px; right: 8px; font-size: 11px; font-weight: 700; color: #000;
                     background: var(--live); border-radius: 6px; padding: 1px 6px; }
  .pad.sent { border-color: var(--accent); }
  .pad.empty { opacity: .35; pointer-events: none; }
  .pad:active { transform: scale(.97); }
  .msg { color: var(--dim); text-align: center; padding: 40px 16px; }
  form { max-width: 320px; margin: 60px auto; text-align: center; }
  input { width: 100%; font: 600 32px/1 ui-monospace, monospace; letter-spacing: 8px; text-align: center; padding: 14px; border-radius: 12px;
          border: 1px solid var(--line); background: var(--card); color: var(--text); }
  form button { margin-top: 12px; width: 100%; padding: 14px; font: inherit; font-weight: 650; border-radius: 12px; border: 0; background: var(--text); color: #000; }
  .toast { position: fixed; left: 50%; bottom: calc(20px + env(safe-area-inset-bottom)); transform: translateX(-50%); background: #fff; color: #000;
           padding: 10px 16px; border-radius: 999px; font-weight: 600; font-size: 14px; opacity: 0; transition: opacity .2s; pointer-events: none; }
  .toast.show { opacity: 1; }
</style>
</head>
<body>
<header>
  <h1>On One · Presets <span class="mode" id="mode"></span></h1>
  <div class="tabs" id="tabs"></div>
</header>
<main id="main"><p class="msg">Connecting…</p></main>
<div class="toast" id="toast"></div>
<script>
const params = new URLSearchParams(location.search);
let key = params.get("k") || localStorage.getItem("oo-key") || "";
let data = null, tab = localStorage.getItem("oo-tab") || "0", sentAt = 0, sentId = null;
const $ = id => document.getElementById(id);

function toast(text) { const t = $("toast"); t.textContent = text; t.classList.add("show"); clearTimeout(t.timer); t.timer = setTimeout(() => t.classList.remove("show"), 1400); }

function askForCode(message) {
  $("tabs").innerHTML = ""; $("mode").textContent = "";
  $("main").innerHTML = `<form id="f"><p class="msg" style="padding:0 0 16px">${message}</p>
    <input id="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" placeholder="000000">
    <button>Connect</button></form>`;
  $("f").onsubmit = e => { e.preventDefault(); key = $("code").value.trim(); localStorage.setItem("oo-key", key); refresh(); };
  $("code").focus();
}

async function refresh() {
  if (!key) return askForCode("Type the code shown on the Mac, under Settings → Remote.");
  try {
    const response = await fetch(`/api/presets?k=${encodeURIComponent(key)}`, { cache: "no-store" });
    if (response.status === 401) { localStorage.removeItem("oo-key"); key = ""; return askForCode("That code didn't work. Check Settings → Remote on the Mac."); }
    if (response.status === 429) return askForCode("Too many wrong codes. Wait a minute, then try again.");
    if (!response.ok) throw new Error(response.status);
    localStorage.setItem("oo-key", key);
    const next = await response.json();
    const changed = JSON.stringify(next) !== JSON.stringify(data);
    data = next;
    if (changed) render();
  } catch (e) {
    if (!data) $("main").innerHTML = `<p class="msg">Can't reach the Mac. Check you're on the same Wi-Fi.</p>`;
  }
}

function render() {
  const tabs = data.banks.map((b, i) => ({ id: String(i), label: `Bank ${i + 1}`, used: b.some(Boolean) })).filter(t => t.used);
  tabs.push({ id: "all", label: "All" });
  if (data.presets.some(p => p.fav)) tabs.push({ id: "fav", label: "★ Favourites" });
  if (!tabs.some(t => t.id === tab)) tab = tabs[0].id;
  $("tabs").innerHTML = tabs.map(t => `<button data-tab="${t.id}" class="${t.id === tab ? "on" : ""}">${t.label}</button>`).join("");
  document.querySelectorAll("[data-tab]").forEach(b => b.onclick = () => { tab = b.dataset.tab; localStorage.setItem("oo-tab", tab); render(); });
  $("mode").textContent = data.goesLive ? "Taps go to the screen" : "Taps go to Preview";

  const byId = Object.fromEntries(data.presets.map(p => [p.id, p]));
  let cells;
  if (tab === "all") cells = data.presets.map(p => ({ p }));
  else if (tab === "fav") cells = data.presets.filter(p => p.fav).map(p => ({ p }));
  else cells = data.banks[Number(tab)].map((id, i) => ({ p: id && byId[id], num: i + 1 }));
  if (!cells.length) { $("main").innerHTML = `<p class="msg">No saved presets yet. Save looks on the Mac with ⌘S.</p>`; return; }
  $("main").innerHTML = `<div class="grid">` + cells.map(({ p, num }) => {
    if (!p) return `<div class="pad empty"><span class="num">${num}</span><div class="noimg"></div><div class="name">Empty</div></div>`;
    const live = p.id === data.live ? " live" : "", sent = p.id === sentId && Date.now() - sentAt < 3000 ? " sent" : "";
    const img = p.thumb ? `<img loading="lazy" alt="" src="/api/thumb/${p.id}?k=${encodeURIComponent(key)}">` : `<div class="noimg"></div>`;
    return `<button class="pad${live}${sent}" data-id="${p.id}">${num ? `<span class="num">${num}</span>` : ""}${img}<div class="name">${escape(p.name)}</div></button>`;
  }).join("") + `</div>`;
  document.querySelectorAll("[data-id]").forEach(b => b.onclick = () => load(b.dataset.id));
}

function escape(s) { return s.replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c])); }

async function load(id) {
  sentId = id; sentAt = Date.now(); render();
  try {
    const r = await fetch(`/api/load?k=${encodeURIComponent(key)}`, { method: "POST", body: id });
    if (r.ok) { const p = data.presets.find(p => p.id === id); toast((data.goesLive ? "On screen: " : "In Preview: ") + (p ? p.name : "")); setTimeout(refresh, 300); }
    else toast("Couldn't load that preset");
  } catch (e) { toast("Can't reach the Mac"); }
}

refresh();
setInterval(refresh, 2000);
document.addEventListener("visibilitychange", () => { if (!document.hidden) refresh(); });
</script>
</body>
</html>
"""#
}
