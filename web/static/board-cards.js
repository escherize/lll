// Board card and issue thread behaviors:
// - LLL-1048: highlight any card moved by a live update.
// - LLL-1052: safe card actions menu (keyboard + touch) on each card.
// - LLL-1068: fold/expand runs of >= 5 consecutive bot comments on the issue page.
(() => {
  const board = document.getElementById('board');
  if (!board) return;

  const HIGHLIGHT_CLASS = 'card-moved';
  const HIGHLIGHT_MS = 1000;
  const reducedMotion = window.matchMedia?.('(prefers-reduced-motion: reduce)') ?? null;
  const activeHighlights = new Map(); // cardId -> { timer, startedAt, expiresAt }

  const snapshotBoard = (root) => {
    const byCard = new Map();
    const cols = new Map();
    for (const col of root.querySelectorAll('.column[id]')) {
      const ids = [];
      for (const card of col.querySelectorAll('.card[id]')) {
        byCard.set(card.id, { colId: col.id, index: ids.length });
        ids.push(card.id);
      }
      cols.set(col.id, ids);
    }
    return { byCard, cols };
  };

  // Detect cards that changed column or moved position within their column.
  // Within a column, cards belonging to every maximum-length increasing
  // subsequence of prior indices stayed stationary relative to their column,
  // so adding, deleting, or moving one card never highlights siblings below it.
  const findMovedCards = (prev, next) => {
    const moved = [];
    for (const [colId, ids] of next.cols) {
      const stayed = [];
      for (const id of ids) {
        const before = prev.byCard.get(id);
        if (!before) continue;
        if (before.colId !== colId) {
          moved.push(id);
        } else {
          stayed.push({ id, oldIndex: before.index });
        }
      }
      const n = stayed.length;
      if (n < 2) continue;
      let sorted = true;
      for (let i = 1; i < n; i++) {
        if (stayed[i].oldIndex < stayed[i - 1].oldIndex) {
          sorted = false;
          break;
        }
      }
      if (sorted) continue;

      const lisEnd = new Array(n).fill(1);
      let maxLen = 1;
      for (let i = 0; i < n; i++) {
        for (let j = 0; j < i; j++) {
          if (stayed[j].oldIndex < stayed[i].oldIndex && lisEnd[j] + 1 > lisEnd[i]) {
            lisEnd[i] = lisEnd[j] + 1;
          }
        }
        if (lisEnd[i] > maxLen) maxLen = lisEnd[i];
      }
      if (maxLen === n) continue;

      const lisStart = new Array(n).fill(1);
      for (let i = n - 1; i >= 0; i--) {
        for (let j = i + 1; j < n; j++) {
          if (stayed[i].oldIndex < stayed[j].oldIndex && lisStart[j] + 1 > lisStart[i]) {
            lisStart[i] = lisStart[j] + 1;
          }
        }
      }

      const rankCount = new Map();
      for (let i = 0; i < n; i++) {
        if (lisEnd[i] + lisStart[i] - 1 === maxLen) {
          rankCount.set(lisEnd[i], (rankCount.get(lisEnd[i]) || 0) + 1);
        }
      }
      for (let i = 0; i < n; i++) {
        const inEveryLis = lisEnd[i] + lisStart[i] - 1 === maxLen && rankCount.get(lisEnd[i]) === 1;
        if (!inEveryLis) moved.push(stayed[i].id);
      }
    }
    return moved;
  };

  const clearHighlight = (id) => {
    const entry = activeHighlights.get(id);
    if (entry) {
      clearTimeout(entry.timer);
      activeHighlights.delete(id);
    }
    const el = document.getElementById(id);
    if (el) {
      el.classList.remove(HIGHLIGHT_CLASS);
      el.style.removeProperty('animation-delay');
    }
  };

  const clearAllHighlights = () => {
    for (const id of [...activeHighlights.keys()]) clearHighlight(id);
  };

  const highlightCard = (id) => {
    if (reducedMotion?.matches) return;
    const el = document.getElementById(id);
    if (!el) return;
    const existing = activeHighlights.get(id);
    if (existing) {
      clearTimeout(existing.timer);
      el.classList.remove(HIGHLIGHT_CLASS);
      el.style.removeProperty('animation-delay');
      void el.offsetWidth;
    }
    const now = Date.now();
    el.classList.add(HIGHLIGHT_CLASS);
    const timer = setTimeout(() => clearHighlight(id), HIGHLIGHT_MS);
    activeHighlights.set(id, { timer, startedAt: now, expiresAt: now + HIGHLIGHT_MS });
  };

  const reapplyActiveHighlights = () => {
    if (reducedMotion?.matches) {
      clearAllHighlights();
      return;
    }
    const now = Date.now();
    for (const [id, entry] of [...activeHighlights.entries()]) {
      if (entry.expiresAt <= now) {
        clearHighlight(id);
        continue;
      }
      const el = document.getElementById(id);
      if (el && !el.classList.contains(HIGHLIGHT_CLASS)) {
        const elapsed = Math.max(0, now - entry.startedAt);
        el.style.animationDelay = `-${elapsed}ms`;
        el.classList.add(HIGHLIGHT_CLASS);
      }
    }
  };

  // --- LLL-1052: safe card actions menu ---
  const menu = document.getElementById('card-menu');
  const statusEl = document.getElementById('card-menu-status');
  let activeKey = '';
  let activeHref = '';
  let openedAt = 0;
  let statusTimer = 0;

  const menuItems = () => (menu ? [...menu.querySelectorAll('[role="menuitem"]')] : []);

  const triggerForKey = (key) => {
    if (!key) return null;
    return document.querySelector(`#board .card-menu-btn[data-card-menu="${CSS.escape(key)}"]`);
  };

  const teamOfKey = (key) => {
    const dash = key.lastIndexOf('-');
    return dash > 0 ? key.slice(0, dash) : '';
  };

  const issueUrlFor = (key, href) => {
    const team = teamOfKey(key);
    if (team) return `${location.origin}/t/${team}/issue/${key}`;
    return new URL(href || `/issue/${key}`, location.origin).href;
  };

  const agentInstructionsFor = (key, href) => {
    const issueUrl = issueUrlFor(key, href);
    const section = [
      '',
      `## Your issue: ${key}`,
      '',
      issueUrl,
      '',
      `    lll issue view ${key} --raw    # read it fully first`,
      `    lll issue claim ${key}         # before you edit anything`,
    ].join('\n');
    const base = document.getElementById('agent-text')?.textContent || '';
    if (base) {
      const marker = '\n\n## Install the CLI';
      const idx = base.indexOf(marker);
      if (idx >= 0) return base.slice(0, idx) + '\n' + section + base.slice(idx);
      return base.trimEnd() + '\n' + section + '\n';
    }
    const team = teamOfKey(key) || 'KEY';
    return [
      `# lll board at ${location.origin}`,
      '',
      `You're on lll team ${team} at ${location.origin}.`,
      `Run \`lll attach --key ${team}\` in your working directory first.`,
      section.trimStart(),
      '',
    ].join('\n');
  };

  const copyText = async (text) => {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch (_) {
      const area = document.createElement('textarea');
      area.value = text;
      area.setAttribute('readonly', '');
      area.style.position = 'fixed';
      area.style.opacity = '0';
      document.body.append(area);
      area.select();
      let ok = false;
      try { ok = document.execCommand('copy'); } catch (_) { ok = false; }
      area.remove();
      return ok;
    }
  };

  const showStatus = (text) => {
    if (!statusEl) return;
    statusEl.textContent = text;
    statusEl.hidden = false;
    clearTimeout(statusTimer);
    statusTimer = setTimeout(() => {
      statusEl.hidden = true;
      statusEl.textContent = '';
    }, 1600);
  };

  const setExpanded = (key, expanded) => {
    const btn = triggerForKey(key);
    if (!btn) return;
    btn.setAttribute('aria-expanded', expanded ? 'true' : 'false');
    btn.closest('.card-slot')?.classList.toggle('menu-open', expanded);
  };

  const positionMenu = (btn) => {
    if (!menu || !btn) return;
    const rect = btn.getBoundingClientRect();
    const mw = menu.offsetWidth || 196;
    const mh = menu.offsetHeight || 136;
    const left = Math.max(8, Math.min(rect.right - mw, window.innerWidth - mw - 8));
    let top = rect.bottom + 4;
    if (top + mh > window.innerHeight - 8) {
      top = Math.max(8, rect.top - mh - 4);
    }
    menu.style.left = `${left}px`;
    menu.style.top = `${top}px`;
  };

  const closeMenu = (restoreFocus = false) => {
    if (!menu || menu.hidden) return;
    const key = activeKey;
    setExpanded(key, false);
    menu.hidden = true;
    activeKey = '';
    activeHref = '';
    if (restoreFocus) triggerForKey(key)?.focus({ preventScroll: true });
  };

  const openMenu = (btn, focusWhich = 'first') => {
    if (!menu || !btn) return;
    const key = btn.dataset.cardMenu || '';
    const href = btn.dataset.cardHref || `/issue/${key}`;
    if (!key) return;
    if (!menu.hidden && activeKey === key) {
      closeMenu(true);
      return;
    }
    if (!menu.hidden) setExpanded(activeKey, false);
    activeKey = key;
    activeHref = href;
    openedAt = performance.now();
    const openLink = menu.querySelector('[data-card-action="open"]');
    if (openLink) openLink.setAttribute('href', href);
    menu.setAttribute('aria-label', `Card actions for ${key}`);
    menu.hidden = false;
    setExpanded(key, true);
    positionMenu(btn);
    const items = menuItems();
    if (items.length) {
      (focusWhich === 'last' ? items[items.length - 1] : items[0]).focus({ preventScroll: true });
    }
  };

  const syncMenuAfterMorph = () => {
    if (!menu || menu.hidden || !activeKey) return;
    const btn = triggerForKey(activeKey);
    if (!btn) {
      closeMenu(false);
      return;
    }
    setExpanded(activeKey, true);
    positionMenu(btn);
  };

  if (menu) {
    document.addEventListener('click', (event) => {
      const target = event.target instanceof Element ? event.target : event.target?.parentElement;
      const btn = target?.closest?.('.card-menu-btn');
      if (btn) {
        event.preventDefault();
        event.stopPropagation();
        openMenu(btn, 'first');
        return;
      }
      if (!menu.hidden && !menu.contains(target)) {
        closeMenu(false);
      }
    });

    document.addEventListener('keydown', (event) => {
      const target = event.target instanceof Element ? event.target : null;
      const btn = target?.closest?.('.card-menu-btn');
      if (btn) {
        if (event.key === 'ArrowDown') {
          event.preventDefault();
          openMenu(btn, 'first');
        } else if (event.key === 'ArrowUp') {
          event.preventDefault();
          openMenu(btn, 'last');
        } else if (event.key === 'Escape' && !menu.hidden) {
          event.preventDefault();
          closeMenu(true);
        }
        return;
      }
      if (!menu.hidden && event.key === 'Escape') {
        event.preventDefault();
        event.stopPropagation();
        closeMenu(true);
      }
    });

    menu.addEventListener('keydown', (event) => {
      const items = menuItems();
      if (!items.length) return;
      const idx = items.indexOf(document.activeElement);
      if (event.key === 'ArrowDown') {
        event.preventDefault();
        event.stopPropagation();
        items[(idx + 1 + items.length) % items.length].focus();
      } else if (event.key === 'ArrowUp') {
        event.preventDefault();
        event.stopPropagation();
        items[(idx - 1 + items.length) % items.length].focus();
      } else if (event.key === 'Home') {
        event.preventDefault();
        event.stopPropagation();
        items[0].focus();
      } else if (event.key === 'End') {
        event.preventDefault();
        event.stopPropagation();
        items[items.length - 1].focus();
      } else if (event.key === 'Escape') {
        event.preventDefault();
        event.stopPropagation();
        closeMenu(true);
      } else if (event.key === 'Tab') {
        closeMenu(false);
      }
    });

    menu.addEventListener('click', async (event) => {
      const target = event.target instanceof Element ? event.target : event.target?.parentElement;
      const item = target?.closest?.('[data-card-action]');
      if (!item || !activeKey) return;
      const action = item.dataset.cardAction;
      if (action === 'open') {
        closeMenu(false);
        return;
      }
      event.preventDefault();
      const key = activeKey;
      const href = activeHref;
      let ok = false;
      let msg = '';
      if (action === 'copy-key') {
        ok = await copyText(key);
        msg = ok ? `Copied ${key}` : 'Copy failed';
      } else if (action === 'copy-link') {
        ok = await copyText(issueUrlFor(key, href));
        msg = ok ? `Copied link for ${key}` : 'Copy failed';
      } else if (action === 'copy-agent') {
        ok = await copyText(agentInstructionsFor(key, href));
        msg = ok ? `Copied agent instructions for ${key}` : 'Copy failed';
      }
      closeMenu(true);
      if (msg) showStatus(msg);
    });

    window.addEventListener('resize', () => closeMenu(false));
    document.addEventListener('scroll', (event) => {
      if (menu.hidden || menu.contains(event.target)) return;
      // Ignore queued scroll events from focusing or scrolling the trigger into
      // view right before open; reposition instead of dismissing immediately.
      if (performance.now() - openedAt < 150) {
        const btn = triggerForKey(activeKey);
        if (btn) positionMenu(btn);
        return;
      }
      closeMenu(false);
    }, true);
  }

  let previous = snapshotBoard(board);
  let scheduled = false;

  const syncAfterPatch = () => {
    scheduled = false;
    const currentBoard = document.getElementById('board');
    if (!currentBoard) return;
    const next = snapshotBoard(currentBoard);
    const moved = findMovedCards(previous, next);
    previous = next;
    reapplyActiveHighlights();
    for (const id of moved) highlightCard(id);
    syncMenuAfterMorph();
  };

  document.addEventListener('datastar-fetch', ({ detail }) => {
    if (detail?.el !== document.body || detail?.type !== 'datastar-patch-elements') return;
    if (scheduled) return;
    scheduled = true;
    queueMicrotask(syncAfterPatch);
  });

  reducedMotion?.addEventListener?.('change', (event) => {
    if (event.matches) clearAllHighlights();
  });
})();

