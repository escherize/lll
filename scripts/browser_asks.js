async page => {
  // LLL-837: an open ask shows as a badge on the board card and as a
  // question with an answer form on the issue page; answering there closes
  // it and both go away. The caller made ASKB-1 (in review) with one open ask.
  const base = await page.evaluate(() => location.origin);
  const board = await page.context().newPage();
  try {
    await board.goto(`${base}/t/ASKB/`);
    const card = board.locator('.card', {hasText: 'ASKB-1'});
    const badge = card.locator('.card-ask');
    await badge.waitFor();
    if ((await badge.innerText()).trim() !== 'Needs human') throw new Error('card badge text');
    if (await badge.getAttribute('title') !== 'Ship behind a flag?') throw new Error('card badge does not carry the question');
    const column = await card.evaluate(el => el.closest('.column').id);
    if (column !== 'col-in-review') throw new Error(`badged card sits in ${column}, not the in-review column`);

    await page.goto(`${base}/issue/ASKB-1`);
    const asks = page.locator('.issue-asks');
    await asks.waitFor();
    if (!(await asks.locator('.ask-question').innerText()).includes('Ship behind a flag?')) throw new Error('issue page does not show the question');
    if (!(await asks.locator('.meta').innerText()).includes('via wt-a')) throw new Error('issue page does not name the asking session');

    // Moving it to done from the board is refused while the ask is open.
    const finish = await page.request.post(`${base}/state`, {headers: {Origin: base}, form: {key: 'ASKB-1', state: 'done'}});
    if (!(await finish.text()).includes('open ask')) throw new Error('done over an open ask was not refused: ' + await finish.text());

    // A half-typed answer survives a live update of the page.
    const answer = asks.locator('textarea[name=answer]');
    await answer.fill('Ship behind the');
    const before = await page.locator('#comments .comment').count();
    await page.request.post(`${base}/comment`, {headers: {Origin: base}, form: {key: 'ASKB-1', body: 'a remote change'}});
    await page.locator('#comments .comment').nth(before).waitFor();
    await page.request.post(`${base}/priority`, {headers: {Origin: base}, form: {key: 'ASKB-1', priority: 'high'}});
    await page.locator('#prio-form select').evaluate(select => new Promise(done => {
      const check = () => select.value === 'high' ? done() : setTimeout(check, 50);
      check();
    }));
    if (await answer.inputValue() !== 'Ship behind the') throw new Error('a live update cleared the answer draft');

    // An empty answer is refused and the ask stays.
    const empty = await page.request.post(`${base}/answer`, {headers: {Origin: base}, form: {key: 'ASKB-1', ask: await asks.locator('input[name=ask]').inputValue(), answer: '  '}});
    if (!(await empty.text()).includes('answer is required')) throw new Error('empty answer accepted');

    // LLL-1019: the comment box has an accessible name, and Cmd/Ctrl+Enter in
    // the answer box validates required fields, preserves Enter newlines, and
    // submits through the form.
    if (await page.getByRole('textbox', {name: 'Comment', exact: true}).count() !== 1) throw new Error('comment box missing accessible name');
    let sentEmpty = false;
    const trackEmpty = req => { if (req.url().endsWith('/answer')) sentEmpty = true; };
    page.on('request', trackEmpty);
    await answer.fill('');
    await answer.evaluate(el => {
      window.__askInvalidEvents = 0;
      el.addEventListener('invalid', () => { window.__askInvalidEvents++; });
    });
    await answer.focus();
    await answer.press('Control+Enter');
    await answer.press('Meta+Enter');
    const invalidCheck = await answer.evaluate(el => ({
      valid: el.validity.valid,
      msg: el.validationMessage,
      events: window.__askInvalidEvents,
    }));
    page.off('request', trackEmpty);
    if (invalidCheck.valid || !invalidCheck.msg || invalidCheck.events < 2) {
      throw new Error('empty answer did not trigger required validation: ' + JSON.stringify(invalidCheck));
    }
    if (sentEmpty) throw new Error('empty answer sent a request on Cmd/Ctrl+Enter');

    await answer.fill('Line one');
    await answer.press('Enter');
    await answer.type('Line two');
    if (await answer.inputValue() !== 'Line one\nLine two') throw new Error('Enter did not add a newline in answer box');

    await answer.fill('Ship behind the flag.');
    // The viewport is left alone: the session is shared with later drivers.
    await page.screenshot({path: '/tmp/lll-837-ask.png', fullPage: true});
    if (await page.evaluate(() => document.documentElement.scrollWidth > innerWidth)) throw new Error('ask block overflow');
    await board.screenshot({path: '/tmp/lll-837-board.png'});
    const askID = await asks.locator('input[name=ask]').inputValue();
    await answer.focus();
    await answer.press('Control+Enter');
    await asks.waitFor({state: 'detached'});
    await badge.waitFor({state: 'detached'});

    // The page that still holds the old form gets the server's refusal.
    const stale = await page.request.post(`${base}/answer`, {headers: {Origin: base}, form: {key: 'ASKB-1', ask: askID, answer: 'Again'}});
    if (!(await stale.text()).includes('already answered')) throw new Error('second answer was not refused: ' + await stale.text());
    return 'Asks browser passed';
  } finally {
    await board.close();
  }
}
