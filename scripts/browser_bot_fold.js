// LLL-1068: issue page folds runs of >= 5 consecutive bot comments (newest open,
// Show all N button), never hides asks or human replies, preserves scroll & Hide
// older across live updates when #comment-<id> is in the URL, and keeps ?raw + search complete.
async page => {
  const web = '__WEB__';
  const team = '__TEAM__';
  const key = '__KEY__';
  const needle = '__NEEDLE__';
  const origin = web.replace(/^(https?:\/\/[^/]+).*$/, '$1');

  const ready = page.waitForResponse(r => r.url().startsWith(`${origin}/events?page=issue`));
  await page.goto(`${origin}/t/${team}/issue/${key}`);
  await ready;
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
  const controlsId = await toggle.getAttribute('aria-controls');
  if (!controlsId || await page.locator(`#${controlsId}`).count() !== 1) {
    throw new Error(`invalid aria-controls on fold toggle: ${controlsId}`);
  }
  await page.locator('#comments .comment').getByText('Bot progress 6').waitFor({state: 'visible'});
  const firstComment = page.locator('#comments .comment', {hasText: needle});
  const firstId = await firstComment.getAttribute('id');
  if (!firstId) throw new Error('missing id on first folded bot comment');
  if (await firstComment.isVisible()) {
    throw new Error('older folded bot comment should be hidden initially');
  }

  // Clicking Show all 6 reveals all 6 bot comments and toggles aria-expanded.
  await toggle.click();
  await firstComment.waitFor({state: 'visible'});
  if (await toggle.getAttribute('aria-expanded') !== 'true') {
    throw new Error('fold toggle should set aria-expanded="true" after click');
  }
  for (let i = 1; i <= 6; i++) {
    if (!await page.locator('#comments .comment', {hasText: `Bot progress ${i}`}).isVisible()) {
      throw new Error(`Bot progress ${i} was not visible after Show all`);
    }
  }

  // Hash link + live update regression: opening at #comment-<folded> expands it once,
  // but scrolling down and receiving a live SSE update must neither scroll back nor
  // reopen the fold after clicking "Hide older".
  const prevViewport = page.viewportSize() || {width: 1280, height: 720};
  try {
    await page.setViewportSize({width: 1280, height: 420});
    // Leave the issue page first so navigating to #comment-<id> is a real page load.
    await page.goto(`${origin}/t/${team}/`);
    const hashReady = page.waitForResponse(r => r.url().startsWith(`${origin}/events?page=issue`));
    await page.goto(`${origin}/t/${team}/issue/${key}#${firstId}`);
    await hashReady;
    await page.locator(`#${firstId}`).waitFor({state: 'visible'});
    const scrolledTo = await page.evaluate(() => {
      const wrap = document.querySelector('.issue-wrap');
      wrap.scrollTop = wrap.scrollHeight;
      return wrap.scrollTop;
    });
    if (scrolledTo < 100) throw new Error(`expected scrollable issue-wrap, got scrollTop=${scrolledTo}`);

    const p1 = await page.request.post(`${origin}/priority`, {
      headers: {Origin: origin}, form: {key, priority: 'high'},
    });
    if (!p1.ok()) throw new Error(`priority update 1 failed: ${p1.status()}`);
    await page.waitForFunction(() => document.querySelector('#prio-form select')?.value === 'high');
    const afterUpdateScroll = await page.evaluate(() => document.querySelector('.issue-wrap').scrollTop);
    if (Math.abs(afterUpdateScroll - scrolledTo) > 40) {
      throw new Error(`live update scrolled away from reading position: before=${scrolledTo}, after=${afterUpdateScroll}`);
    }

    // Click "Hide older" while hash is still in the URL, then send another live update.
    await page.locator('#comments .bot-fold-toggle').click();
    if (await page.locator('#comments .bot-fold-toggle').getAttribute('aria-expanded') !== 'false') {
      throw new Error('Hide older did not collapse fold');
    }
    if (await page.locator(`#${firstId}`).isVisible()) {
      throw new Error('Hide older left folded comment visible');
    }
    const p2 = await page.request.post(`${origin}/priority`, {
      headers: {Origin: origin}, form: {key, priority: 'medium'},
    });
    if (!p2.ok()) throw new Error(`priority update 2 failed: ${p2.status()}`);
    await page.waitForFunction(() => document.querySelector('#prio-form select')?.value === 'medium');
    if (await page.locator('#comments .bot-fold-toggle').getAttribute('aria-expanded') !== 'false') {
      throw new Error('live update reopened fold after Hide older');
    }
    if (await page.locator(`#${firstId}`).isVisible()) {
      throw new Error('live update revealed folded comment after Hide older');
    }
  } finally {
    await page.setViewportSize(prevViewport);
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
