// Renders assets/og/og.html to a 1200x630 JPEG (default docs/og.jpg).
// Usage, from the repo root: node scripts/og/render.js [out.jpg]
// Files are served to the page through a Playwright route on a fake https origin,
// because browsers refuse web fonts loaded over file://. No server is started.
const { chromium } = require('playwright');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..', '..');
const out = path.resolve(process.argv[2] || path.join(root, 'docs', 'og.jpg'));
const origin = 'https://og.invalid';
const types = { '.html': 'text/html', '.jpg': 'image/jpeg', '.png': 'image/png', '.woff2': 'font/woff2' };

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1200, height: 630 } });
  await page.route(origin + '/**', route => {
    const file = path.join(root, decodeURIComponent(new URL(route.request().url()).pathname));
    if (!file.startsWith(root + path.sep) || !fs.existsSync(file)) return route.fulfill({ status: 404 });
    route.fulfill({ body: fs.readFileSync(file), contentType: types[path.extname(file)] || 'application/octet-stream' });
  });
  const failed = [];
  page.on('requestfailed', request => failed.push(request.url()));
  page.on('response', response => { if (!response.ok()) failed.push(response.url()); });
  await page.goto(origin + '/assets/og/og.html', { waitUntil: 'networkidle' });
  await page.evaluate(() => document.fonts.ready);
  const fonts = await page.evaluate(() => [...document.fonts].filter(f => f.status !== 'loaded').map(f => f.family));
  if (failed.length || fonts.length) {
    console.error('Missing resources:', failed, 'fonts not loaded:', fonts);
    process.exit(1);
  }
  await page.screenshot({ path: out, type: 'jpeg', quality: 90 });
  await browser.close();
  console.log('Wrote ' + out);
})();
