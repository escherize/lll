async page => {
  // LLL-1007: a write whose connection fails says so within 5 seconds while
  // Datastar keeps trying; when the server answers, the change lands and the
  // message goes. The caller made KEYW-1.
  const base = await page.evaluate(() => location.origin);
  const must = (ok, why) => { if (!ok) throw new Error(why); };
  const flash = page.locator('#flash');
  await page.goto(`${base}/t/KEYW/issue/KEYW-1`);
  must(await flash.getAttribute('role') === 'alert' && await flash.getAttribute('aria-atomic') === 'true', 'the strip has no alert role before its first message');
  try {
    await page.route('**/priority', route => route.abort('connectionrefused'));
    await page.locator('#prio-form select').selectOption('urgent');
    await flash.getByText('has not reached the server yet. Still trying.', {exact: false}).waitFor({timeout: 5000});
    await page.unroute('**/priority');
    await flash.waitFor({state: 'hidden', timeout: 15000});
    await page.reload();
    must(await page.locator('#prio-form select').inputValue() === 'urgent', 'the retried change did not land');

    // An answer that is an error, as from a proxy in front of the board.
    await page.route('**/priority', route => route.fulfill({status: 502, body: 'bad gateway'}));
    await page.locator('#prio-form select').selectOption('low');
    await flash.getByText('did not reach the server. Try again.', {exact: false}).waitFor({timeout: 5000});
    await page.unroute('**/priority');
    await page.locator('#prio-form select').selectOption('high');
    await flash.waitFor({state: 'hidden', timeout: 5000});
    return 'stalled write passed';
  } finally {
    await page.unroute('**/priority');
  }
}
