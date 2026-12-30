// Pictures of the handbook and of the labs, for the documentation. They are
// taken only when asked for: CAPTURES=<directory> playwright test captures.
import { expect, test } from "@playwright/test";

const directory = process.env.CAPTURES;
test.skip(!directory, "only on request");

test("captures", async ({ page }, info) => {
  const shot = (name) => page.screenshot({ path: `${directory}/${name}-${info.project.name}.png` });
  const press = (name) => page.getByRole("button", { name, exact: true }).click();
  const open = async (lab) => {
    await page.goto(`/lab/${lab}.html`);
    await expect(page.locator("body[data-ready=true]")).toBeAttached();
  };
  for (const [path, name] of [["/handbook/", "handbook"], ["/handbook/install.html", "handbook-install"], ["/handbook/cozystack.html", "handbook-cozystack"], ["/lab/", "labs"]]) {
    await page.goto(path);
    await shot(name);
  }
  await open("machines");
  await press("New disk for demo-1");
  for (let i = 0; i < 4; i++) await press("Wait a minute");
  await page.locator("#tables").scrollIntoViewIfNeeded();
  await shot("lab-machines");
  for (const [lab, button] of [["packages", "Make the plan"], ["signals", "Run the day"], ["waves", "Run both releases"], ["firewall", "Apply"]]) {
    await open(lab);
    await press(button);
    await shot(`lab-${lab}`);
    await page.locator("#tables").scrollIntoViewIfNeeded();
    await page.mouse.wheel(0, 500);
    await page.waitForTimeout(300);
    await shot(`lab-${lab}-result`);
  }
});
