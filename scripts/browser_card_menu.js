// LLL-1052: each board card has a ··· menu with safe actions only (keyboard + touch),
// and the issue page has a Copy key button.
async page => {
  const web = '__WEB__';
  const team = '__TEAM__';
  const key = '__KEY__';
  const origin = web.replace(/^(https?:\/\/[^/]+).*$/, '$1');
  await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], {origin});

  await page.goto(`${origin}/t/${team}/`);
  const trigger = page.locator(`.card-menu-btn[data-card-menu="${key}"]`);
  await trigger.waitFor({state: 'visible'});

  // 1. Keyboard path: open with Enter, inspect items (safe actions only), navigate with arrows, close with Escape.
  await trigger.focus();
  await trigger.press('Enter');
  const menu = page.locator('#card-menu');
  await menu.waitFor({state: 'visible'});
  if (await trigger.getAttribute('aria-expanded') !== 'true') {
    throw new Error('card menu trigger aria-expanded not true when open');
  }
  const items = await menu.locator('[role="menuitem"]').allTextContents();
  const joined = items.join(' | ').toLowerCase();
  for (const safe of ['copy key', 'copy link', 'open issue', 'copy agent instructions']) {
    if (!joined.includes(safe)) throw new Error(`missing safe action ${safe}: ${items.join(', ')}`);
  }
  for (const unsafe of ['close', 'delete', 'revoke', 'release', 'cancel']) {
    if (joined.includes(unsafe)) throw new Error(`destructive action ${unsafe} found in card menu: ${items.join(', ')}`);
  }
  const firstAction = await page.evaluate(() => document.activeElement?.dataset.cardAction);
  if (firstAction !== 'copy-key') throw new Error(`expected first focus on copy-key, got ${firstAction}`);

  await page.keyboard.press('ArrowDown');
  const secondAction = await page.evaluate(() => document.activeElement?.dataset.cardAction);
  if (secondAction !== 'copy-link') throw new Error(`ArrowDown expected copy-link, got ${secondAction}`);

  await page.keyboard.press('End');
  const lastAction = await page.evaluate(() => document.activeElement?.dataset.cardAction);
  if (lastAction !== 'copy-agent') throw new Error(`End expected copy-agent, got ${lastAction}`);

  await page.keyboard.press('Home');
  const homeAction = await page.evaluate(() => document.activeElement?.dataset.cardAction);
  if (homeAction !== 'copy-key') throw new Error(`Home expected copy-key, got ${homeAction}`);

  await page.keyboard.press('Escape');
  await menu.waitFor({state: 'hidden'});
  const focusedBack = await page.evaluate((k) => document.activeElement?.dataset.cardMenu === k, key);
  if (!focusedBack) throw new Error('Escape did not restore focus to card menu trigger');

  // Keyboard activation of Copy key, Copy link, Copy agent instructions.
  await page.evaluate(() => navigator.clipboard.writeText('before-key'));
  await trigger.press('ArrowDown');
  await menu.waitFor({state: 'visible'});
  await page.keyboard.press('Enter');
  await menu.waitFor({state: 'hidden'});
  if (await page.evaluate(() => navigator.clipboard.readText()) !== key) {
    throw new Error('card menu Copy key did not copy issue key');
  }

  await trigger.click();
  await menu.waitFor({state: 'visible'});
  await menu.locator('[data-card-action="copy-link"]').click();
  await menu.waitFor({state: 'hidden'});
  const copiedLink = await page.evaluate(() => navigator.clipboard.readText());
  if (copiedLink !== `${origin}/t/${team}/issue/${key}`) {
    throw new Error(`card menu Copy link copied ${copiedLink}`);
  }

  await trigger.click();
  await menu.waitFor({state: 'visible'});
  await menu.locator('[data-card-action="copy-agent"]').click();
  await menu.waitFor({state: 'hidden'});
  const copiedAgent = await page.evaluate(() => navigator.clipboard.readText());
  if (!copiedAgent.includes(`## Your issue: ${key}`) || !copiedAgent.includes(`lll issue claim ${key}`)) {
    throw new Error(`card menu Copy agent instructions missing issue block:\n${copiedAgent}`);
  }

  // 2. Touch path: real Chromium touch emulation at mobile viewport width (390px).
  const cdp = await page.context().newCDPSession(page);
  const prevViewport = page.viewportSize() || {width: 1280, height: 720};
  const tapEl = async (loc) => {
    await loc.scrollIntoViewIfNeeded();
    const box = await loc.boundingBox();
    if (!box) throw new Error('touch target has no bounding box');
    const x = Math.round(box.x + box.width / 2);
    const y = Math.round(box.y + box.height / 2);
    await cdp.send('Input.dispatchTouchEvent', {type: 'touchStart', touchPoints: [{x, y}]});
    await cdp.send('Input.dispatchTouchEvent', {type: 'touchEnd', touchPoints: []});
  };
  try {
    await cdp.send('Emulation.setTouchEmulationEnabled', {enabled: true, maxTouchPoints: 5});
    await page.setViewportSize({width: 390, height: 844});
    await page.goto(`${origin}/t/${team}/`);
    const touchTrigger = page.locator(`.card-menu-btn[data-card-menu="${key}"]`);
    await touchTrigger.waitFor({state: 'visible'});
    await tapEl(touchTrigger);
    await menu.waitFor({state: 'visible'});
    // Tapping ··· must stay on the board rather than following the card link.
    if (page.url().includes(`/issue/${key}`)) {
      throw new Error('touch tap on ··· navigated away instead of opening menu');
    }
    await tapEl(menu.locator('[data-card-action="open"]'));
    await page.waitForURL(new RegExp(`/issue/${key}$`));
    await page.locator('#copy-key').waitFor({state: 'visible'});
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) {
      throw new Error('issue page overflows horizontally at 390px with Copy key button');
    }
  } finally {
    await cdp.send('Emulation.setTouchEmulationEnabled', {enabled: false}).catch(() => {});
    await cdp.detach().catch(() => {});
    await page.setViewportSize(prevViewport);
  }

  // 3. Issue page Copy key button (including clipboard verification and label feedback).
  await page.goto(`${origin}/t/${team}/issue/${key}`);
  const copyKeyBtn = page.locator('#copy-key');
  await copyKeyBtn.waitFor({state: 'visible'});
  await page.evaluate(() => navigator.clipboard.writeText('before-issue-copy-key'));
  await copyKeyBtn.click();
  await page.waitForFunction(() => document.getElementById('copy-key')?.textContent === 'Copied');
  if (await page.evaluate(() => navigator.clipboard.readText()) !== key) {
    throw new Error('issue page Copy key did not put key on clipboard');
  }
  await page.waitForFunction(() => document.getElementById('copy-key')?.textContent === 'Copy key');

  return 'card menu browser passed';
}
