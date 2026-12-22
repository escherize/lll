// Board card behaviors (LLL-1048): highlight any card moved by a live update.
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
