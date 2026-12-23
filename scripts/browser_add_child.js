// LLL-1053: one-line "Add child" field on the issue page creates a child issue
// on Enter, updates the list and done/total live, and renders no progress bar.
async page => {
  const web = '__WEB__';
  const team = '__TEAM__';
  const parentKey = '__KEY__';
  const origin = web.replace(/^(https?:\/\/[^/]+).*$/, '$1');

  const ready = page.waitForResponse(r => r.url().startsWith(`${origin}/events?page=issue`));
  await page.goto(`${origin}/t/${team}/issue/${parentKey}`);
  await ready;

  const input = page.locator('#add-child-title');
  await input.waitFor({state: 'visible'});
  if (await page.locator('progress, [role="progressbar"]').count() !== 0) {
    throw new Error('progress bar should not exist on issue page');
  }

  // Create first child on Enter.
  await input.fill('First live child');
  await input.press('Enter');
  await page.locator('.issue-children h2').getByText('0/1 done').waitFor();
  await page.locator('.issue-children a').getByText('First live child').waitFor();
  await page.waitForFunction(() => document.getElementById('add-child-title')?.value === '');

  // Create second child on Enter; verify idempotency_key survives a live parent
  // update AND a lost reply (morph before retry) without creating duplicates.
  await input.fill('Second live child');
  const keyBefore = await page.locator('#add-child-form input[name="idempotency_key"]').inputValue();
  if (!keyBefore) throw new Error('idempotency_key was empty after typing child title');

  const prioResp = await page.request.post(`${origin}/priority`, {
    headers: {Origin: origin},
    form: {key: parentKey, priority: 'high'},
  });
  if (!prioResp.ok()) throw new Error(`parent priority update failed: ${prioResp.status()}`);
  await page.waitForFunction(() => document.querySelector('#prio-form select')?.value === 'high');

  const keyAfterMorph = await page.locator('#add-child-form input[name="idempotency_key"]').inputValue();
  if (keyAfterMorph !== keyBefore) {
    throw new Error(`live morph changed idempotency_key from ${JSON.stringify(keyBefore)} to ${JSON.stringify(keyAfterMorph)}`);
  }
  if (await input.inputValue() !== 'Second live child') {
    throw new Error('live morph lost child title draft');
  }

  // Simulate a lost reply: let the first POST reach the server, return an empty
  // 204 so the draft stays, wait for the SSE morph, then press Enter again.
  let intercepted = false;
  await page.route('**/create', async (route) => {
    if (!intercepted && route.request().method() === 'POST') {
      intercepted = true;
      await route.fetch();
      await route.fulfill({status: 204, body: ''});
      return;
    }
    await route.continue();
  });
  try {
    await input.press('Enter');
    await page.locator('.issue-children h2').getByText('0/2 done').waitFor();
    await page.locator('.issue-children a').getByText('Second live child').waitFor();
    const keyAfterLostReply = await page.locator('#add-child-form input[name="idempotency_key"]').inputValue();
    if (keyAfterLostReply !== keyBefore) {
      throw new Error(`lost-reply morph changed idempotency_key from ${JSON.stringify(keyBefore)} to ${JSON.stringify(keyAfterLostReply)}`);
    }
    // Retry Enter with the same key: must reuse the child, not file a third one.
    await input.press('Enter');
    await page.waitForFunction(() => document.getElementById('add-child-title')?.value === '');
  } finally {
    await page.unroute('**/create');
  }

  if (await page.locator('.issue-children a').count() !== 2) {
    throw new Error(`expected 2 children after lost-reply retry, got ${await page.locator('.issue-children a').count()}`);
  }
  if (await page.locator('progress, [role="progressbar"]').count() !== 0) {
    throw new Error('progress bar appeared after adding children');
  }

  // Mark the first child done and confirm live done/total updates to 1/2 done.
  const firstChildKey = (await page.locator('.issue-children a .child-key').first().textContent()).trim();
  const resp = await page.request.post(`${origin}/state`, {
    headers: {Origin: origin},
    form: {key: firstChildKey, state: 'done'},
  });
  if (!resp.ok()) throw new Error(`state update for child failed: ${resp.status()}`);
  await page.locator('.issue-children h2').getByText('1/2 done').waitFor();

  // Check mobile viewport has no horizontal overflow.
  const prevViewport = page.viewportSize() || {width: 1280, height: 720};
  try {
    await page.setViewportSize({width: 390, height: 844});
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) {
      throw new Error('issue page with Add child field overflows at 390px');
    }
  } finally {
    await page.setViewportSize(prevViewport);
  }

  return 'add child browser passed';
}
