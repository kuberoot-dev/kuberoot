// The lab pages. Every page has the same parts: an editor or a row of buttons,
// tables, lines and a check. What they mean is decided by kuberoot.wasm, which
// is kuberoot's own code (../engine).
const $ = (selector) => document.querySelector(selector);

// element("td", {}, "text") makes an element; text is never read as HTML.
export function element(tag, attributes = {}, ...children) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(attributes)) e.setAttribute(k, v);
  e.append(...children);
  return e;
}

function table({ title, head, rows }) {
  return element("div", { class: "wide" }, element("table", {},
    element("caption", {}, title),
    element("thead", {}, element("tr", {}, ...head.map((h) => element("th", { scope: "col" }, h)))),
    element("tbody", {}, ...(rows ?? []).map((r) => element("tr", {}, ...r.map((c) => element("td", {}, c)))))));
}

const passed = () => new Set(JSON.parse(localStorage.getItem("kuberoot-labs") ?? "[]"));
export const isPassed = (lab) => passed().has(lab);

async function load() {
  await import("./wasm_exec.js");
  const go = new globalThis.Go();
  const ready = new Promise((resolve) => globalThis.addEventListener("kuberoot-lab-ready", resolve, { once: true }));
  const response = await fetch("kuberoot.wasm");
  if (!response.ok) throw new Error(`kuberoot.wasm: ${response.status}`);
  const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), go.importObject);
  go.run(instance);
  await ready;
}

async function start(lab) {
  const [text, tables, lines, problem, verdict] = ["#text", "#tables", "#lines", "#problem", "#verdict"].map($);
  let last;

  const ask = (op, node = 0) => {
    const answer = globalThis.kuberootLab(JSON.stringify({ lab, op, node, text: text?.value ?? "" }));
    if (answer instanceof Error) throw answer;
    return JSON.parse(answer);
  };
  const show = (op, node) => {
    last = ask(op, node);
    if (last.text) text.value = last.text;
    tables.replaceChildren(...(last.tables ?? []).map(table));
    lines.textContent = (last.lines ?? []).join("\n");
    lines.scrollTop = lines.scrollHeight;
    problem.textContent = last.problem ?? "";
    verdict.textContent = "";
  };

  try {
    await load();
    show("start");
  } catch (e) {
    verdict.className = "bad";
    verdict.textContent = `The lab did not start: ${e.message}`;
    throw e;
  }
  for (const b of document.querySelectorAll("[data-op]")) {
    b.addEventListener("click", () => show(b.dataset.op, Number(b.dataset.node ?? 0)));
  }
  $("#check").addEventListener("click", () => {
    // Labs with an editor judge the text as it is now, not as it was last run.
    if (text) show("run");
    const missing = last.problem || (text ? ask("check").missing : last.missing);
    verdict.className = missing ? "bad" : "good";
    verdict.textContent = missing || "Done.";
    if (!missing) localStorage.setItem("kuberoot-labs", JSON.stringify([...passed().add(lab)]));
  });
  for (const control of document.querySelectorAll("[data-wait]")) control.disabled = false;
  document.body.dataset.ready = "true";
}

if (document.body.dataset.lab) start(document.body.dataset.lab);
