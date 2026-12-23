async page => {
  const base = await page.evaluate(() => location.origin);
  const key = 'SSE58-1';
  await page.goto(`${base}/issue/${key}`);
  await page.locator('#issue-description svg').waitFor();
  const stateControl = page.getByRole('combobox', {name: 'State', exact: true});
  const stateResponse = page.waitForResponse(response => response.url().endsWith('/state') && response.request().method() === 'POST');
  await stateControl.selectOption('in-progress');
  await (await stateResponse).finished();
  await page.waitForFunction(() => document.querySelector('#state-form select').value === 'in-progress');
  await page.reload();
  await page.locator('#issue-description svg').waitFor();
  if (await stateControl.inputValue() !== 'in-progress') throw new Error('named State selection did not persist');
  // Establish a metadata barrier after the initial stream snapshot.
  await page.request.post(`${base}/title`, {headers: {Origin: base}, form: {key, title: 'Stream browser ready'}});
  await page.locator('.issue-main h1').getByText('Stream browser ready', {exact: true}).waitFor();
  await page.waitForFunction(() => document.title === 'lll - SSE58-1 · Stream browser ready');
  await page.locator('#issue-description svg').waitFor();
  await page.evaluate(() => {
    window.keptDescription = document.querySelector('#issue-description');
    window.keptDiagram = document.querySelector('#issue-description svg');
  });
  const emojiTrigger = page.locator('.emo-trigger');
  await emojiTrigger.click();
  const emojiSearch = page.getByRole('textbox', {name: 'Search emoji by name'});
  await emojiSearch.waitFor({state: 'visible'});
  await emojiSearch.press('Escape');
  await page.waitForFunction(() => document.activeElement?.classList.contains('emo-trigger'));
  await emojiTrigger.press('Enter');
  await emojiSearch.waitFor({state: 'visible'});
  await page.getByRole('button', {name: 'Close the emoji picker'}).click();
  await page.waitForFunction(() => document.activeElement?.classList.contains('emo-trigger'));
  const labelTrigger = page.getByRole('button', {name: 'Add a label', exact: true});
  await labelTrigger.click();
  const labelSearch = page.getByRole('textbox', {name: 'Filter labels', exact: true});
  await labelSearch.waitFor({state: 'visible'});
  await labelSearch.press('Escape');
  await page.waitForFunction(() => document.activeElement?.classList.contains('lab-add'));
  await labelTrigger.press('Enter');
  await labelSearch.waitFor({state: 'visible'});
  await labelSearch.press('Escape');
  await page.waitForFunction(() => document.activeElement?.classList.contains('lab-add'));
  await page.locator('#comment-form textarea').fill('Unfinished comment');
  const editTitle = page.getByRole('button', {name: 'Edit issue title', exact: true});
  await editTitle.focus();
  await editTitle.press('Enter');
  await page.locator('#title-form input[name=title]').waitFor({state: 'visible'});
  await page.locator('#title-form input[name=title]').press('Escape');
  await page.waitForFunction(() => document.activeElement?.classList.contains('title-edit-trigger'));
  await editTitle.press('Space');
  await page.locator('#title-form input[name=title]').fill('Unfinished title');
  await page.request.post(`${base}/priority`, {headers: {Origin: base}, form: {key, priority: 'urgent'}});
  await page.waitForFunction(() => document.querySelector('#prio-form select').value === 'urgent');
  if (!await page.evaluate(() => window.keptDescription === document.querySelector('#issue-description') && window.keptDiagram === document.querySelector('#issue-description svg'))) throw new Error('metadata replaced description or diagram');
  if (await page.locator('#comment-form textarea').inputValue() !== 'Unfinished comment') throw new Error('lost comment draft');
  if (await page.locator('#title-form input[name=title]').inputValue() !== 'Unfinished title') throw new Error('lost title draft');
  await page.locator('#title-form input[name=title]').press('Escape');
  for (const width of [1280, 390]) {
    await page.setViewportSize({width, height: 900});
    await page.screenshot({path: `/tmp/lll-58-stream-${width}.png`, fullPage: true});
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) throw new Error(`overflow at ${width}`);
  }
  return 'Issue stream browser passed';
}
