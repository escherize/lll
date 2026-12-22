// LLL-1046: every page's content starts at one of the two gutters, and so does
// every row on it. Measures visible content (text, icons, controls), not boxes,
// from the left edge of the main area.
async page => {
  const origin = await page.evaluate(() => location.origin);
  // Each page, with the rows that must be on it and on the gutter. A selector
  // that matches nothing is an error, so a renamed class cannot hide its row.
  const pages = {
    list: {
      '/t/__TEAM__/': ['.column'],
      '/t/__TEAM__/issues': ['.itbl-bar', '.itbl tbody tr'],
      '/t/__TEAM__/projects': ['.pj-group-toggle'],
      '/t/__TEAM__/docs': ['.itbl-bar', '.dl-row'],
      '/t/__TEAM__/search?q=__WORD__': ['.sr'],
      '/t/NOSUCHTEAM/': ['.flash'],
    },
    read: {
      '/issue/__KEY__': ['.issue-main', '.issue-desc', '.thread > h2', '.composer'],
      '/t/__TEAM__/doc/__SLUG__': ['.issue-main', '.issue-desc'],
      '/settings': ['.set-nav h2', '.set-nav a'],
      '/permissions': ['.perm-heading'],
    },
  };
  const report = [], wrong = [];
  const viewport = page.viewportSize();
  for (const width of [1720, 1280, 390]) {
    await page.setViewportSize({width, height: 900});
    for (const [kind, paths] of Object.entries(pages)) for (const [path, selectors] of Object.entries(paths)) {
      await page.goto(origin + path);
      const seen = await page.evaluate(([kind, selectors]) => {
        const main = document.getElementById('main-content');
        const left = main.getBoundingClientRect().left;
        const skip = '.topbar, dialog, script, style, option, [hidden], .perm-hidden-label';
        const seen = [];
        const add = (el, box) => {
          if (box.width > 1 && box.height > 1 && el.checkVisibility() && !el.closest(skip)) seen.push([Math.round(box.left - left), el]);
        };
        const text = document.createTreeWalker(main, NodeFilter.SHOW_TEXT);
        while (text.nextNode()) if (text.currentNode.data.trim()) {
          const range = document.createRange();
          range.selectNodeContents(text.currentNode);
          add(text.currentNode.parentElement, range.getBoundingClientRect());
        }
        for (const el of main.querySelectorAll('svg, input, select, textarea, button, .btn, .column, .flash, .set-nav-mark')) add(el, el.getBoundingClientRect());
        const first = root => Math.min(...seen.filter(([, el]) => root.contains(el)).map(([x]) => x));
        const want = parseFloat(getComputedStyle(document.documentElement).getPropertyValue(`--gutter-${kind}`));
        // Where the bar wraps depends on its data, and any control can start a
        // line. So give each its own line, and measure them all.
        const lines = bar => {
          bar.style.cssText = 'flex-direction: column; align-items: flex-start';
          const starts = [...bar.children].filter(el => el.offsetWidth).map(el => Math.round(el.getBoundingClientRect().left - left));
          bar.style.cssText = '';
          return starts;
        };
        const rows = {};
        for (const row of selectors) {
          let found = [...main.querySelectorAll(row)];
          // The columns, and the settings nav on a phone, are one sideways strip: only its first item is at the edge.
          if (row === '.column' || row.startsWith('.set-nav')) found = found.slice(0, 1);
          found = found.flatMap(el => row === '.itbl-bar' ? lines(el) : [first(el)]).filter(Number.isFinite);
          rows[row] = found.length ? found.find(x => x !== want) ?? want : 'missing';
        }
        return {first: first(main), rows, want};
      }, [kind, selectors]);
      const line = `${width} ${kind} ${path}: ${seen.first} ${JSON.stringify(seen.rows)} (gutter ${seen.want})`.replaceAll('"', '');
      report.push(line);
      if ([seen.first, ...Object.values(seen.rows)].some(x => x !== seen.want)) wrong.push(line);
    }
  }
  // The suite's later scripts share this page and expect its size.
  await page.setViewportSize(viewport);
  if (wrong.length) throw new Error('pages off their gutter:\n' + wrong.join('\n'));
  return {verdict: 'every page starts at its gutter', report};
}
