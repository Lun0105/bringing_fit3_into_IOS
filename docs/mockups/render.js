// Renders the mockups to ../images/*.png. Run: node docs/mockups/render.js
const { chromium } = require('playwright');
const path = require('path');
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2 });
  for (const name of ['health', 'sleep', 'band']) {
    await page.goto('file://' + path.join(__dirname, name + '.html'));
    await page.screenshot({ fullPage: true, path: path.join(__dirname, '..', 'images', 'screen-' + name + '.png') });
  }
  await browser.close();
})();
