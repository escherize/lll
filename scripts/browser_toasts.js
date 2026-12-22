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
    const a = document.querySelector('#ni-dialog[open] .toast a');
    if (!a || a.textContent === old || document.activeElement?.id !== 'ni-title') return false;
    const box = a.getBoundingClientRect();
    return document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2) === a;
  }, key);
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
  await toast.hover();
  check(await toast.evaluate(el => getComputedStyle(el).animationPlayState) === 'paused', 'hover does not hold the toast');
  await page.mouse.move(0, 0);
  await toast.evaluate(el => el.getAnimations()[0].finish());
  await toast.waitFor({state: 'detached'});
  await kept('a toast that ended');
  await page.emulateMedia({reducedMotion: null});
  return 'toasts confirm writes and keep focus and drafts';
}
