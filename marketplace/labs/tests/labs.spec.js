// Every lab is solved here, and solved wrongly: a check that accepts anything
// teaches nothing.
import { expect, test } from "@playwright/test";

test.beforeEach(async ({ page }) => {
  page.on("pageerror", (e) => { throw e; });
});

async function open(page, lab) {
  await page.goto(`/lab/${lab}.html`);
  await expect(page.locator("body[data-ready=true]")).toBeAttached();
}

const verdict = (page) => page.getByRole("status");
const press = (page, name) => page.getByRole("button", { name, exact: true }).click();

async function check(page, expected) {
  await press(page, "Check my work");
  await expect(verdict(page)).toContainText(expected);
}

// edit replaces a part of the file; the part has to be there.
async function edit(page, from, to) {
  const editor = page.locator("#text");
  const text = await editor.inputValue();
  expect(text).toContain(from);
  await editor.fill(text.replace(from, to));
}

test("machines", async ({ page }) => {
  await open(page, "machines");
  await check(page, "still has its first disk");
  await press(page, "New disk for demo-0");
  await press(page, "New disk for demo-1");
  await check(page, "stopped answering");
  await press(page, "Start over");
  for (const node of [0, 1, 2]) {
    await press(page, `New disk for demo-${node}`);
    await check(page, node < 2 ? "still has its first disk" : "Not every machine is a member again");
    for (let i = 0; i < 5; i++) await press(page, "Wait a minute");
  }
  await expect(page.locator("#lines")).toContainText("Join through");
  await check(page, "Done.");
});

test("packages", async ({ page }) => {
  await open(page, "packages");
  await check(page, "would downgrade cert-manager");
  await edit(page, '"~1.20"', '">=1.20"');
  await check(page, "postgres 18");
  await edit(page, "- package: postgres", '- {package: postgres, version: "~17"}');
  await check(page, "Done.");
  await edit(page, "        - capability: ingress\n", "");
  await check(page, "without ingress");
});

test("signals", async ({ page }) => {
  await open(page, "signals");
  await check(page, "At 07:00 a message went out");
  await edit(page, "temperature > 60", "temperature > 80");
  await check(page, "13:00");
  await edit(page, "temperature > 80", "runing");
  await check(page, "undeclared reference");
  await edit(page, "runing", "running && temperature > 80 && temperature < 200");
  await check(page, "Done.");
});

test("waves", async ({ page }) => {
  await open(page, "waves");
  await check(page, "2.4.1 did not arrive");
  await edit(page, "offline: Wait", "offline: Skip");
  await check(page, "before anybody noticed");
  await edit(page, "offline: Skip", "offline: Skip\n  soak: 2h");
  await check(page, "Done.");
});

test("firewall", async ({ page }) => {
  await open(page, "firewall");
  await check(page, "left a resource out");
  await expect(page.locator("#tables")).toContainText("Not applied");
  await edit(page, "to: office-server", "to: 192.168.10.20, toPort: 8443");
  await check(page, "Guests still reach the office");
  await edit(page, "forwardTo: [internet, office]", "forwardTo: [internet]");
  await check(page, "router itself");
  await edit(page, "links: [eth2]\n  input: Accept\n  management: true", "links: [eth2]\n  input: Drop");
  await check(page, "Done.");
});

test("a mistake in the file is explained and nothing passes", async ({ page }) => {
  await open(page, "packages");
  await edit(page, "requires:", "require:");
  await press(page, "Make the plan");
  await expect(page.getByRole("alert")).toContainText("mistake");
  await check(page, "mistake");
});

test("the list remembers a solved lab", async ({ page }) => {
  await open(page, "waves");
  await edit(page, "offline: Wait", "offline: Skip\n  soak: 2h");
  await check(page, "Done.");
  await page.goto("/lab/");
  await expect(page.getByRole("listitem").filter({ hasText: "breaks some stores" })).toContainText("Done.");
  await expect(page.getByRole("listitem").filter({ hasText: "three new disks" })).not.toContainText("Done.");
});

test("a lab can be solved with the keyboard alone", async ({ page }) => {
  await open(page, "waves");
  const reach = async (selector) => {
    for (let i = 0; i < 30; i++) {
      if (await page.evaluate((s) => document.activeElement?.matches(s), selector)) return;
      await page.keyboard.press("Tab");
    }
    throw new Error(`the Tab key does not reach ${selector}`);
  };
  await reach("#text");
  await page.keyboard.press("Control+End");
  await page.keyboard.press("ArrowUp"); // from after the last line to its start
  await page.keyboard.press("End");
  await page.keyboard.press("Shift+Home");
  await page.keyboard.type("  offline: Skip\n  soak: 2h");
  await reach("#check");
  await page.keyboard.press("Enter");
  await expect(verdict(page)).toHaveText("Done.");
});

test("no page is wider than the screen or asks another host", async ({ page, baseURL }) => {
  const foreign = [];
  page.on("request", (r) => { if (!r.url().startsWith(baseURL) && !r.url().startsWith("data:")) foreign.push(r.url()); });
  for (const path of ["/", "/lab/", "/lab/machines.html", "/lab/packages.html", "/lab/signals.html", "/lab/waves.html", "/lab/firewall.html", "/handbook/", "/handbook/install.html"]) {
    await page.goto(path);
    if (path.startsWith("/lab/") && path !== "/lab/") await expect(page.locator("body[data-ready=true]")).toBeAttached();
    const extra = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    expect(extra, path).toBeLessThanOrEqual(0);
  }
  expect(foreign).toEqual([]);
});
