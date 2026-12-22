async page => {
  // LLL-1006: when a create's connection drops after the server stored it,
  // Datastar sends the POST again. The page's idempotency key makes the
  // second copy answer with the first record. The caller made KEYW-1.
  const base = await page.evaluate(() => location.origin);
  const must = (ok, why) => { if (!ok) throw new Error(why); };
  const count = async (path, text) => (await (await page.request.get(base + path)).text()).split(text).length - 1;
  const comments = text => count('/t/KEYW/issue/KEYW-1?raw', text);
  const issues = text => count('/t/KEYW/issues?raw', text);
  // The next POST to `path` reaches the server, then loses its connection.
  // Returns the body of every delivery, repeats included.
  const dropNext = async path => {
    const sent = [];
    await page.unroute('**' + path);
    await page.route('**' + path, async route => {
      sent.push(route.request().postData());
      if (sent.length > 1) return route.continue();
      await route.fetch();
      await route.abort('connectionreset');
    });
    return sent;
  };
  const resent = (sent, what) => must(sent.length === 2 && sent[0] === sent[1], `${what}: expected one identical resend, got ${sent.length} deliveries`);
  // The server empties a field only on success, so empty means answered.
  const emptied = selector => page.waitForFunction(s => document.querySelector(s).value === '', selector, {timeout: 15000});

  try {
    await page.goto(`${base}/t/KEYW/issue/KEYW-1`);
    const text = page.locator('#comment-form textarea');
    const say = async body => {
      await text.fill(body);
      await page.locator('#comment-form button').click();
    };
    let sent = await dropNext('/comment');
    await say('dropped comment');
    await emptied('#comment-form textarea');
    resent(sent, 'comment');
    must(await comments('dropped comment') === 1, 'a dropped connection stored the comment twice');

    // Control: with no key the same resend stores two.
    sent = await dropNext('/comment');
    await page.locator('#comment-form').evaluate(form => { form.elements.idempotency_key.disabled = true; });
    await say('unkeyed comment');
    await emptied('#comment-form textarea');
    must(await comments('unkeyed comment') === 2, 'control: an unkeyed resend did not store twice');

    // The first text is stored but its answer is lost; edited text sent next
    // is a new comment, not a changed body under a used key.
    sent = await dropNext('/comment');
    await say('lost answer');
    while (!sent.length) await page.waitForTimeout(20);
    await say('edited after');
    await emptied('#comment-form textarea');
    must(await comments('lost answer') === 1 && await comments('edited after') === 1, 'an edit after a lost answer was not stored on its own');
    await page.unroute('**/comment');

    for (const body of ['one of two', 'two of two', 'meant twice', 'meant twice']) {
      await say(body);
      await emptied('#comment-form textarea');
    }
    must(await comments('one of two') === 1 && await comments('two of two') === 1, 'two different comments in a row were not both stored');
    must(await comments('meant twice') === 2, 'the same comment sent twice on purpose was not stored twice');

    // LLL-1035: the same for an upload. The page's own fetch loses the answer
    // here, because a routed request does not carry a file's bytes.
    const upload = async (name, keyed) => {
      await page.evaluate(([name, keyed]) => {
        const real = window.fetch;
        window.uploadsSent = 0;
        window.fetch = async (url, options) => {
          if (!String(url).endsWith('/attachments/upload')) return real(url, options);
          const answer = await real(url, options);
          if (++window.uploadsSent > 1) { window.fetch = real; return answer; }
          await answer.text();
          throw new TypeError('Failed to fetch');
        };
        const form = document.getElementById('attachment-upload');
        const picked = new DataTransfer();
        picked.items.add(new File(['sent twice'], name));
        form.elements.file.files = picked.files;
        form.elements.file.dispatchEvent(new Event('input', {bubbles: true}));
        form.elements.idempotency_key.disabled = !keyed;
      }, [name, keyed]);
      await page.locator('#attachment-upload button').click();
      await page.waitForFunction(() => window.uploadsSent === 2 && !document.getElementById('attachment-upload').elements.file.files.length, null, {timeout: 15000});
      await page.reload();
      return page.locator('.attachment-item', {hasText: name.split('.')[0]}).count();
    };
    must(await upload('keyed_upload.txt', true) === 1, 'a dropped connection attached the file twice');
    must(await upload('unkeyed_upload.txt', false) === 2, 'control: an unkeyed resend did not attach the file twice');

    await page.goto(`${base}/t/KEYW/`);
    sent = await dropNext('/create');
    await page.locator('#new-title').fill('dropped quick issue');
    await page.locator('#new-title').press('Enter');
    await emptied('#new-title');
    resent(sent, 'one-line create');
    must(await issues('dropped quick issue') === 1, 'a dropped connection filed the issue twice');

    // The dialog opens with the topbar's title, which fires no input event.
    await page.locator('#new-title').fill('dropped dialog issue');
    await page.locator('#ni-expand').click();
    await page.waitForFunction(() => document.activeElement?.id === 'ni-title');
    await page.locator('#ni-more').check();
    sent = await dropNext('/create');
    await page.locator('#ni-create').click();
    await emptied('#ni-title');
    resent(sent, 'dialog create');
    must(await issues('dropped dialog issue') === 1, 'a dropped connection filed the dialog issue twice');
    await page.unroute('**/create');
    await page.locator('#ni-title').fill('dropped dialog issue');
    await page.locator('#ni-create').click();
    await emptied('#ni-title');
    must(await issues('dropped dialog issue') === 2, 'the same issue filed again on purpose was not stored');
    await page.locator('#ni-more').uncheck();
    await page.locator('#ni-title').press('Escape');
    return 'keyed writes passed';
  } finally {
    await page.unroute('**/comment');
    await page.unroute('**/create');
  }
}
