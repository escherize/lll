// LLL-1046: every page's content starts at one of the two gutters, and so does
// every row on it. Measures visible content (text, icons, controls), not boxes,
// from the left edge of the main area.
async page => {
  const origin = await page.evaluate(() => location.origin);
  const pages = {
    list: ['/t/__TEAM__/', '/t/__TEAM__/issues', '/t/__TEAM__/projects', '/t/__TEAM__/docs', '/t/__TEAM__/search?q=__WORD__', '/t/NOSUCHTEAM/'],
    read: ['/issue/__KEY__', '/t/__TEAM__/doc/__SLUG__', '/settings', '/permissions'],
  };
  const report = [], wrong = [];
  for (const width of [1720, 1280, 390]) {
    await page.setViewportSize({width, height: 900});
    for (const [kind, paths] of Object.entries(pages)) for (const path of paths) {
      await page.goto(origin + path);
      const seen = await page.evaluate(kind => {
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
        // Rows sit on the gutter too, not only the bar or heading above them.
        const rows = {};
        for (const row of ['.itbl tr:not(.itbl-empty)', '.pj-group-toggle', '.dl-row', '.sr', '.set-nav a', '.set-nav h2', '.thread > h2', '.issue-desc', '.composer', '.perm-heading', '.perm-section']) {
          const found = [...main.querySelectorAll(row)].map(first).filter(Number.isFinite);
          // On a phone the settings nav is one sideways strip: only its first item is at the edge.
          if (found.length) rows[row] = row.startsWith('.set-nav') ? Math.min(...found) : found.find(x => x !== Math.min(...found)) ?? found[0];
        }
        const token = getComputedStyle(document.documentElement).getPropertyValue(`--gutter-${kind}`);
        return {first: first(main), rows, want: parseFloat(token)};
      }, kind);
      const line = `${width} ${kind} ${path}: ${seen.first} ${JSON.stringify(seen.rows)} (gutter ${seen.want})`.replaceAll('"', '');
      report.push(line);
      if ([seen.first, ...Object.values(seen.rows)].some(x => x !== seen.want)) wrong.push(line);
    }
  }
  if (wrong.length) throw new Error('pages off their gutter:\n' + wrong.join('\n'));
  return {verdict: 'every page starts at its gutter', report};
}
