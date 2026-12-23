// Creates docs/Benutzerhandbuch.pdf from quelle.html. Requires Node.js with Playwright and Chromium.
const path = require('path');
const { pathToFileURL } = require('url');
const { chromium } = require('playwright');

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage();
  await page.goto(pathToFileURL(path.join(__dirname, 'quelle.html')).href);
  const broken = await page.evaluate(() => [...document.images].filter((image) => !image.naturalWidth).map((image) => image.src));
  if (broken.length) throw new Error(`Missing images: ${broken.join(', ')}`);
  await page.pdf({
    path: path.join(__dirname, '..', 'Benutzerhandbuch.pdf'),
    preferCSSPageSize: true, printBackground: true, tagged: true, outline: true,
  });
  await browser.close();
})().catch((error) => { console.error(error); process.exit(1); });
