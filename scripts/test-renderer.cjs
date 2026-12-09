// Run with Node and Playwright. CHROMIUM_PATH can point to a system Chromium.
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '..');
const resources = path.join(root, 'MarkView/Resources');
let browser;

before(async () => {
  browser = await chromium.launch({ executablePath: process.env.CHROMIUM_PATH });
});
after(async () => { await browser?.close(); });

async function renderer(t) {
  const page = await browser.newPage();
  t.after(() => page.close());
  const errors = [];
  page.on('pageerror', error => errors.push(error.message));
  t.after(() => assert.deepEqual(errors, []));
  // Serve only the shipped assets in memory, including on managed browsers
  // that disallow direct file navigation. Fixtures cannot fetch remote assets.
  await page.route('**/*', async route => {
    const url = new URL(route.request().url());
    const filename = url.pathname.slice(1);
    if (url.origin !== 'http://renderer.test' ||
        !['renderer.html', 'renderer.css', 'marked.min.js', 'mermaid.min.js'].includes(filename)) {
      return route.abort();
    }
    return route.fulfill({ path: path.join(resources, filename) });
  });
  await page.goto('http://renderer.test/renderer.html');
  return page;
}

for (const [name, selectors] of [
  ['basic.md', ['h1', 'strong']],
  ['full-markdown.md', ['table', 'input[type=checkbox]:disabled', '.mermaid svg']],
  ['flowchart.mmd', ['.mermaid svg .node']],
  ['sequence.mmd', ['.mermaid svg .actor']],
  ['invalid.mmd', ['.render-error .view-source-btn']],
]) {
  test(name, async t => {
    const page = await renderer(t);
    const source = await fs.readFile(path.join(root, 'TestDocuments', name), 'utf8');
    await page.evaluate(([source, name]) => renderDocument(source, name.split('.').pop(), name === 'full-markdown.md'), [source, name]);
    for (const selector of selectors) {
      assert.ok(await page.locator('#content ' + selector).count(), name + ' should render ' + selector);
    }
  });
}

test('a late diagram error preserves the newer Markdown preview', async t => {
  const page = await renderer(t);
  const result = await page.evaluate(async () => {
    let fail;
    mermaid.render = () => new Promise((_, reject) => { fail = reject; });
    const stale = renderDocument('invalid diagram', 'mmd', false);
    await renderDocument('# یادداشت تازه', 'md', false);
    fail(new Error('Invalid diagram'));
    await stale;
    return document.querySelector('#content h1')?.textContent;
  });
  assert.equal(result, 'یادداشت تازه');
});
