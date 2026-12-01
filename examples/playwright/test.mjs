import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { once } from "node:events";
import { chromium } from "playwright-core";

const html = readFileSync(new URL("./index.html", import.meta.url), "utf8");
const server = createServer((_req, res) => {
  res.writeHead(200, { "content-type": "text/html; charset=utf-8" });
  res.end(html);
});
server.listen(0, "127.0.0.1");
await once(server, "listening");
const { port } = server.address();

let browser;
try {
  browser = await chromium.launch({
    headless: true,
    args: ["--no-sandbox", "--disable-gpu", "--disable-dev-shm-usage"],
  });
  const page = await browser.newPage();
  await page.goto(`http://127.0.0.1:${port}/`);
  const title = await page.title();
  if (title !== "Hermetic") {
    console.error(`unexpected title: ${title}`);
    process.exit(1);
  }
  console.log("playwright-ok");
} catch (error) {
  console.error(error);
  process.exit(1);
} finally {
  if (browser) await browser.close();
  server.close();
}
