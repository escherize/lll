// LLL-531/532, LLL-1026: '?' sheet, '/' to search or jump palette, and g-chords to rail rows.
// Every negative here is a keypress that must NOT act: a shortcut that eats
// a letter meant for a field is worse than no shortcut at all.
//
// e2e_web.sh substitutes the base URL.
async page => {
  const base = '__WEB__';
  // run-code has no URL global, so the page reports its own path.
  const path = () => page.evaluate(() => location.pathname);

  await page.goto(base + '/');
  // The board may redirect to its team (/t/ENG/); every 'stayed put' check
  // compares against where it actually landed.
  const home = await path();
  const issueHref = await page.locator('#board a.card').first().getAttribute('href');

  // LLL-1025: first Tab reveals the skip link, Enter lands on #main-content,
  // and 'c' and 'g' shortcuts still work from there.
  await page.keyboard.press('Tab');
  if (!await page.evaluate(() => document.activeElement?.classList.contains('skip-link'))) {
    throw new Error('first Tab did not focus .skip-link');
  }
  await page.keyboard.press('Enter');
  if (await page.evaluate(() => document.activeElement?.id) !== 'main-content') {
    throw new Error('Enter on skip link did not focus #main-content');
  }
  await page.keyboard.press('c');
  await page.locator('#ni-form').waitFor({state: 'visible'});
  await page.keyboard.press('Escape');
  await page.locator('#ni-form').waitFor({state: 'hidden'});
  await page.evaluate(() => document.activeElement?.blur());

  await page.keyboard.press('?');
  await page.locator('#kbd-help[open]').waitFor();
  const slashSection = await page.evaluate(() => {
    let heading = '';
    for (const el of document.querySelectorAll('#kbd-help .kbd-help > *')) {
      if (el.tagName === 'H3') heading = el.textContent.trim();
      else if (el.querySelector('kbd')?.textContent.trim() === '/') return heading;
    }
    return '';
  });
  if (slashSection !== 'Anywhere') throw new Error('shortcut sheet lists / under ' + slashSection + ' instead of Anywhere');
  await page.keyboard.press('Escape');
  await page.locator('#kbd-help').waitFor({state: 'hidden'});

  await page.keyboard.press('/');
  await page.waitForFunction(() => document.activeElement?.id === 'board-search-input');
  // Inside a field a chord or '/' is text: it stays in the field and goes nowhere.
  await page.keyboard.type('gi/', {delay: 40});
  await page.waitForTimeout(300);
  if (await path() !== home) throw new Error('a chord typed into search navigated to ' + await path());
  if (await page.inputValue('#board-search-input') !== 'gi/') throw new Error('search field lost the typed chord or slash');
  if (await page.locator('#cmdk[open]').count() !== 0) throw new Error('/ inside a field opened the palette');
  await page.keyboard.press('Escape');
  await page.evaluate(() => document.activeElement.blur());

  // With focus off the new-issue dialog's fields, a chord over it must not
  // navigate away and lose the draft.
  await page.keyboard.press('c');
  await page.locator('#ni-title').fill('draft a chord must not lose');
  await page.locator('#ni-form .ni-head').click();
  await page.keyboard.press('g');
  await page.keyboard.press('i');
  await page.waitForTimeout(500);
  if (await path() !== home) throw new Error('a chord over the new-issue form navigated to ' + await path());
  await page.keyboard.press('Escape');
  await page.locator('#ni-form').waitFor({state: 'hidden'});

  await page.keyboard.press('g');
  await page.keyboard.press('i');
  await page.waitForURL(/\/issues$/);
  // /issues loads no Datastar: the sheet, '/' palette trigger, chords and
  // skip-link scrolling are plain shell scripts alone. Both click -> PageDown
  // and skip-link -> PageDown must scroll the inner container (.itbl-scroll).
  await page.evaluate(() => {
    const probe = document.createElement('p');
    probe.id = 'scroll-probe';
    probe.textContent = 'Scroll probe';
    probe.style.height = '2200px';
    document.querySelector('.itbl-scroll').append(probe);
  });
  await page.locator('#scroll-probe').click({position: {x: 10, y: 10}});
  if (await page.evaluate(() => document.getElementById('main-content').hasAttribute('tabindex'))) {
    throw new Error('#main-content kept tabindex after a content click');
  }
  await page.keyboard.press('PageDown');
  await page.waitForFunction(() => document.querySelector('.itbl-scroll').scrollTop > 100);
  await page.evaluate(() => {
    document.querySelector('.itbl-scroll').scrollTo({top: 0});
    const start = document.createElement('span');
    start.tabIndex = -1;
    document.body.prepend(start);
    start.focus();
    start.remove();
  });
  await page.keyboard.press('Tab');
  await page.keyboard.press('Enter');
  if (await page.evaluate(() => document.activeElement?.id) !== 'main-content') {
    throw new Error('/issues skip link did not focus #main-content');
  }
  await page.keyboard.press('PageDown');
  await page.waitForFunction(() => document.querySelector('.itbl-scroll').scrollTop > 100);
  await page.evaluate(() => {
    document.getElementById('scroll-probe').remove();
    document.querySelector('.itbl-scroll').scrollTo({top: 0});
    document.activeElement?.blur();
  });

  await page.keyboard.press('?');
  await page.locator('#kbd-help[open]').waitFor();
  await page.keyboard.press('Escape');
  await page.keyboard.press('/');
  await page.locator('#cmdk[open]').waitFor();
  await page.waitForFunction(() => document.activeElement?.id === 'cmdk-q');
  if (await page.inputValue('#cmdk-q') !== '') throw new Error('/ inserted a slash when opening the palette');
  await page.keyboard.type('/');
  if (await page.inputValue('#cmdk-q') !== '/') throw new Error('/ inside the palette field did not type a slash');
  await page.keyboard.press('Escape');
  await page.locator('#cmdk').waitFor({state: 'hidden'});

  // On the search page, '/' focuses the search page's own box instead of opening the palette.
  await page.keyboard.press('g');
  await page.keyboard.press('s');
  await page.waitForURL(/\/search$/);
  await page.evaluate(() => document.activeElement?.blur());
  await page.keyboard.press('/');
  await page.waitForFunction(() => document.activeElement === document.querySelector('form.search-bar input[name="q"]'));
  if (await page.locator('#cmdk[open]').count() !== 0) throw new Error('/ on the search page opened the palette');
  await page.keyboard.type('a/b');
  if (await page.inputValue('form.search-bar input[name="q"]') !== 'a/b') throw new Error('/ inside the search box did not type a slash');
  await page.evaluate(() => document.activeElement?.blur());

  await page.keyboard.press('g');
  await page.keyboard.press('p');
  await page.waitForURL(/\/projects$/);

  // On an issue page, '/' opens the jump palette with its field focused.
  if (!issueHref) throw new Error('board had no card to test / on an issue page');
  await page.goto(base + issueHref);
  await page.keyboard.press('/');
  await page.locator('#cmdk[open]').waitFor();
  await page.waitForFunction(() => document.activeElement?.id === 'cmdk-q');
  if (await page.inputValue('#cmdk-q') !== '') throw new Error('/ on an issue page inserted a slash');
  await page.keyboard.press('Escape');
  await page.locator('#cmdk').waitFor({state: 'hidden'});

  await page.keyboard.press('g');
  await page.keyboard.press('b');
  await page.waitForFunction(h => location.pathname === h, home);

  // A chord older than a second has expired: the second key is just a key.
  await page.keyboard.press('g');
  await page.waitForTimeout(1300);
  await page.keyboard.press('i');
  await page.waitForTimeout(500);
  if (await path() !== home) throw new Error('an expired chord still navigated to ' + await path());

  // LLL-1041: '[' folds the desktop rail to icons and persists in localStorage
  // across reloads, while '[' inside a text field types literally without toggling.
  // Nothing changes for users who never press '[' (Board link keeps no title).
  await page.setViewportSize({width: 1280, height: 800});
  const railWidth = () => page.locator('#rail').evaluate(el => Math.round(el.getBoundingClientRect().width));
  const boardTitle = () => page.locator('#rail a[data-g="b"]').getAttribute('title');
  if (await railWidth() !== 220) throw new Error('desktop rail did not start at 220px: ' + await railWidth());
  if (await boardTitle() !== null) throw new Error('unfolded Board link unexpectedly gained a title: ' + await boardTitle());
  await page.keyboard.press('[');
  await page.waitForFunction(() => Math.round(document.getElementById('rail').getBoundingClientRect().width) < 80);
  if (await boardTitle() !== 'Board') throw new Error('folded Board link missing tooltip title: ' + await boardTitle());
  await page.reload();
  await page.locator('#rail').waitFor({state: 'visible'});
  if (await railWidth() >= 80) throw new Error('folded rail did not persist across reload: ' + await railWidth());
  if (await boardTitle() !== 'Board') throw new Error('folded Board link lost tooltip after reload: ' + await boardTitle());
  await page.locator('#board-search-input').focus();
  await page.keyboard.type('[');
  if (await page.inputValue('#board-search-input') !== '[') throw new Error('[ inside search field did not type');
  if (await railWidth() >= 80) throw new Error('[ inside search field unfolded the rail');
  await page.keyboard.press('Escape');
  await page.evaluate(() => document.activeElement?.blur());
  await page.keyboard.press('[');
  await page.waitForFunction(() => Math.round(document.getElementById('rail').getBoundingClientRect().width) === 220);
  if (await boardTitle() !== null) throw new Error('unfolded Board link kept fold tooltip: ' + await boardTitle());
  await page.reload();
  await page.locator('#rail').waitFor({state: 'visible'});
  if (await railWidth() !== 220) throw new Error('unfolded rail did not persist across reload: ' + await railWidth());
  if (await boardTitle() !== null) throw new Error('unfolded Board link regained title after reload: ' + await boardTitle());
  return 'keyboard shortcuts browser passed';
}
