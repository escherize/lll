async page => {
  const origin = await page.evaluate(() => location.origin);
  await page.goto(origin + '/issues');
  const header = page.locator('th.c-title');
  for (const descending of [true, false]) {
    await header.getByRole('link', {name: 'Title', exact: true}).click();
    await page.waitForURL('**/issues?sort=' + (descending ? '-title' : 'title'));
    const titles = await page.locator('td.c-title > a').allTextContents();
    const expected = [...titles].sort();
    if (descending) expected.reverse();
    if (titles.length < 2 || JSON.stringify(titles) !== JSON.stringify(expected)) {
      throw new Error('incorrect title order: ' + JSON.stringify(titles));
    }
    if (await header.getAttribute('aria-sort') !== (descending ? 'descending' : 'ascending')) {
      throw new Error('title header does not announce its direction');
    }
  }
  if (await page.locator('th.c-state a').count()) throw new Error('State offers misleading alphabetical sorting');
  await page.screenshot({path: '/tmp/lll-106-title-sort.png'});
  // LLL-1049: the age must fit in its metadata track, not just exist in the DOM.
  await page.setViewportSize({width: 390, height: 844});
  const rowsFit = await page.locator('#issues tbody tr').evaluateAll(rows => {
    const pane = document.querySelector('.itbl-scroll');
    return pane.scrollWidth <= pane.clientWidth && rows.every(row => {
      const age = row.querySelector('.c-updated');
      const shown = [...row.cells].filter(cell => getComputedStyle(cell).display !== 'none');
      return age && age.clientWidth > 0 && age.scrollWidth <= age.clientWidth &&
        shown.length === 5 && shown[1].offsetTop > shown[0].offsetTop &&
        shown.slice(1).every(cell => cell.offsetTop === shown[1].offsetTop);
    });
  });
  if (!rowsFit) throw new Error('mobile issue rows must fit with visible age');
  await page.setViewportSize({width: 1280, height: 800});
  return 'title header sorting verified';
}
