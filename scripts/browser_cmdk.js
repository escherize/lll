// LLL-447: the ⌘K palette. It exists on every page, it ranks issues with the
// same engine the search page uses, and Enter lands on what is selected.
//
// Driven from a board page; e2e_web.sh substitutes the base URL, and the key
// and title of a probe issue it created for this.
async page => {
  const base = '__WEB__';
  const key = '__KEY__';
  const query = '__QUERY__';
  const open = async () => {
    await page.keyboard.press('Meta+k');
    await page.locator('#cmdk[open]').waitFor();
  };

  await page.goto(base + '/');
  await open();
  // Closed by Escape, which is the dialog's own behaviour, not ours.
  await page.keyboard.press('Escape');
  // A closed <dialog> is hidden, not absent: waiting for it to be VISIBLE
  // would wait out the timeout on a palette that closed correctly.
  await page.locator('#cmdk').waitFor({state: 'hidden'});

  await open();
  // With nothing typed every destination is offered, and the first is
  // selected so Enter always has an answer. Combobox ARIA attributes point at
  // the selected option while keeping focus in #cmdk-q (LLL-1028).
  const gotoCount = await page.locator('#cmdk-goto a:visible').count();
  if (gotoCount < 6) throw new Error('palette offers no destinations: ' + gotoCount);
  if (await page.locator('#cmdk .cmdk-sel').count() !== 1) throw new Error('palette opened with no selection');
  const a11yOpen = await page.evaluate(() => {
    const q = document.getElementById('cmdk-q');
    const list = document.getElementById('cmdk-list');
    const gotoGroup = document.getElementById('cmdk-goto');
    const first = document.querySelector('#cmdk .cmdk-sel');
    return {
      role: q?.getAttribute('role'),
      expanded: q?.getAttribute('aria-expanded'),
      controls: q?.getAttribute('aria-controls'),
      activeDesc: q?.getAttribute('aria-activedescendant'),
      focusedId: document.activeElement?.id,
      listRole: list?.getAttribute('role'),
      groupRole: gotoGroup?.getAttribute('role'),
      groupLabel: gotoGroup?.getAttribute('aria-label'),
      firstId: first?.id,
      firstRole: first?.getAttribute('role'),
    };
  });
  if (a11yOpen.role !== 'combobox' || a11yOpen.expanded !== 'true' || a11yOpen.controls !== 'cmdk-list') {
    throw new Error('palette input missing combobox ARIA attributes: ' + JSON.stringify(a11yOpen));
  }
  if (a11yOpen.listRole !== 'listbox' || a11yOpen.groupRole !== 'group' || !a11yOpen.groupLabel) {
    throw new Error('palette list/group missing listbox ARIA roles: ' + JSON.stringify(a11yOpen));
  }
  if (!a11yOpen.firstId || a11yOpen.firstRole !== 'option' || a11yOpen.activeDesc !== a11yOpen.firstId) {
    throw new Error('aria-activedescendant does not match first Go to option: ' + JSON.stringify(a11yOpen));
  }
  if (a11yOpen.focusedId !== 'cmdk-q') throw new Error('focus left #cmdk-q on open: ' + a11yOpen.focusedId);

  // Arrow keys update aria-activedescendant while keeping focus in the field.
  await page.keyboard.press('ArrowDown');
  const afterDown = await page.evaluate(() => ({
    activeDesc: document.getElementById('cmdk-q')?.getAttribute('aria-activedescendant'),
    selId: document.querySelector('#cmdk .cmdk-sel')?.id,
    focusedId: document.activeElement?.id,
  }));
  if (!afterDown.selId || afterDown.selId === a11yOpen.firstId || afterDown.activeDesc !== afterDown.selId) {
    throw new Error('ArrowDown did not update aria-activedescendant: ' + JSON.stringify(afterDown));
  }
  if (afterDown.focusedId !== 'cmdk-q') throw new Error('focus left #cmdk-q on ArrowDown: ' + afterDown.focusedId);
  await page.keyboard.press('ArrowUp');
  const afterUp = await page.evaluate(() => document.getElementById('cmdk-q')?.getAttribute('aria-activedescendant'));
  if (afterUp !== a11yOpen.firstId) throw new Error('ArrowUp did not restore aria-activedescendant: ' + afterUp);

  // Rows remain real links, so Cmd/Ctrl+click still opens a new tab.
  const [newTab] = await Promise.all([
    page.context().waitForEvent('page'),
    page.locator('#cmdk-goto-issues').click({modifiers: ['ControlOrMeta']}),
  ]);
  await newTab.waitForLoadState('domcontentloaded');
  if (!/\/issues$/.test(new URL(newTab.url()).pathname)) {
    throw new Error('Cmd/Ctrl+click on palette row opened unexpected URL: ' + newTab.url());
  }
  await newTab.close();
  await page.locator('#cmdk-q').focus();

  // Typing filters those destinations in the browser: they are this page's
  // own links, so narrowing them needs no round trip.
  await page.keyboard.type('Members', {delay: 40});
  // Measured as PAINTED, not as the hidden property: `display: flex` on a
  // row once beat the user agent's [hidden] rule, so the code believed rows
  // were filtered out while they were still on screen.
  await page.waitForFunction(() => {
    const rows = [...document.querySelectorAll('#cmdk-goto [data-cmdk-item]')];
    const painted = rows.filter(r => r.offsetParent !== null);
    return painted.length > 0 && painted.length < rows.length;
  });
  await page.locator('#cmdk-goto a:visible', {hasText: 'Members'}).first().click();
  await page.waitForURL(/\/settings\/members$/);

  // The palette is on the settings page too, and its search half asks the
  // server, which answers with this team's issues, ranked by the engine the
  // search page uses.
  await open();
  await page.keyboard.type(query, {delay: 40});
  const hit = page.locator(`#cmdk-results a[href="/issue/${key}"]`);
  await hit.waitFor();
  await page.screenshot({path: '/tmp/lll-447-cmdk.png'});
  // The arriving answer takes the selection even though a destination was
  // selected while it was in flight: Enter follows the best match, not
  // whatever was highlighted a moment ago, and aria-activedescendant tracks it.
  await page.waitForFunction(
    k => document.querySelector('#cmdk .cmdk-sel')?.getAttribute('href') === '/issue/' + k,
    key,
  );
  const searchA11y = await page.evaluate(() => ({
    activeDesc: document.getElementById('cmdk-q')?.getAttribute('aria-activedescendant'),
    selId: document.querySelector('#cmdk .cmdk-sel')?.id,
    selRole: document.querySelector('#cmdk .cmdk-sel')?.getAttribute('role'),
    resultsRole: document.getElementById('cmdk-results')?.getAttribute('role'),
    focusedId: document.activeElement?.id,
  }));
  if (searchA11y.selId !== 'cmdk-opt-issue-' + key || searchA11y.activeDesc !== searchA11y.selId || searchA11y.selRole !== 'option' || searchA11y.resultsRole !== 'group' || searchA11y.focusedId !== 'cmdk-q') {
    throw new Error('search result combobox ARIA mismatch: ' + JSON.stringify(searchA11y));
  }
  await page.keyboard.press('Enter');
  await page.waitForURL(new RegExp('/issue/' + key + '$'));

  // /issues loads no Datastar at all (a table needs no JavaScript), so the
  // palette's search has to work with navigation.js alone. This is the whole
  // reason the fragment is plain HTML rather than an SSE patch.
  await page.goto(base + '/issues');
  const scripts = await page.evaluate(() => [...document.scripts].map(s => s.src.split('/').pop()));
  if (scripts.includes('datastar.js')) throw new Error('the issues page started loading Datastar');
  await open();
  await page.keyboard.type(query, {delay: 40});
  await page.locator(`#cmdk-results a[href="/issue/${key}"]`).waitFor();
  await page.keyboard.press('Escape');

  // A query that matches nothing says so once, naming the query, and Enter
  // opens the team search page with that query in the box.
  await open();
  await page.keyboard.type('zzzznope', {delay: 20});
  const emptyMsg = page.locator('#cmdk-results .cmdk-empty');
  await emptyMsg.waitFor();
  if (!(await emptyMsg.innerText()).includes('Enter searches every field.')) {
    throw new Error('empty palette result missing visible Enter hint');
  }
  if (await page.locator('#cmdk-none:visible').count() !== 0) {
    throw new Error('two empty messages at once');
  }
  await page.keyboard.press('Enter');
  await page.waitForURL(/\/t\/[^/]+\/search\?q=zzzznope$/);
  const emptyVal = await page.locator('form.search-bar input[name="q"]').inputValue();
  if (emptyVal !== 'zzzznope') {
    throw new Error('empty palette Enter did not populate search box: ' + emptyVal);
  }

  // When a destination row still matches (e.g. "projects") and no issue does,
  // Enter opens that row, so neither the empty-search line nor the failure line
  // may claim Enter opens the search page.
  await open();
  await page.locator('#cmdk-q').fill('projects');
  await emptyMsg.waitFor();
  const destEmptyText = await emptyMsg.innerText();
  if (destEmptyText.includes('Enter searches every field.')) {
    throw new Error('false Enter-to-search hint shown while destination row is selected: ' + destEmptyText);
  }
  if (await page.locator('#cmdk-none:visible').count() !== 0) {
    throw new Error('unexpected #cmdk-none alongside destination row');
  }
  await page.keyboard.press('Enter');
  await page.waitForURL(/\/t\/[^/]+\/projects$/);

  // An error response and a blocked request both surface the failure line,
  // and Enter still opens the search page when no row is visible.
  const failPalette = route => route.fulfill({status: 500, body: 'search failed'});
  await page.route('**/search?palette=1*', failPalette);
  try {
    await open();
    await page.locator('#cmdk-q').fill('err500probe');
    await page.waitForFunction(() => {
      const none = document.getElementById('cmdk-none');
      return none && !none.hidden && none.textContent.includes('Search did not answer. Enter tries the search page.');
    });
    await page.keyboard.press('Enter');
    await page.waitForURL(/\/t\/[^/]+\/search\?q=err500probe$/);
    const errVal = await page.locator('form.search-bar input[name="q"]').inputValue();
    if (errVal !== 'err500probe') {
      throw new Error('500 palette Enter did not populate search box: ' + errVal);
    }
  } finally {
    await page.unroute('**/search?palette=1*', failPalette);
  }

  const blockPalette = route => route.abort();
  await page.route('**/search?palette=1*', blockPalette);
  try {
    await open();
    await page.locator('#cmdk-q').fill('projects');
    await page.waitForFunction(() => {
      const none = document.getElementById('cmdk-none');
      return none && !none.hidden && none.textContent === 'Search did not answer.';
    });
    await page.keyboard.press('Enter');
    await page.waitForURL(/\/t\/[^/]+\/projects$/);

    await open();
    await page.locator('#cmdk-q').fill('blocked probe');
    await page.waitForFunction(() => {
      const none = document.getElementById('cmdk-none');
      return none && !none.hidden && none.textContent.includes('Search did not answer. Enter tries the search page.');
    });
    await page.keyboard.press('Enter');
    await page.waitForURL(/\/t\/[^/]+\/search\?q=blocked%20probe$/);
    const blockedVal = await page.locator('form.search-bar input[name="q"]').inputValue();
    if (blockedVal !== 'blocked probe') {
      throw new Error('blocked palette Enter did not populate search box: ' + blockedVal);
    }
  } finally {
    await page.unroute('**/search?palette=1*', blockPalette);
  }

  // A response already in flight cannot repaint an obsolete query.
  await open();
  await page.evaluate(() => {
    window.paletteRequests = [];
    window.fetch = (url, options) => new Promise(resolve => {
      window.paletteRequests.push({url, options, resolve});
    });
  });
  await page.locator('#cmdk-q').fill('old query');
  await page.waitForFunction(() => window.paletteRequests.length === 1);
  const stale = await page.evaluate(async () => {
    const field = document.getElementById('cmdk-q');
    field.value = 'new query';
    field.dispatchEvent(new Event('input', {bubbles:true}));
    window.paletteRequests[0].resolve({ok:true, text:async () => '<div id="cmdk-results"><a data-cmdk-item href="/issue/STALE-1">stale old query</a></div>'});
    await new Promise(resolve => setTimeout(resolve, 20));
    return document.getElementById('cmdk-results').textContent;
  });
  if (stale.includes('stale old query')) throw new Error('old search response replaced the new query during debounce');
  await page.keyboard.press('Escape');
  return 'cmdk palette browser passed';
}
