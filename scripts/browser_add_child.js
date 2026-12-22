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

  // Create second child on Enter; verify count updates to 0/2 done and still no progress bar.
  await input.fill('Second live child');
  await input.press('Enter');
  await page.locator('.issue-children h2').getByText('0/2 done').waitFor();
  await page.locator('.issue-children a').getByText('Second live child').waitFor();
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
