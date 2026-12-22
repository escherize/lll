// LLL-1022: write buttons mark aria-busy="true" without disabling while their
// Datastar request runs, dim after a 150 ms delay with a progress cursor, keep
// keyboard focus, survive live SSE morphs, ignore duplicate clicks, and recover
// on refusal or failure.
async page => {
  const base = '__WEB__';
  const key = '__KEY__';

  const checkLiveStreamNotBusy = async (where) => {
    const busyBody = await page.evaluate(() => document.body.getAttribute('aria-busy'));
    if (busyBody !== null) throw new Error(`${where}: body has aria-busy=${busyBody}`);
  };

  const delayRoute = async (pattern, delayMs, fn) => {
    let hits = 0;
    const handler = async route => {
      hits += 1;
      await new Promise(r => setTimeout(r, delayMs));
      await route.continue();
    };
    await page.route(pattern, handler);
    try {
      return await fn(() => hits);
    } finally {
      await page.unroute(pattern, handler);
    }
  };

  const triggerLiveUpdate = async (priority) => {
    const status = await page.evaluate(async ({key, priority}) => {
      const res = await fetch('/priority', {
        method: 'POST',
        body: new URLSearchParams({key, priority, property_edit: '1'}),
      });
      return res.status;
    }, {key, priority});
    if (status < 200 || status >= 300) throw new Error(`live priority update (${priority}) failed: ${status}`);
    await page.waitForFunction(
      p => document.querySelector('#prio-form select')?.value === p,
      priority,
    );
  };

  const assertBusyAndSingleSend = async (label, btnSelector, pattern, opts = {}) => {
    const btn = page.locator(btnSelector);
    await btn.waitFor();
    await delayRoute(pattern, 2000, async (getHits) => {
      await btn.focus();
      const firstDone = page.waitForResponse(
        r => r.request().method() === 'POST' && r.url().includes(opts.pathMatch),
      );
      await btn.click();
      await page.waitForFunction(
        sel => document.querySelector(sel)?.getAttribute('aria-busy') === 'true',
        btnSelector,
      );
      const mid = await page.evaluate(sel => {
        const el = document.querySelector(sel);
        return {
          disabled: el.disabled,
          focused: document.activeElement === el,
          cursor: getComputedStyle(el).cursor,
        };
      }, btnSelector);
      if (mid.disabled) throw new Error(`${label}: button became disabled`);
      if (!mid.focused) throw new Error(`${label}: focus dropped from button`);
      if (mid.cursor !== 'progress') throw new Error(`${label}: expected progress cursor, got ${mid.cursor}`);

      // Wait past the 150 ms delay + transition so the button has visibly dimmed.
      await page.waitForFunction(sel => {
        const el = document.querySelector(sel);
        return el && parseFloat(getComputedStyle(el).opacity) < 0.9;
      }, btnSelector);

      if (opts.livePriority) {
        // Trigger a real live #issue-detail SSE morph while the write is still
        // in flight: aria-busy, dimming, and click blocking must survive it.
        await triggerLiveUpdate(opts.livePriority);
        const afterMorph = await page.evaluate(sel => {
          const el = document.querySelector(sel);
          return {
            busy: el?.getAttribute('aria-busy'),
            opacity: el ? parseFloat(getComputedStyle(el).opacity) : 1,
            cursor: el ? getComputedStyle(el).cursor : '',
          };
        }, btnSelector);
        if (afterMorph.busy !== 'true') throw new Error(`${label}: live morph cleared aria-busy`);
        if (afterMorph.opacity >= 0.9) throw new Error(`${label}: live morph cleared dimming (${afterMorph.opacity})`);
        if (afterMorph.cursor !== 'progress') throw new Error(`${label}: live morph cleared progress cursor (${afterMorph.cursor})`);
      }

      // Second click while busy must send nothing.
      await btn.click();
      await page.waitForTimeout(150);
      if (getHits() !== 1) throw new Error(`${label}: duplicate click sent ${getHits()} requests`);

      await firstDone;
      if (opts.after) await opts.after();
    });
  };

  // 1. Board Create buttons (topbar + modal) and live stream on body.
  await page.goto(base + '/');
  await page.waitForTimeout(300);
  await checkLiveStreamNotBusy('board');
  await page.locator('#new-title').fill('Quick created slow issue');
  await assertBusyAndSingleSend('Create', '#new-issue button.primary', '**/create', {
    pathMatch: '/create',
    after: async () => {
      await page.waitForFunction(() => document.querySelector('#new-issue button.primary')?.getAttribute('aria-busy') === null);
    },
  });
  await page.locator('#ni-expand').click();
  await page.waitForFunction(() => document.activeElement?.id === 'ni-title');
  await page.locator('#ni-title').fill('Modal created slow issue');
  await assertBusyAndSingleSend('Modal Create', '#ni-create', '**/create', {
    pathMatch: '/create',
    after: async () => {
      await page.locator('#ni-form').waitFor({state: 'hidden'});
      await page.waitForFunction(() => document.querySelector('#ni-create')?.getAttribute('aria-busy') === null);
    },
  });

  // 2. Issue page: Claim, Release, Answer (all inside live #issue-detail) + Comment.
  const streamReady = page.waitForResponse(r => r.url().includes('/events?page=issue'));
  await page.goto(base + '/issue/' + key);
  await streamReady;
  await checkLiveStreamNotBusy('issue');

  await assertBusyAndSingleSend('Claim', '#claim-form button[type="submit"]', '**/claim', {
    pathMatch: '/claim',
    livePriority: 'high',
    after: async () => {
      await page.locator('#release-form button[type="submit"]').waitFor();
    },
  });

  await assertBusyAndSingleSend('Release', '#release-form button[type="submit"]', '**/release', {
    pathMatch: '/release',
    livePriority: 'medium',
    after: async () => {
      await page.locator('#claim-form button[type="submit"]').waitFor();
    },
  });

  // Clearing a required field while Datastar is retrying fires `invalid` and
  // stops the retry without `finished`: the button must unlock and work again.
  const abortAnswer = route => route.abort('connectionrefused');
  await page.route('**/answer', abortAnswer);
  try {
    const answerBox = page.locator('.ask-answer textarea').first();
    const answerBtn = page.locator('.ask-answer button[type="submit"]').first();
    await answerBox.fill('Temporary answer before clear');
    await answerBtn.click();
    await page.waitForFunction(() => document.querySelector('.ask-answer button[type="submit"]')?.getAttribute('aria-busy') === 'true');
    await page.waitForTimeout(300);
    await answerBox.fill('');
    await page.waitForFunction(
      () => document.querySelector('.ask-answer button[type="submit"]')?.getAttribute('aria-busy') === null,
      null,
      {timeout: 5000},
    );
  } finally {
    await page.unroute('**/answer', abortAnswer);
  }

  await page.locator('.ask-answer textarea').first().fill('Yes, ship busy buttons');
  await assertBusyAndSingleSend('Answer', '.ask-answer button[type="submit"]', '**/answer', {
    pathMatch: '/answer',
    livePriority: 'low',
    after: async () => {
      await page.locator('.ask-answer').waitFor({state: 'detached'});
    },
  });

  await page.locator('#comment-form textarea').fill('First slow comment');
  await assertBusyAndSingleSend('Comment', '#comment-form button.primary', '**/comment', {
    pathMatch: '/comment',
    after: async () => {
      await page.locator('#comments').getByText('First slow comment').waitFor();
      await page.waitForFunction(() => document.querySelector('#comment-form button.primary')?.getAttribute('aria-busy') === null);
    },
  });

  // 3. Refused write (empty comment -> 200 SSE flash): button recovers.
  const commentBtn = page.locator('#comment-form button.primary');
  await page.locator('#comment-form textarea').fill('');
  await commentBtn.click();
  await page.locator('#flash').waitFor({state: 'visible'});
  await page.waitForFunction(() => document.querySelector('#comment-form button.primary')?.getAttribute('aria-busy') === null);

  // 4. Failed write (HTTP 500): button recovers and subsequent click works.
  let failOnce = true;
  const fail500 = route => {
    if (failOnce) {
      failOnce = false;
      return route.fulfill({status: 500, body: 'server error'});
    }
    return route.continue();
  };
  await page.route('**/comment', fail500);
  try {
    await page.locator('#comment-form textarea').fill('Retry after 500');
    await commentBtn.click();
    await page.waitForFunction(() => document.querySelector('#flash')?.textContent.includes('did not reach the server'));
    await page.waitForFunction(() => document.querySelector('#comment-form button.primary')?.getAttribute('aria-busy') === null);
    await commentBtn.click();
    await page.locator('#comments').getByText('Retry after 500').waitFor();
  } finally {
    await page.unroute('**/comment', fail500);
  }

  // 5. Dropped connection retry: button stays busy while Datastar retries,
  // blocking duplicate clicks, and clears once the retry lands.
  let attempts = 0;
  const abortThenSlow = async route => {
    attempts += 1;
    if (attempts === 1) return route.abort('connectionrefused');
    await new Promise(r => setTimeout(r, 800));
    return route.continue();
  };
  await page.route('**/comment', abortThenSlow);
  try {
    await page.locator('#comment-form textarea').fill('Landed on retry');
    await commentBtn.click();
    await page.waitForFunction(() => document.querySelector('#comment-form button.primary')?.getAttribute('aria-busy') === 'true');
    // Wait for attempt 1 to abort and Datastar to enter retrying, then click again.
    await page.waitForTimeout(300);
    if (await commentBtn.getAttribute('aria-busy') !== 'true') {
      throw new Error('comment button lost aria-busy while retrying');
    }
    await commentBtn.click();
    await page.locator('#comments').getByText('Landed on retry').waitFor({timeout: 15000});
    await page.waitForFunction(() => document.querySelector('#comment-form button.primary')?.getAttribute('aria-busy') === null);
    if (attempts !== 2) throw new Error(`expected 2 attempts (initial abort + single retry), got ${attempts}`);
  } finally {
    await page.unroute('**/comment', abortThenSlow);
  }

  await checkLiveStreamNotBusy('issue-end');
  return 'busy buttons browser passed';
}
