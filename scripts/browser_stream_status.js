async page => {
  // LLL-1005: the page says when live updates pause or stop, stays quiet when
  // the tab is hidden and shown, and never takes a draft or the focus.
  const base = await page.evaluate(() => location.origin);
  const strip = page.locator('#stream-status');
  const reload = strip.getByRole('button', {name: 'Reload'});
  const context = page.context();
  let mode = 'live';
  const answer = route => mode === 'live' ? route.continue()
    : mode === 'ended' ? route.fulfill({status: 204}) : route.abort('connectionrefused');
  const check = (ok, message) => { if (!ok) throw new Error(message); };
  await page.route('**/events?*', answer);
  for (const [name, path] of [['board', '/t/SSE58/'], ['issue', '/issue/SSE58-1']]) {
    mode = 'live';
    await page.setViewportSize({width: 1440, height: 900});
    const snapshot = page.waitForResponse(r => r.url().includes('/events?'));
    await page.goto(base + path);
    await snapshot;
    // Hiding closes the stream and showing reopens it, as Datastar does for a real tab.
    await page.evaluate(() => {
      let hidden = false;
      Object.defineProperty(document, 'hidden', {get: () => hidden});
      window.tab = value => { hidden = value; document.dispatchEvent(new Event('visibilitychange')); };
      window.shown = 0;
      new MutationObserver(() => { if (!document.getElementById('stream-status').hidden) window.shown++; })
        .observe(document.getElementById('stream-status'), {attributes: true});
    });
    // The stream fails, then the tab is hidden past the 3 s grace, then the
    // server is back before the tab is shown.
    mode = 'down';
    await page.evaluate(() => { tab(true); tab(false); });
    await page.waitForTimeout(500);
    await page.evaluate(() => tab(true));
    await page.waitForTimeout(3500);
    mode = 'live';
    await page.evaluate(() => { tab(false); dispatchEvent(new Event('offline')); });
    // Longer than the 3 s grace, so a timer left running would show here. The
    // offline event alone says nothing while the server still answers.
    await page.waitForTimeout(3500);
    check(await page.evaluate(() => window.shown) === 0, `${name}: the strip flashed for a tab switch or a reachable server`);

    await context.setOffline(true);
    await strip.getByText('Live updates paused. Reconnecting.', {exact: true}).waitFor();
    await context.setOffline(false);
    await strip.waitFor({state: 'hidden'});

    const draft = page.locator(name === 'issue' ? '#comment-form textarea' : '#new-title');
    await draft.fill('Unfinished words');
    const kept = async when => {
      check(await draft.inputValue() === 'Unfinished words', `${name}: lost the draft ${when}`);
      check(await draft.evaluate(el => el === document.activeElement), `${name}: lost the focus ${when}`);
    };
    mode = 'down';
    await page.evaluate(() => { tab(true); tab(false); });
    await strip.getByText('Live updates paused. Reconnecting.', {exact: true}).waitFor({timeout: 5000});
    check(!await reload.isVisible(), `${name}: paused offers Reload`);
    await kept('when the strip appeared');
    for (const width of [1440, 390]) {
      await page.setViewportSize({width, height: 900});
      await page.screenshot({path: `/tmp/lll-1005-paused-${name}-${width}.png`});
      check(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${name}: overflow at ${width}`);
    }
    await page.setViewportSize({width: 1440, height: 900});
    mode = 'live';
    await strip.waitFor({state: 'hidden'});
    await kept('when the strip went away');

    // A 204 tells Datastar to stop for good; only a reload brings updates back.
    mode = 'ended';
    await page.evaluate(() => { tab(true); tab(false); });
    await strip.getByText('Live updates stopped.', {exact: true}).waitFor();
    for (const width of [1440, 390]) {
      await page.setViewportSize({width, height: 900});
      await page.screenshot({path: `/tmp/lll-1005-stopped-${name}-${width}.png`});
    }
    mode = 'live';
    await Promise.all([page.waitForEvent('load'), reload.click()]);
    check(await page.evaluate(() => window.tab === undefined), `${name}: Reload did not reload`);
    check(!await strip.isVisible(), `${name}: the strip is up on a fresh page`);
  }
  await page.unroute('**/events?*', answer);
  return 'Stream status browser passed';
}
