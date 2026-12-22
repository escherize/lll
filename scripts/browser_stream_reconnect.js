async page => {
  // LLL-1004: the server ends streams cleanly and a proxy can answer 502
  // during a restart. The page has to ask for its stream again after both, no
  // more than once per second, and then show a change without a reload.
  const base = await page.evaluate(() => location.origin);
  const key = 'SSE58-1';
  const post = (path, form) => page.request.post(base + path, {headers: {Origin: base}, form});
  const cases = [
    {name: 'board', path: '/t/SSE58/', heading: '#board .title',
      change: title => post('/create', {team: 'SSE58', title, state: 'todo'})},
    {name: 'issue', path: `/issue/${key}`, heading: '.issue-main h1',
      change: title => post('/title', {key, title})},
  ];
  for (const {name, path, heading, change} of cases) {
    const asked = [];
    const answer = async route => {
      asked.push(Date.now());
      if (asked.length === 1) return route.fulfill({status: 200, contentType: 'text/event-stream', body: ': closed\n\n'});
      if (asked.length === 2) return route.fulfill({status: 502, contentType: 'text/plain', body: 'bad gateway'});
      return route.continue();
    };
    await page.route('**/events?*', answer);
    await page.goto(base + path);
    await page.evaluate(() => { window.sameDocument = true; });
    for (let waited = 0; asked.length < 3 && waited < 12000; waited += 200) await page.waitForTimeout(200);
    if (asked.length < 3) throw new Error(`${name}: asked for its stream ${asked.length} time(s) after a clean close and a 502; expected 3`);
    const gaps = asked.slice(1).map((at, i) => at - asked[i]);
    if (gaps.some(gap => gap < 900)) throw new Error(`${name}: asked again too soon: ${gaps} ms`);
    const title = `Live again on the ${name} page`;
    await change(title);
    await page.locator(heading).getByText(title, {exact: true}).waitFor();
    if (!await page.evaluate(() => window.sameDocument)) throw new Error(`${name}: the page reloaded`);
    await page.unroute('**/events?*', answer);
  }
  return 'Stream reconnect browser passed';
}
