// LLL-1029: native modal <dialog> focus trap, Escape handling, 390px scroll,
// and plain-HTTP fallback copy inside the one-time bot-prompt dialog.
//
// e2e_web.sh substitutes __WEB__, __TEAM__, __BOARD_TOKEN__, __MEMBER_TOKEN__.
async page => {
  const web = '__WEB__';
  const team = '__TEAM__';
  const boardToken = '__BOARD_TOKEN__';
  const memberToken = '__MEMBER_TOKEN__';
  const origin = web.replace(/^(https?:\/\/[^/]+).*$/, '$1');
  const host = origin.replace(/^https?:\/\//, '').replace(/:\d+$/, '');
  const setCookie = async tok => {
    await page.context().clearCookies();
    await page.context().addCookies([{name: 'lll_board', value: tok, domain: host, path: '/'}]);
  };
  await page.context().grantPermissions(['clipboard-read', 'clipboard-write'], {origin});

  try {
    // --- New-issue dialog (#ni-dialog) ---
    await setCookie(boardToken);
    await page.setViewportSize({width: 1280, height: 900});
    await page.goto(`${origin}/t/${team}/`);
    await page.locator('#new-title').waitFor();

    // Title carryover + native modal <dialog>.
    await page.locator('#new-title').fill('Carried modal title');
    await page.locator('#ni-expand').click();
    await page.locator('#ni-dialog[open]').waitFor();
    await page.waitForFunction(() => document.activeElement?.id === 'ni-title');
    if (await page.locator('#ni-title').inputValue() !== 'Carried modal title') {
      throw new Error('title did not carry over into #ni-dialog');
    }

    // Tab and Shift+Tab cycle strictly inside #ni-dialog.
    for (let i = 0; i < 16; i++) {
      await page.keyboard.press('Tab');
      const inside = await page.evaluate(() => document.getElementById('ni-dialog').contains(document.activeElement));
      if (!inside) throw new Error(`Tab escaped #ni-dialog on step ${i}`);
    }
    await page.locator('#ni-create').focus();
    await page.keyboard.press('Tab');
    if (!await page.evaluate(() => document.activeElement?.classList.contains('ni-x'))) {
      throw new Error('Tab from #ni-create did not wrap to .ni-x');
    }
    await page.keyboard.press('Shift+Tab');
    if (!await page.evaluate(() => document.activeElement?.id === 'ni-create')) {
      throw new Error('Shift+Tab from .ni-x did not wrap to #ni-create');
    }

    // Escape closes #ni-dialog and returns focus to #ni-expand.
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !document.getElementById('ni-dialog').open);
    await page.waitForFunction(() => document.activeElement?.id === 'ni-expand');

    // At 390px on a short viewport, #ni-dialog fits and scrolls inside itself.
    await page.setViewportSize({width: 390, height: 340});
    await page.locator('#ni-expand').click();
    await page.locator('#ni-dialog[open]').waitFor();
    await page.waitForTimeout(150);
    const niMobile = await page.evaluate(() => {
      const dlg = document.getElementById('ni-dialog');
      const form = document.getElementById('ni-form');
      const box = dlg.getBoundingClientRect();
      const before = form.scrollTop;
      form.scrollTop = 100;
      const after = form.scrollTop;
      form.scrollTop = 0;
      return {left: box.left, right: box.right, bottom: box.bottom, scrolled: after > before};
    });
    if (niMobile.left < 0 || niMobile.right > 390.5 || niMobile.bottom > 340.5 || !niMobile.scrolled) {
      throw new Error('new-issue dialog failed 390px fit/scroll: ' + JSON.stringify(niMobile));
    }
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !document.getElementById('ni-dialog').open);

    // --- Bot-prompt dialog (#bot-result) ---
    await setCookie(memberToken);
    await page.setViewportSize({width: 1280, height: 900});
    await page.goto(`${origin}/t/${team}/`);
    await page.locator('.rail-bot > summary').click();
    await page.locator('.rail-bot input[name=name]').fill('modal-copy-check');
    await page.locator('.rail-bot button', {hasText: 'Mint for'}).click();
    await page.locator('#bot-result[open]').waitFor();
    const promptText = await page.locator('#bot-prompt').textContent();
    if (!promptText || !promptText.includes('export LLL_TOKEN=')) {
      throw new Error('bot prompt missing token');
    }

    // Escape before Copy or Done does not discard the prompt (even pressed twice).
    await page.keyboard.press('Escape');
    await page.waitForTimeout(150);
    await page.keyboard.press('Escape');
    await page.waitForTimeout(150);
    if (!await page.evaluate(() => document.getElementById('bot-result').open && !!document.getElementById('bot-prompt'))) {
      throw new Error('Escape discarded #bot-result before Copy or Done');
    }

    // Tab and Shift+Tab cycle strictly inside #bot-result.
    await page.locator('#bot-result [data-bot-copy]').focus();
    await page.keyboard.press('Tab');
    if (!await page.evaluate(() => document.activeElement?.hasAttribute('data-bot-done'))) {
      throw new Error('Tab from Copy did not move to Done');
    }
    await page.keyboard.press('Tab');
    if (!await page.evaluate(() => document.activeElement?.hasAttribute('data-bot-copy'))) {
      throw new Error('Tab from Done escaped #bot-result');
    }
    await page.keyboard.press('Shift+Tab');
    if (!await page.evaluate(() => document.activeElement?.hasAttribute('data-bot-done'))) {
      throw new Error('Shift+Tab from Copy escaped #bot-result');
    }

    // At 390px, #bot-result stays visible (outside hidden mobile rail), fits, and scrolls inside itself.
    await page.setViewportSize({width: 390, height: 220});
    await page.waitForTimeout(150);
    const botMobile = await page.evaluate(() => {
      const d = document.getElementById('bot-result');
      const body = d.querySelector('.bot-result-body');
      const box = d.getBoundingClientRect();
      const before = body.scrollTop;
      body.scrollTop = 80;
      const after = body.scrollTop;
      body.scrollTop = 0;
      return {left: box.left, right: box.right, bottom: box.bottom, scrolled: after > before};
    });
    if (botMobile.left < 0 || botMobile.right > 390.5 || botMobile.bottom > 220.5 || !botMobile.scrolled) {
      throw new Error('bot-result failed 390px fit/scroll: ' + JSON.stringify(botMobile));
    }

    // Plain-HTTP fallback Copy (no navigator.clipboard):
    // 1) A failed copy keeps Escape blocked so the one-time token is not lost.
    // 2) A succeeding fallback copy appends inside the modal dialog (not inert body),
    //    writes the prompt to the real clipboard, and unlocks Escape.
    await page.setViewportSize({width: 1280, height: 900});
    await page.evaluate(() => navigator.clipboard.writeText('BEFORE'));
    await page.evaluate(() => {
      window.__savedClipboard = Object.getOwnPropertyDescriptor(Navigator.prototype, 'clipboard');
      window.__savedExecCommand = document.execCommand;
      Object.defineProperty(navigator, 'clipboard', {configurable: true, value: undefined});
      document.execCommand = () => false;
    });
    await page.locator('#bot-result [data-bot-copy]').click();
    await page.waitForFunction(() => document.querySelector('#bot-result [data-bot-copy]')?.textContent === 'Copy failed');
    await page.keyboard.press('Escape');
    await page.waitForTimeout(150);
    if (!await page.evaluate(() => document.getElementById('bot-result').open && !!document.getElementById('bot-prompt'))) {
      throw new Error('failed Copy unlocked Escape and discarded #bot-result');
    }

    await page.evaluate(() => {
      document.execCommand = window.__savedExecCommand;
    });
    await page.locator('#bot-result [data-bot-copy]').click();
    await page.waitForFunction(() => document.querySelector('#bot-result [data-bot-copy]')?.textContent === 'Copied');
    const clipboardText = await page.evaluate(async () => {
      delete navigator.clipboard;
      if (window.__savedClipboard) Object.defineProperty(Navigator.prototype, 'clipboard', window.__savedClipboard);
      return navigator.clipboard.readText();
    });
    if (clipboardText !== promptText) {
      throw new Error(`plain-HTTP Copy inside <dialog> wrote wrong clipboard text: got ${JSON.stringify(clipboardText.slice(0, 80))}`);
    }
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => !document.getElementById('bot-result').open && document.getElementById('bot-result').childElementCount === 0);

    // Second mint: Escape stays blocked, Done closes and clears.
    await page.locator('.rail-bot input[name=name]').fill('modal-done-check');
    await page.locator('.rail-bot button', {hasText: 'Mint for'}).click();
    await page.locator('#bot-result[open]').waitFor();
    await page.keyboard.press('Escape');
    await page.waitForTimeout(150);
    if (!await page.evaluate(() => document.getElementById('bot-result').open)) {
      throw new Error('Escape closed second bot prompt before Copy or Done');
    }
    await page.locator('#bot-result [data-bot-done]').click();
    await page.waitForFunction(() => !document.getElementById('bot-result').open && document.getElementById('bot-result').childElementCount === 0);

    return 'modal dialogs browser passed';
  } finally {
    await setCookie(boardToken);
    await page.setViewportSize({width: 1280, height: 900});
  }
}
