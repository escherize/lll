// LLL-1068: issue page folds runs of >= 5 consecutive bot comments (newest open,
// Show all N button), never hides asks or human replies, and keeps ?raw + search complete.
async page => {
  const web = '__WEB__';
  const team = '__TEAM__';
  const key = '__KEY__';
  const needle = '__NEEDLE__';
  const origin = web.replace(/^(https?:\/\/[^/]+).*$/, '$1');

  await page.goto(`${origin}/t/${team}/issue/${key}`);
  await page.locator('#comments').waitFor({state: 'visible'});

  // Open ask ("Needs a human") and human reply are visible immediately.
  await page.locator('.issue-asks').getByText('Should we ship this?').waitFor({state: 'visible'});
  await page.locator('#comments .comment').getByText('Human reply stays visible').waitFor({state: 'visible'});

  // Folded run of 6 bot comments: newest (#6) visible, older 5 hidden, Show all 6 button present.
  const toggle = page.locator('#comments .bot-fold-toggle');
  await toggle.waitFor({state: 'visible'});
  if ((await toggle.textContent()).trim() !== 'Show all 6') {
    throw new Error(`expected 'Show all 6', got ${JSON.stringify(await toggle.textContent())}`);
  }
  if (await toggle.getAttribute('aria-expanded') !== 'false') {
    throw new Error('fold toggle should start with aria-expanded="false"');
  }
  await page.locator('#comments .comment').getByText('Bot progress 6').waitFor({state: 'visible'});
  if (await page.locator('#comments .comment', {hasText: needle}).isVisible()) {
    throw new Error('older folded bot comment should be hidden initially');
  }

  // Clicking Show all 6 reveals all 6 bot comments and toggles aria-expanded.
  await toggle.click();
  await page.locator('#comments .comment', {hasText: needle}).waitFor({state: 'visible'});
  if (await toggle.getAttribute('aria-expanded') !== 'true') {
    throw new Error('fold toggle should set aria-expanded="true" after click');
  }
  for (let i = 1; i <= 6; i++) {
    if (!await page.locator('#comments .comment', {hasText: `Bot progress ${i}`}).isVisible()) {
      throw new Error(`Bot progress ${i} was not visible after Show all`);
    }
  }

  // ?raw shows every bot comment, even folded ones.
  const rawResp = await page.request.get(`${origin}/t/${team}/issue/${key}?raw`);
  if (!rawResp.ok()) throw new Error(`?raw returned ${rawResp.status()}`);
  const rawText = await rawResp.text();
  for (let i = 1; i <= 6; i++) {
    if (!rawText.includes(`Bot progress ${i}`)) throw new Error(`?raw missing Bot progress ${i}`);
  }
  if (!rawText.includes(needle)) throw new Error('?raw missing folded bot comment token');

  // Search finds the folded bot comment.
  await page.goto(`${origin}/t/${team}/search?q=${encodeURIComponent(needle)}`);
  await page.locator('#search-results').getByText(key).waitFor({state: 'visible'});

  // 390px mobile viewport has no horizontal overflow on the folded issue page.
  const prevViewport = page.viewportSize() || {width: 1280, height: 720};
  try {
    await page.setViewportSize({width: 390, height: 844});
    await page.goto(`${origin}/t/${team}/issue/${key}`);
    await page.locator('#comments .bot-fold-toggle').waitFor({state: 'visible'});
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) {
      throw new Error('issue page with folded bot comments overflows at 390px');
    }
  } finally {
    await page.setViewportSize(prevViewport);
  }

  return 'bot fold browser passed';
}