// LLL-1068: fold/expand runs of >= 5 consecutive bot comments on the issue page.
// Preserves expanded state across live SSE morphs, keeps comments already visible
// or received live during this session unhidden, and reveals #comment-<id> targets
// on page load and hashchange only (never scrolling or reopening on later patches).
(() => {
  const commentsRoot = document.getElementById('comments');
  if (!commentsRoot) return;

  const expandedFolds = new Set();
  const seenCommentIds = new Set();
  const pinnedVisibleIds = new Set();

  const recordInitialComments = () => {
    for (const el of document.querySelectorAll('#comments .comment[id]')) {
      seenCommentIds.add(el.id);
      if (!el.closest('.bot-fold-items[hidden]')) {
        pinnedVisibleIds.add(el.id);
      }
    }
  };

  const applyFold = (fold) => {
    const id = fold.dataset.foldId;
    const items = fold.querySelector('.bot-fold-items');
    const btn = fold.querySelector('.bot-fold-toggle');
    if (!items || !btn) return;
    const expanded = expandedFolds.has(id);
    if (expanded) {
      items.hidden = false;
      items.classList.remove('has-pinned');
      for (const c of items.querySelectorAll(':scope > .comment')) {
        c.classList.remove('comment-pinned');
      }
      btn.hidden = false;
      btn.setAttribute('aria-expanded', 'true');
      btn.textContent = 'Hide older';
      return;
    }

    const foldedComments = [...items.querySelectorAll(':scope > .comment[id]')];
    let pinnedCount = 0;
    for (const c of foldedComments) {
      const pinned = pinnedVisibleIds.has(c.id);
      c.classList.toggle('comment-pinned', pinned);
      if (pinned) pinnedCount++;
    }
    const hiddenCount = foldedComments.length - pinnedCount;
    if (pinnedCount > 0) {
      items.hidden = false;
      items.classList.add('has-pinned');
    } else {
      items.hidden = true;
      items.classList.remove('has-pinned');
    }
    btn.hidden = hiddenCount === 0;
    btn.setAttribute('aria-expanded', 'false');
    btn.textContent = `Show all ${fold.dataset.foldTotal || ''}`.trim();
  };

  const expandHashTarget = () => {
    if (!location.hash.startsWith('#comment-')) return;
    const target = document.getElementById(location.hash.slice(1));
    const fold = target?.closest?.('.bot-fold-items')?.closest?.('.bot-fold');
    if (!fold) return;
    const id = fold.dataset.foldId;
    if (!id) return;
    expandedFolds.add(id);
    applyFold(fold);
    target.scrollIntoView({ block: 'nearest' });
  };

  const syncFoldsAfterMorph = () => {
    for (const el of document.querySelectorAll('#comments .comment[id]')) {
      if (!seenCommentIds.has(el.id)) {
        seenCommentIds.add(el.id);
        pinnedVisibleIds.add(el.id);
      }
    }
    for (const fold of document.querySelectorAll('#comments .bot-fold[data-fold-id]')) {
      applyFold(fold);
    }
  };

  document.addEventListener('click', (event) => {
    const target = event.target instanceof Element ? event.target : event.target?.parentElement;
    const btn = target?.closest?.('.bot-fold-toggle');
    if (!btn) return;
    const fold = btn.closest('.bot-fold');
    const id = fold?.dataset.foldId;
    if (!fold || !id) return;
    const next = !expandedFolds.has(id);
    if (next) {
      expandedFolds.add(id);
    } else {
      expandedFolds.delete(id);
      for (const c of fold.querySelectorAll('.bot-fold-items > .comment[id]')) {
        pinnedVisibleIds.delete(c.id);
      }
    }
    applyFold(fold);
  });

  window.addEventListener('hashchange', expandHashTarget);

  document.addEventListener('datastar-fetch', ({ detail }) => {
    if (detail?.el !== document.body || detail?.type !== 'datastar-patch-elements') return;
    queueMicrotask(syncFoldsAfterMorph);
  });

  recordInitialComments();
  expandHashTarget();
})();
