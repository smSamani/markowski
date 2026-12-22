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
    if (url.origin === 'http://renderer.test' && /^fonts\/Vazir\/Vazir-(Regular|Medium|Bold)\.ttf$/.test(filename)) {
      return route.fulfill({ path: path.join(root, filename), contentType: 'font/ttf' });
    }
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

test('Persian reading layout preserves direction, source offsets and stable paragraph spacing', async t => {
  const page = await renderer(t);
  const source = (await fs.readFile(path.join(root, 'TestDocuments/reading-review-fa.md'), 'utf8')).replace(/\n/g, '\r\n');
  await page.setViewportSize({ width: 760, height: 900 });
  await page.evaluate(source => renderDocument(source, 'md', false), source);
  const rows = page.locator('#content > .mv-block');
  assert.equal(await rows.count(), 9);
  const paragraphs = page.locator('.mv-block > p');
  assert.equal(await page.locator('h1').evaluate(el => getComputedStyle(el).direction), 'rtl');
  assert.equal(await paragraphs.last().evaluate(el => getComputedStyle(el).direction), 'ltr');
  assert.equal(await page.locator('ol').evaluate(el => getComputedStyle(el).direction), 'rtl');
  assert.equal(await page.locator('pre').evaluate(el => getComputedStyle(el).direction), 'ltr');
  const first = await paragraphs.nth(1).boundingBox();
  const next = await paragraphs.nth(2).boundingBox();
  assert.ok(next.y - first.y - first.height >= 6 && next.y - first.y - first.height <= 18);
  const gap = page.locator('.mv-block:has(> p)').nth(1).locator('+ .mv-gap');
  await gap.hover();
  assert.equal((await paragraphs.nth(2).boundingBox()).y, next.y);
  const last = rows.last();
  const [start, length] = await last.evaluate(el => [Number(el.dataset.mvStart), Number(el.dataset.mvLength)]);
  assert.equal(source.slice(start, start + length).trim(), '~~~text\r\nreport_status = "draft"\r\n~~~');
  const pageWidth = await page.evaluate(() => document.documentElement.scrollWidth);
  assert.equal(pageWidth, 760);
});

test('explicit direction and table alignment survive mixed-language prose', async t => {
  const page = await renderer(t);
  const source = '<div dir="rtl" markdown="1">\n\n# English title\n\nEnglish body\n\n</div>\n\nOutside paragraph\n\n| نام | Code |\n| :---: | --- |\n| امضا | Done |';
  await page.evaluate(source => renderDocument(source, 'md', false), source);
  const style = selector => page.locator(selector).first().evaluate(el => {
    const style = getComputedStyle(el);
    return [style.direction, style.textAlign];
  });
  assert.equal((await style('h1'))[0], 'rtl');
  assert.equal((await style('p:text-is("Outside paragraph")'))[0], 'ltr');
  assert.deepEqual(await style('td'), ['rtl', 'center']);
  assert.equal((await style('td:last-child'))[0], 'ltr');
  assert.equal(await page.locator('#content > .mv-block').count(), 4);
});

test('a blank insertion between Persian paragraphs opens an editor at the source offset', async t => {
  const page = await renderer(t);
  const result = await page.evaluate(async () => {
    let message;
    window.webkit = { messageHandlers: { markview: { postMessage: value => { message = value; } } } };
    const initial = 'یک\r\n\r\nدو';
    await renderDocument(initial, 'md', false);
    insertBlockAt(2, BLOCK_TEMPLATES.find(template => template.id === 'paragraph'));
    const expanded = initial.slice(0, message.at) + message.text + initial.slice(message.at);
    await renderDocument(expanded, 'md', false);
    const input = document.querySelector('.mv-block-editor');
    input.value = 'سه';
    commitBlockEdit();
    const edited = expanded.slice(0, message.start) + message.text + expanded.slice(message.start + message.length);
    await renderDocument(edited, 'md', false);
    return Array.from(document.querySelectorAll('.mv-block > p'), p => p.textContent);
  });
  assert.deepEqual(result, ['یک', 'سه', 'دو']);
});

