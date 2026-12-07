// Fixtures: Grouping Alpha/Beta (planned), Started/Paused/Completed/Cancelled;
// PGP has a started project, and PG0 is empty. No project writes in this driver.
async page => {
  // The CI run-code VM has no URL host global; URL reads belong to the page.
  const base = await page.evaluate(() => location.origin);
  const teamPath = page.url().match(/\/t\/[^/]+\//)?.[0];
  if (!teamPath) throw new Error('expected a team-routed page');
  const path = base + teamPath + 'projects';
  const group = (status, target = page) => target.locator(`.pj-group[data-project-status="${status}"]`);
  const observedGroups = target => target.evaluate(() => ({
    path: location.pathname,
    groups: Array.from(document.querySelectorAll('.pj-group')).map(el => {
      let saved;
      try { saved = localStorage.getItem(document.querySelector('#projects').dataset.projectGroupsKey + '.' + el.dataset.projectStatus); }
      catch { saved = 'storage unavailable'; }
      return {status: el.dataset.projectStatus, open: el.open, saved};
    }),
  }));
  const expectOpen = async (status, open, target = page) => {
    try {
      await target.waitForFunction(({status, open}) => document.querySelector(`.pj-group[data-project-status="${status}"]`)?.open === open, {status, open});
    } catch (error) {
      throw new Error(`project group ${status} expected open=${open}: ${JSON.stringify(await observedGroups(target))}; ${error.message}`);
    }
  };
  const expectNotice = async (target = page, phase = 'invalid stored value') => {
    try { await target.locator('#pj-preference-error').waitFor(); }
    catch (error) { throw new Error(`project preference notice (${phase}): ${JSON.stringify(await observedGroups(target))}; ${error.message}`); }
  };
  await page.goto(path);
  const statuses = await page.locator('.pj-group').evaluateAll(groups => groups.map(el => el.dataset.projectStatus));
  if (statuses.join(',') !== 'planned,started,paused,completed,cancelled') throw new Error('project status groups are out of lifecycle order');
  for (const status of statuses) await expectOpen(status, true);
  // A native activation can be followed immediately by navigation. Its
  // preference must be committed before a queued toggle event can be lost.
  await group('started').locator('summary').evaluate(async summary => {
    const detail = summary.closest('details');
    const toggled = new Promise(resolve => detail.addEventListener('toggle', resolve, {once: true}));
    summary.click();
    const root = document.querySelector('#projects');
    const saved = localStorage.getItem(root.dataset.projectGroupsKey + '.started');
    if (detail.open) throw new Error('native activation did not close the group');
    await toggled;
    const after = localStorage.getItem(root.dataset.projectGroupsKey + '.started');
    if (saved !== 'closed') throw new Error(`close preference deferred past native activation: ${saved}; after toggle: ${after}`);
  });
  await page.reload();
  await expectOpen('started', false);
  await group('started').locator('summary').evaluate(async summary => {
    const detail = summary.closest('details');
    const toggled = new Promise(resolve => detail.addEventListener('toggle', resolve, {once: true}));
    summary.click();
    const root = document.querySelector('#projects');
    const saved = localStorage.getItem(root.dataset.projectGroupsKey + '.started');
    if (!detail.open) throw new Error('native activation did not reopen the group');
    await toggled;
    const after = localStorage.getItem(root.dataset.projectGroupsKey + '.started');
    if (saved !== null) throw new Error(`reopen preference deferred past native activation: ${saved}; after toggle: ${after}`);
  });
  await page.reload();
  await expectOpen('started', true);
  for (const [status, name] of [['planned', 'Alpha'], ['planned', 'Beta'], ['started', 'Started'], ['paused', 'Paused'], ['completed', 'Completed'], ['cancelled', 'Cancelled']]) {
    await group(status).getByText('Grouping ' + name, {exact: true}).waitFor();
  }
  const plannedNames = await group('planned').locator('.pj-name').allTextContents();
  if (plannedNames.indexOf('Grouping Alpha') >= plannedNames.indexOf('Grouping Beta')) throw new Error('grouping lost alphabetical project order');
  const count = await group('planned').locator('.pj-row').count();
  if ((await group('planned').locator('summary .pj-count').innerText()).trim() !== count + ' projects') throw new Error('group project count is wrong');
  await group('started').locator('summary').click();
  await expectOpen('started', false);
  if (await group('started').getByText('Grouping Started', {exact: true}).isVisible()) throw new Error('collapsed group still exposes its rows');
  await page.reload();
  if (await group('started').evaluate(el => el.open)) throw new Error('collapsed project group was not remembered after reload');
  await group('started').locator('summary').press('Enter');
  await expectOpen('started', true);
  await page.reload();
  await expectOpen('started', true);
  for (const status of ['planned', 'started']) await group(status).locator('summary').click();
  await page.reload();
  for (const status of ['planned', 'started']) await expectOpen(status, false);
  await page.goto(base + '/t/PGP/projects');
  await expectOpen('started', true);
  await group('started').locator('summary').click();
  await page.reload();
  await expectOpen('started', false);
  await page.goto(path);
  for (const status of ['planned', 'started']) await expectOpen(status, false);
  await group('planned').locator('summary').press('Space');
  await expectOpen('planned', true);
  await page.reload();
  await expectOpen('planned', true);
  await expectOpen('started', false);
  await page.goto(base + '/projects');
  await expectOpen('started', false);
  const raw = await page.request.get(path + '?raw');
  if (!raw.ok() || !(await raw.text()).includes('Grouping Started')) throw new Error('collapse hid projects from raw output');
  await group('planned').locator('.pj-row').filter({hasText: 'Grouping Alpha'}).click();
  if ((await page.evaluate(() => new URLSearchParams(location.search).get('project'))) !== 'Grouping Alpha') throw new Error('grouping broke the project drilldown');
  await page.goto(path);
  await expectOpen('started', false);
  const secondTab = await page.context().newPage();
  try {
    await secondTab.goto(path);
    await expectOpen('started', false, secondTab);
  } finally { await secondTab.close(); }

  const key = await page.locator('#projects').getAttribute('data-project-groups-key');
  await page.evaluate(key => localStorage.setItem(key + '.started', 'invalid'), key);
  await page.reload();
  await expectNotice();
  await expectOpen('started', true);
  await group('started').locator('summary').click();
  await expectOpen('started', false);
  await page.reload();
  await expectOpen('started', false);

  for (const method of ['getItem', 'setItem', 'removeItem']) {
    // Each error case must exercise the operation it blocks. The getter
    // case's successful close must not make the setter case reopen instead.
    await page.evaluate(method => {
      const key = document.querySelector('#projects').dataset.projectGroupsKey + '.planned';
      if (method === 'removeItem') localStorage.setItem(key, 'closed');
      else localStorage.removeItem(key);
    }, method);
    const blocked = await page.context().newPage();
    try {
      await blocked.addInitScript(method => {
        Storage.prototype[method] = () => { throw new DOMException('Storage disabled for this test', 'SecurityError'); };
      }, method);
      await blocked.goto(path);
      const initial = await group('planned', blocked).evaluate(el => el.open);
      if (initial !== (method !== 'removeItem')) throw new Error(`${method} storage fixture has the wrong initial state`);
      if (method !== 'getItem' && await blocked.locator('#pj-preference-error').isVisible()) throw new Error(`${method} fixture already has a preference error before activation`);
      await group('planned', blocked).locator('summary').click();
      await expectOpen('planned', !initial, blocked);
      await expectNotice(blocked, method);
    } finally { await blocked.close(); }
  }
  // No JavaScript, in a tab of this same context. A second browser context
  // must not be used: playwright-cli launches Chromium with a persistent
  // context, and on macOS closing another context that held a page makes the
  // whole browser exit, so every later step fails with "Target page, context
  // or browser has been closed" (LLL-917). Scripts are disabled per tab
  // through CDP before the first navigation instead. The tab shares this
  // context's storage, so a saved "closed" preference proves scripts are off:
  // projects.js would restore it, and the server renders every group open.
  await page.evaluate(key => localStorage.setItem(key + '.planned', 'closed'), key);
  const noScript = await page.context().newPage();
  try {
    const cdp = await page.context().newCDPSession(noScript);
    await cdp.send('Emulation.setScriptExecutionDisabled', {value: true});
    await noScript.goto(path);
    if (!(await group('planned', noScript).evaluate(el => el.open))) throw new Error('no-JavaScript tab ran projects.js: the saved closed preference was restored');
    await group('planned', noScript).getByText('Grouping Alpha', {exact: true}).waitFor();
    await group('planned', noScript).locator('summary').click();
    if (await group('planned', noScript).getByText('Grouping Alpha', {exact: true}).isVisible()) throw new Error('groups require JavaScript to collapse');
  } finally { await noScript.close(); }
  await page.goto(base + '/t/PG0/projects');
  await page.getByText('No projects yet.', {exact: false}).waitFor();
  if (await page.locator('.pj-group').count()) throw new Error('empty team has empty status groups');
  await page.goto(path);
  return 'project grouping passed: lifecycle order, counts, collapse/reopen, reload/new tab, team isolation, keyboard, raw/drilldown, unavailable storage and no JavaScript';
}
