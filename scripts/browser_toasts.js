// LLL-1043: a write confirms itself in one toast that takes neither focus nor
// a draft. Starts on any page of the board; files two issues in __TEAM__.
async page => {
  const origin = await page.evaluate(() => location.origin);
  const toast = page.locator('#toasts .toast');
  const check = (ok, what) => { if (!ok) throw new Error(`toast: ${what}`); };
  await page.goto(`${origin}/t/__TEAM__/`);
  const region = page.locator('#toasts');
  check(await region.getAttribute('role') === 'status' && await toast.count() === 0, 'the live region must exist before a toast');

  // A new issue from the one-line composer: named, linked, focus kept.
  const composer = page.locator('#new-title');
  await composer.fill('Toast check, quick');
  await composer.press('Enter');
  const link = toast.getByRole('link');
  await link.waitFor();
  check(/^Filed [A-Z]+-\d+$/.test((await toast.locator('.toast-text').innerText()).trim()), 'text is not "Filed KEY-N"');
  const key = await link.innerText();
  check(await composer.evaluate(el => el === document.activeElement), 'filing took focus from the composer');

  // Create more: the toast shows over the open dialog and can be clicked.
  await page.locator('#ni-expand').click();
  // Opening resets the form, then focuses the title.
  await page.waitForFunction(() => document.activeElement?.id === 'ni-title');
  await page.locator('#ni-more').check();
  await page.locator('#ni-title').fill('Toast check, create more');
  await page.locator('#ni-create').click();
  await page.waitForFunction(old => {
    const a = document.querySelector('#ni-dialog[open] #ni-form .toast a');
    if (!a || a.textContent === old || document.activeElement?.id !== 'ni-title') return false;
    const box = a.getBoundingClientRect();
    return document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2) === a;
  }, key);
  // Nothing done to that toast reaches the backdrop, which would close the
  // dialog and lose the next draft: not a click on its text, and not the second
  // click of a double-click on Dismiss, which lands on what was under it.
  // Past the entry motion, and held there.
  const settle = () => toast.evaluate(el => { const a = el.getAnimations()[0]; a.pause(); a.currentTime = 1000; });
  await settle();
  await page.locator('#ni-title').fill('the next title');
  await page.locator('#ni-desc').fill('the next description');
  for (const viewport of [{width: 1280, height: 800}, {width: 1280, height: 420}, {width: 740, height: 420}, {width: 390, height: 700}, {width: 390, height: 480}, {width: 320, height: 480}]) {
    await page.setViewportSize(viewport);
    const at = `${viewport.width}x${viewport.height}`;
    const box = await toast.boundingBox();
    for (const x of [box.x + 4, box.x + 30]) await page.mouse.click(x, box.y + box.height / 2);
    const state = () => page.evaluate(() => [document.getElementById('ni-dialog').open, document.getElementById('ni-title').value, document.getElementById('ni-desc').value, document.activeElement?.id].join());
    let now = await state();
    check(now === 'true,the next title,the next description,ni-desc', `a click on its text in the dialog lost the draft or its focus at ${at}: ${now}`);
    const dismiss = await toast.getByRole('button', {name: 'Dismiss'}).boundingBox();
    const html = await region.evaluate(el => el.innerHTML);
    await page.mouse.dblclick(dismiss.x + dismiss.width / 2, dismiss.y + dismiss.height / 2);
    await toast.waitFor({state: 'detached'});
    now = await state();
    check(now.startsWith('true,the next title,the next description,'), `a double-click on Dismiss in the dialog lost the draft at ${at}: ${now}`);
    await page.locator('#ni-desc').focus();
    await region.evaluate((el, was) => { el.innerHTML = was; }, html);
    await settle();
    const inside = await toast.evaluate(el => {
      const [t, f] = [el, document.getElementById('ni-form')].map(e => e.getBoundingClientRect());
      return t.left >= f.left && t.right <= f.right && t.top >= f.top && t.bottom <= f.bottom;
    });
    check(inside, `sticks out over the backdrop at ${at}`);
    for (const control of await page.locator('#ni-form .ni-foot button, #ni-form .ni-more, #ni-form .ni-x, #ni-title').all()) {
      await control.scrollIntoViewIfNeeded();
      const covered = await control.evaluate(el => {
        const [t, c] = [document.querySelector('.toast'), el].map(e => e.getBoundingClientRect());
        return t.left < c.right && c.left < t.right && t.top < c.bottom && c.top < t.bottom;
      });
      check(!covered, `covers "${await control.evaluate(el => el.id || el.getAttribute('aria-label') || el.textContent.trim())}" in the dialog at ${at}`);
    }
  }
  await page.setViewportSize({width: 1280, height: 800});
  // Selecting text and letting go outside the form is not a click outside. A
  // click that starts and ends on the backdrop still closes the dialog.
  const field = await page.locator('#ni-title').boundingBox();
  await page.mouse.move(field.x + 60, field.y + field.height / 2);
  await page.mouse.down();
  await page.mouse.move(field.x - 60, field.y + field.height / 2, {steps: 4});
  await page.mouse.up();
  check(await page.locator('#ni-dialog').evaluate(el => el.open), 'a text selection that ended on the backdrop closed the dialog');
  await page.mouse.click(field.x - 60, field.y + field.height / 2);
  await page.waitForFunction(() => !document.getElementById('ni-dialog').open);
  await page.locator('#ni-expand').click();
  await page.waitForFunction(() => document.activeElement?.id === 'ni-title');
  await page.locator('#ni-more').uncheck();
  await page.locator('#ni-title').press('Escape');
  await page.waitForFunction(() => document.getElementById('toasts').parentElement === document.body);

  // The other write: a priority change beside an unsent comment.
  await page.goto(`${origin}/issue/${key}`);
  const draft = page.locator('#comment-form textarea');
  await draft.fill('an unsent draft');
  const kept = async what => check(await draft.evaluate(el => el === document.activeElement && el.value === 'an unsent draft'), `${what} lost the comment draft or its focus`);
  const setPriority = value => page.locator('#issue-properties select[name="priority"]').evaluate((el, v) => {
    el.value = v;
    el.dispatchEvent(new Event('change', {bubbles: true}));
  }, value);
  await setPriority('high');
  await toast.getByText(`${key}: priority set to High`).waitFor();
  await kept('a toast');
  await toast.getByRole('button', {name: 'Dismiss'}).click();
  await toast.waitFor({state: 'detached'});
  await kept('dismissing');

  // One at a time, held by hover, gone when its time ends; no movement when
  // the system asks for less.
  await page.emulateMedia({reducedMotion: 'reduce'});
  await setPriority('low');
  await toast.getByText('priority set to Low').waitFor();
  await setPriority('none');
  await toast.getByText('priority cleared').waitFor();
  check(await toast.count() === 1, 'a new toast must replace the last');
  check(await toast.evaluate(el => getComputedStyle(el).animationName) === 'toast-hold', 'reduced motion still animates');
  await toast.getByRole('button', {name: 'Dismiss'}).hover();
  check(await toast.evaluate(el => getComputedStyle(el).animationPlayState) === 'paused', 'hover does not hold the toast');
  await page.mouse.move(0, 0);
  await toast.evaluate(el => el.getAnimations()[0].finish());
  await toast.waitFor({state: 'detached'});
  await kept('a toast that ended');
  await page.emulateMedia({reducedMotion: null});

  // The toast never blocks the button that caused it: a second comment goes
  // out while the first one's toast is up, and clicks pass through the text.
  const commentButton = page.locator('#comment-form').getByRole('button', {name: 'Comment'});
  for (const viewport of [{width: 1280, height: 420}, {width: 390, height: 700}, {width: 320, height: 640}]) {
    await page.setViewportSize(viewport);
    for (const body of ['first', 'second']) {
      await draft.fill(`${body} at ${viewport.width}`);
      await commentButton.click({timeout: 3000});
      await page.locator('#comments').getByText(`${body} at ${viewport.width}`).waitFor();
      await toast.getByText('comment added').waitFor();
    }
    const over = await toast.evaluate(el => {
      const [t, b] = [el, document.querySelector('#comment-form button')].map(e => e.getBoundingClientRect());
      const text = el.querySelector('.toast-text').getBoundingClientRect();
      const under = document.elementFromPoint(text.x + text.width / 2, text.y + text.height / 2);
      return {right: t.right, button: b.left, blocks: el.contains(under)};
    });
    check(over.right <= over.button && !over.blocks, `covers the page at ${viewport.width}px: ${JSON.stringify(over)}`);
  }
  await page.setViewportSize({width: 1280, height: 800});
  return 'toasts confirm writes and keep focus and drafts';
}