test('Preview loads bundled Vazir and both block actions stay reachable in a narrow pane', async t => {
  const page = await renderer(t);
  await page.evaluate(() => renderDocument('# نتیجه\n\nA second paragraph', 'md', false));
  const loaded = await page.evaluate(async () => {
    const faces = await Promise.all([document.fonts.load('400 15px Vazir'), document.fonts.load('700 24px Vazir')]);
    return faces.every(group => group.some(face => face.status === 'loaded'));
  });
  assert.ok(loaded);
  for (const width of [280, 360, 640, 1100]) {
    await page.setViewportSize({width, height: 560});
    const heading = page.locator('h1');
    await heading.hover();
    for (const action of ['copy', 'delete']) {
      const button = page.locator('.mv-block-actions').first().locator('[data-mv-action="' + action + '"]');
      const rect = await button.boundingBox();
      assert.ok(rect.x >= 0 && rect.x + rect.width <= width);
      await button.click({ trial: true, timeout: 2000 });
    }
  }
});

test('zoom is interruptible, keeps the same document nodes, and respects Reduce Motion', async t => {
  const page = await renderer(t);
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.evaluate(async () => {
    await renderDocument('# گزارش\n\nReading position', 'md', false);
    window.previousHeading = document.querySelector('h1');
    setZoom(1.15);
    setZoom(1.3);
  });
  assert.equal(await page.evaluate(() => Number(document.body.style.zoom)), 1.3);
  await page.evaluate(() => Promise.all(document.getElementById('content').getAnimations().map(a => a.finished)));
  assert.ok(await page.evaluate(() => window.previousHeading === document.querySelector('h1')));
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.evaluate(() => setZoom(1));
  assert.equal(await page.evaluate(() => document.getElementById('content').getAnimations().length), 0);
});

test('an initial click on either overhanging edge of Add block opens its insertion menu', async t => {
  const page = await renderer(t);
  for (const edge of ['top', 'bottom']) {
    await page.mouse.move(0, 0);
    await page.evaluate(() => renderDocument('First paragraph\n\nSecond paragraph', 'md', false));
    const gap = page.locator('.mv-block + .mv-gap').first();
    const button = gap.locator('button');
    const box = await button.boundingBox();
    const strip = await gap.boundingBox();
    const y = edge === 'top' ? box.y + 2 : box.y + box.height - 2;
    assert.ok(y < strip.y || y > strip.y + strip.height);
    await page.mouse.click(box.x + box.width / 2, y);
    await page.locator('.mv-insert-menu.visible').waitFor({ timeout: 2000 });
    await page.mouse.click(0, 0);
  }
});

test('Find follows visible Persian phrases across formatting and skips hidden link destinations', async t => {
  const page = await renderer(t);
  const result = await page.evaluate(async () => {
    await renderDocument('## نقطه **شروع**\n\n[متن](نقطه%20شروع)\n\nنقطه شروع\n\nيك‌بار C++', 'md', false);
    const before = document.querySelector('#content').textContent;
    const count = highlightSearchMatches('نقطه شروع', 0);
    const current = () => Array.from(document.querySelectorAll('.markview-search-current'), el => el.textContent).join('');
    const first = current();
    setCurrentSearchMatch(1);
    const second = document.querySelector('.markview-search-current')?.closest('p')?.textContent;
    const variant = highlightSearchMatches('یک بار', 0);
    const literal = highlightSearchMatches('C++', 0);
    clearSearchHighlights();
    return { count, first, second, variant, literal, restored: before === document.querySelector('#content').textContent,
      marks: document.querySelectorAll('.markview-search-match').length };
  });
  assert.deepEqual(result, { count: 2, first: 'نقطه شروع', second: 'نقطه شروع', variant: 1, literal: 1, restored: true, marks: 0 });
});

test('Find scrolls to the requested occurrence and ignores toolbar labels', async t => {
  const page = await renderer(t);
  const result = await page.evaluate(async () => {
    await renderDocument('target\n\n' + 'long paragraph\n\n'.repeat(60) + 'last target', 'md', false);
    const count = highlightSearchMatches('target', 0);
    setCurrentSearchMatch(1);
    const rect = document.querySelector('.markview-search-current').getBoundingClientRect();
    return { count, visible: rect.top >= 0 && rect.bottom <= innerHeight, tools: highlightSearchMatches('Add block', 0) };
  });
  assert.deepEqual(result, { count: 2, visible: true, tools: 0 });
});
