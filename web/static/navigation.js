// Shared shell behavior also runs on pages without Datastar or an SSE stream.
const navigationToggle = document.getElementById('nav-toggle');
const navigationRail = document.getElementById('rail');
let closeMobileRail = () => {};
if (navigationToggle && navigationRail) {
  const setOpen = (open) => {
    navigationToggle.setAttribute('aria-expanded', String(open));
    navigationRail.classList.toggle('mobile-open', open);
  };
  closeMobileRail = () => setOpen(false);
  navigationToggle.addEventListener('click', () => {
    setOpen(navigationToggle.getAttribute('aria-expanded') !== 'true');
  });
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && navigationToggle.getAttribute('aria-expanded') === 'true') {
      setOpen(false);
      navigationToggle.focus();
    }
  });
}

// LLL-1041: fold the desktop rail to icons with '[' (stored in localStorage
// only; nothing is persisted on the server). Leave the DOM completely untouched
// for viewers who never fold the rail; add icon tooltips only while folded on
// laptop widths and remove them on unfold, keeping server-rendered titles intact.
const railFoldKey = 'lllRailFolded';
const railDesktopMedia = window.matchMedia ? window.matchMedia('(min-width: 721px)') : null;
const isLaptopRail = () => (railDesktopMedia ? railDesktopMedia.matches : window.innerWidth > 720);
const readRailFolded = () => {
  try { return localStorage.getItem(railFoldKey) === '1'; } catch (_) { return false; }
};
const writeRailFolded = (folded) => {
  try {
    if (folded) localStorage.setItem(railFoldKey, '1');
    else localStorage.removeItem(railFoldKey);
  } catch (_) {}
};
const syncFoldTitles = (show) => {
  if (!navigationRail) return;
  for (const link of navigationRail.querySelectorAll(':scope > a')) {
    if (show) {
      if (!link.hasAttribute('title')) {
        const label = link.querySelector('.rail-label')?.textContent.trim();
        if (label) {
          link.setAttribute('title', label);
          link.dataset.foldTitle = '1';
        }
      }
    } else if (link.dataset.foldTitle === '1') {
      link.removeAttribute('title');
      delete link.dataset.foldTitle;
    }
  }
};
const applyRailFolded = (folded) => {
  if (!navigationRail) return;
  document.documentElement.classList.toggle('rail-folded', folded);
  navigationRail.classList.toggle('rail-folded', folded);
  syncFoldTitles(folded && isLaptopRail());
};
if (navigationRail && readRailFolded()) {
  applyRailFolded(true);
}
if (navigationRail && railDesktopMedia) {
  railDesktopMedia.addEventListener('change', () => {
    if (navigationRail.classList.contains('rail-folded')) {
      syncFoldTitles(isLaptopRail());
    }
  });
}

// Delegation survives live rail morphs and works on non-Datastar pages too.
document.addEventListener('submit', async (event) => {
  const form = event.target.closest('form[data-delete-view]');
  if (!form) return;
  event.preventDefault();
  const button = form.querySelector('button');
  if (button.disabled || !confirm(`Delete saved view “${form.dataset.deleteView}” for everyone? Issues and your current filters are kept.`)) return;
  button.disabled = true;
  button.setAttribute('aria-busy', 'true');
  button.title = 'Deleting…';
  const flash = () => document.getElementById('rail-views-flash');
  if (flash()) flash().hidden = true;
  try {
    const response = await fetch(form.action, {method: 'POST', body: new URLSearchParams(new FormData(form))});
    if (!response.ok) throw new Error((await response.text()).trim() || 'Could not delete the saved view. Reload and try again.');
    // Remove only this row, never replace newer rail state with a POST snapshot.
    // The live stream may already have removed it, so look up the current node.
    const rail = document.getElementById('rail-views');
    const row = document.getElementById('saved-view-' + new FormData(form).get('id'));
    // Disabling a focused button (or an SSE deletion) can leave focus on body.
    const restoreFocus = document.activeElement === button || document.activeElement === document.body;
    if (row) row.remove();
    rail.querySelector('.rg-empty').hidden = !!rail.querySelector('.rv-row');
    if (restoreFocus) document.getElementById('rail-views-title').focus();
  } catch (error) {
    if (flash()) {
      flash().textContent = error.message || 'Could not delete the saved view. Check your connection and try again.';
      flash().hidden = false;
    }
  } finally {
    button.disabled = false;
    button.removeAttribute('aria-busy');
    button.title = button.getAttribute('aria-label');
  }
});

// LLL-1005: say when the page has stopped receiving live updates. <body> owns
// the stream; the datastar-fetch listener below (LLL-1007) hands its events
// to streamEvent and keeps every other element's for itself.
let streamEvent = () => {};
const streamStatus = document.getElementById('stream-status');
if (streamStatus) {
  const [message, reload] = streamStatus.children;
  let stream = 'live'; // or 'retrying', or 'stopped', which only a reload ends
  let grace = 0;
  const say = (text) => {
    streamStatus.hidden = !text;
    reload.hidden = stream !== 'stopped';
    if (message.textContent !== text) message.textContent = text;
  };
  const paused = () => say('Live updates paused. Reconnecting.');
  // Most reconnects take about a second; only a longer one is worth saying.
  const pausedSoon = () => {
    clearTimeout(grace);
    grace = setTimeout(() => { if (!document.hidden) paused(); }, 3000);
  };
  reload.addEventListener('click', () => location.reload());
  streamEvent = (type) => {
    if (stream === 'stopped') return;
    if (type === 'datastar-patch-elements') {
      stream = 'live';
      clearTimeout(grace);
      say('');
    } else if (type === 'retrying' && stream === 'live') {
      stream = 'retrying';
      pausedSoon();
    } else if (type === 'retries-failed' || type === 'finished') {
      // Datastar closes a hidden tab's stream without 'finished', so this is
      // always the end.
      stream = 'stopped';
      clearTimeout(grace);
      say('Live updates stopped.');
    }
  };
  // Showing a tab reopens its stream at once. Start the wait again, so coming
  // back to a page that recovers does not flash the strip.
  document.addEventListener('visibilitychange', () => {
    if (stream === 'stopped') return;
    clearTimeout(grace);
    if (document.hidden) say('');
    else if (stream === 'retrying') pausedSoon();
  });
  // A board on this machine still answers with no network, so ask it first.
  window.addEventListener('offline', () => {
    fetch('/static/navigation.js', {method: 'HEAD', cache: 'no-store'}).catch(() => {
      if (stream !== 'stopped' && !document.hidden) paused();
    });
  });
  window.addEventListener('online', () => {
    if (stream === 'live') say('');
  });
}

// LLL-447: the ⌘K palette's keyboard half. The markup is rendered with every
// rail (shell.html) and the search half arrives from the server; what is left
// is opening, filtering the static Go-to rows, and moving a selection. Plain
// JS on purpose: this is the one shell behaviour that has to work on a page
// whose Datastar has not booted yet.
let openPalette = null;
let openComposerFromPalette = () => {};
const copyTextToClipboard = async (text, host) => {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch (_) {
    const area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.opacity = '0';
    (host || document.body).append(area);
    area.select();
    let copied = false;
    try { copied = document.execCommand('copy'); } catch (_) { copied = false; }
    area.remove();
    return copied;
  }
};
const copyStates = new WeakMap();
const flashCopyButton = (button, copied) => {
  if (!button) return;
  const state = copyStates.get(button) || {label: button.textContent, restore: 0};
  copyStates.set(button, state);
  if (copied) button.dispatchEvent(new CustomEvent('lll-copied', {bubbles: true}));
  button.textContent = copied ? 'Copied' : 'Copy failed';
  clearTimeout(state.restore);
  state.restore = setTimeout(() => { button.textContent = state.label; }, 1600);
};
const shellStatusEl = document.getElementById('shell-status');
let shellStatusTimer = 0;
const showShellStatus = (text, isError) => {
  if (!shellStatusEl) return;
  clearTimeout(shellStatusTimer);
  shellStatusEl.textContent = text;
  shellStatusEl.classList.toggle('error', !!isError);
  shellStatusEl.setAttribute('role', isError ? 'alert' : 'status');
  shellStatusEl.hidden = !text;
  if (text) {
    shellStatusTimer = setTimeout(() => {
      shellStatusEl.hidden = true;
    }, isError ? 4000 : 2400);
  }
};
const palette = document.getElementById('cmdk');
if (palette && typeof palette.showModal === 'function') {
  const field = document.getElementById('cmdk-q');
  const actions = document.getElementById('cmdk-actions');
  const goTo = document.getElementById('cmdk-goto');
  const none = document.getElementById('cmdk-none');
  const results = document.getElementById('cmdk-results');
  const defaultNoneText = none ? none.textContent : '';
  const failedShortText = 'Search did not answer.';
  const failedNoneText = 'Search did not answer. Enter tries the search page.';
  let searchFailed = false;
  // The server's answer says its own empty case ("no issue matches x"), so
  // this line is only for the case it cannot cover: nothing typed matches a
  // destination and no answer has arrived, including when the fetch never
  // happens at all, or when the search request failed. Keep the Enter-to-search
  // hint visible only when no selectable row is shown, so it never contradicts
  // what Enter actually opens.
  const sayNone = () => {
    const hasRows = shown().length > 0;
    for (const hint of results.querySelectorAll('[data-cmdk-enter-hint]')) {
      hint.hidden = hasRows;
    }
    if (!none) return;
    none.textContent = searchFailed
      ? (hasRows ? failedShortText : failedNoneText)
      : defaultNoneText;
    none.hidden = !searchFailed && (hasRows || results.childElementCount > 0);
  };
  const shown = () => [...palette.querySelectorAll('[data-cmdk-item]')]
    .filter((el) => el.offsetParent !== null);
  const select = (el) => {
    for (const other of palette.querySelectorAll('[data-cmdk-item]')) {
      other.classList.toggle('cmdk-sel', other === el);
      other.setAttribute('aria-selected', String(other === el));
    }
    if (el) el.scrollIntoView({block: 'nearest'});
  };
  const move = (step) => {
    const items = shown();
    if (!items.length) return;
    const at = items.indexOf(palette.querySelector('.cmdk-sel'));
    if (at < 0) return select(items[step > 0 ? 0 : items.length - 1]);
    select(items[(at + step + items.length) % items.length]);
  };
  // The Action and Go-to rows are this page's own entries, so filtering them
  // needs no server. The issue rows are the server's answer and are left alone.
  const actionLabel = (el) => {
    const clone = el.cloneNode(true);
    clone.querySelector('.cmdk-kind')?.remove();
    return clone.textContent.trim().toLowerCase();
  };
  // When the query is a prefix of an action's label (3+ chars, e.g. "new",
  // "new issue", "cop", "copy", "copy agent"), keep that command selected even
  // after server search hits land in #cmdk-results; otherwise search hits still
  // win over Go-to rows.
  const preferredItem = () => {
    const q = field.value.trim().toLowerCase();
    if (q.length >= 3 && actions) {
      const match = [...actions.querySelectorAll('[data-cmdk-action]')]
        .find((el) => el.offsetParent !== null && actionLabel(el).startsWith(q));
      if (match) return match;
    }
    return shown()[0];
  };
  const filterGroup = (group, q) => {
    if (!group) return;
    for (const row of group.querySelectorAll('[data-cmdk-item]')) {
      row.hidden = q !== '' && !row.textContent.toLowerCase().includes(q);
    }
    group.hidden = !group.querySelector('[data-cmdk-item]:not([hidden])');
  };
  const filter = () => {
    const q = field.value.trim().toLowerCase();
    filterGroup(actions, q);
    filterGroup(goTo, q);
    sayNone();
    select(preferredItem());
  };
  const open = () => {
    if (palette.open) return;
    palette.showModal();
    field.focus();
    field.select();
    filter();
  };
  openPalette = open;
  document.addEventListener('keydown', (event) => {
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
      event.preventDefault();
      open();
    }
  });
  // The search half: one GET for the team's issues and docs, debounced, with
  // the previous one aborted so a slow answer cannot overwrite a newer query.
  // The response is plain HTML for #cmdk-results, because /issues loads no
  // Datastar and the palette must not work on five pages out of six.
  const endpoint = field.dataset.cmdkSearch;
  let pending;
  let timer;
  const ask = () => {
    const q = field.value.trim();
    if (!q) {
      searchFailed = false;
      results.innerHTML = '';
      sayNone();
      return;
    }
    const request = new AbortController();
    pending = request;
    fetch(endpoint + '&q=' + encodeURIComponent(q), {signal: request.signal})
      .then((res) => {
        if (!res.ok) throw new Error(String(res.status));
        return res.text();
      })
      .then((html) => {
        if (request.signal.aborted) return;
        // The server answers with the whole #cmdk-results element; keep this
        // page's node and take its children, so the id survives.
        const parsed = new DOMParser().parseFromString(html, 'text/html');
        const fragment = parsed.getElementById('cmdk-results');
        if (!fragment) throw new Error('missing #cmdk-results');
        searchFailed = false;
        results.innerHTML = fragment.innerHTML;
        // The list changed, so where the old selection sat means nothing:
        // take the preferred match (an exact command prefix if typed, else
        // the top search hit).
        select(preferredItem());
        sayNone();
      })
      .catch(() => {
        if (request.signal.aborted) return;
        searchFailed = true;
        results.innerHTML = '';
        select(preferredItem());
        sayNone();
      });
  };
  field.addEventListener('input', () => {
    // Invalidate immediately, including a response already reading its body.
    if (pending) pending.abort();
    searchFailed = false;
    results.innerHTML = '';
    filter();
    clearTimeout(timer);
    timer = setTimeout(ask, 200);
  });
  palette.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !event.isComposing) {
      if (palette.contains(document.activeElement)) document.activeElement.blur();
    } else if (event.key === 'ArrowDown' || (event.key === 'Tab' && !event.shiftKey)) {
      event.preventDefault();
      move(1);
    } else if (event.key === 'ArrowUp' || (event.key === 'Tab' && event.shiftKey)) {
      event.preventDefault();
      move(-1);
    } else if (event.key === 'Enter') {
      const items = shown();
      const target = items.find((el) => el.classList.contains('cmdk-sel')) || items[0];
      if (target) {
        event.preventDefault();
        target.click();
      } else {
        const q = field.value.trim();
        const searchHref = goTo.querySelector('[data-cmdk-search-page]')?.getAttribute('href');
        if (q && searchHref) {
          event.preventDefault();
          window.location.assign(searchHref + '?q=' + encodeURIComponent(q));
        }
      }
    }
  });
  // A click on the backdrop is outside the dialog's own box; an action row
  // runs its command and closes the palette (LLL-1042).
  palette.addEventListener('click', async (event) => {
    if (event.target === palette) {
      palette.close();
      return;
    }
    const actionBtn = event.target.closest?.('[data-cmdk-action]');
    if (!actionBtn) return;
    const action = actionBtn.dataset.cmdkAction;
    if (action === 'new-issue') {
      palette.close();
      openComposerFromPalette();
    } else if (action === 'copy-agent') {
      const source = document.getElementById('cmdk-agent-text') || document.getElementById('agent-text');
      const text = source ? source.textContent : '';
      const copied = text ? await copyTextToClipboard(text, palette) : false;
      palette.close();
      const topbarCopy = document.getElementById('agent-copy');
      if (topbarCopy) flashCopyButton(topbarCopy, copied);
      showShellStatus(copied ? 'Copied agent instructions.' : 'Copy failed.', !copied);
    }
  });
  // Closing the dialog can leave focus on the hidden #cmdk-q input, which
  // would swallow subsequent single-key shortcuts like '/' and g-chords.
  // Guard with palette.open so a queued close event never blurs a reopened palette.
  palette.addEventListener('close', () => {
    if (palette.open) return;
    if (palette.contains(document.activeElement)) document.activeElement.blur();
  });
}

// LLL-1037: phone topbar controls (<= 720px). Search opens the jump palette by
// touch; + opens the board's one-line composer (#new-issue) or the shell's
// fallback one-line composer (#shell-composer) on non-board pages.
const mobileSearch = document.getElementById('mobile-search');
if (mobileSearch) {
  mobileSearch.addEventListener('click', () => {
    closeMobileRail();
    if (openPalette) openPalette();
  });
}

const mobileCompose = document.getElementById('mobile-compose');
const boardComposer = document.getElementById('new-issue');
const shellComposer = document.getElementById('shell-composer');
let setShellComposerOpen = () => {};
if (shellComposer) {
  const titleInput = document.getElementById('shell-composer-title');
  const statusEl = document.getElementById('shell-composer-status');
  const submitBtn = shellComposer.querySelector('button[type="submit"]');
  const closeBtn = shellComposer.querySelector('.shell-composer-close');
  const makeKey = () => crypto.getRandomValues(new Uint32Array(4)).join('-');
  let idempotencyKey = makeKey();
  const setStatus = (text, isError) => {
    if (!statusEl) return;
    statusEl.textContent = text;
    statusEl.classList.toggle('error', !!isError);
    statusEl.setAttribute('role', isError ? 'alert' : 'status');
    statusEl.hidden = !text;
  };
  setShellComposerOpen = (open, returnFocus) => {
    shellComposer.hidden = !open;
    if (mobileCompose && !boardComposer) mobileCompose.setAttribute('aria-expanded', String(open));
    if (open) {
      closeMobileRail();
      setStatus('', false);
      if (!titleInput?.value.trim()) idempotencyKey = makeKey();
      titleInput?.focus();
    } else if (returnFocus && mobileCompose && mobileCompose.offsetParent !== null) {
      mobileCompose.focus();
    }
  };
  closeBtn?.addEventListener('click', () => setShellComposerOpen(false, true));
  shellComposer.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !shellComposer.hidden) {
      event.preventDefault();
      setShellComposerOpen(false, true);
    }
  });
  titleInput?.addEventListener('input', () => {
    idempotencyKey = makeKey();
  });
  shellComposer.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (!titleInput || submitBtn?.getAttribute('aria-busy') === 'true') return;
    const title = titleInput.value.trim();
    if (!title) {
      titleInput.focus();
      return;
    }
    submitBtn?.setAttribute('aria-busy', 'true');
    setStatus('', false);
    try {
      const body = new URLSearchParams(new FormData(shellComposer));
      body.set('title', title);
      body.set('idempotency_key', idempotencyKey);
      const res = await fetch('/create', {method: 'POST', body});
      const text = await res.text();
      if (!res.ok) throw new Error(text.trim() || 'Could not create issue.');
      const parsed = new DOMParser().parseFromString(text, 'text/html');
      const err = parsed.querySelector('.error-summary')?.textContent.trim();
      if (err) throw new Error(err);
      titleInput.value = '';
      idempotencyKey = makeKey();
      setStatus('Issue created.', false);
    } catch (error) {
      setStatus(error.message || 'Could not create issue.', true);
    } finally {
      submitBtn?.removeAttribute('aria-busy');
    }
  });
}

if (mobileCompose && (boardComposer || shellComposer)) {
  const setExpanded = (open) => mobileCompose.setAttribute('aria-expanded', String(open));
  if (boardComposer) {
    mobileCompose.setAttribute('aria-controls', 'new-issue');
    const newTitle = document.getElementById('new-title');
    const setBoardComposerOpen = (open) => {
      boardComposer.classList.toggle('mobile-open', open);
      setExpanded(open);
    };
    const closeBoardComposer = (returnFocus) => {
      setBoardComposerOpen(false);
      if (returnFocus) mobileCompose.focus();
      else if (boardComposer.contains(document.activeElement)) document.activeElement.blur();
    };
    // Promote any focus inside #new-issue to .mobile-open instead of relying on
    // CSS :focus-within, so pressing a control outside a focused draft on a phone
    // never collapses the composer on pointerdown and shifts the click target.
    boardComposer.addEventListener('focusin', () => {
      setBoardComposerOpen(true);
    });
    boardComposer.addEventListener('focusout', (event) => {
      if (window.innerWidth > 720 && !boardComposer.contains(event.relatedTarget) && !newTitle?.value.trim()) {
        setBoardComposerOpen(false);
      }
    });
    mobileCompose.addEventListener('click', () => {
      const opening = !boardComposer.classList.contains('mobile-open');
      if (opening) {
        closeMobileRail();
        setBoardComposerOpen(true);
        newTitle?.focus();
      } else {
        closeBoardComposer(false);
      }
    });
    boardComposer.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && boardComposer.classList.contains('mobile-open')) {
        event.preventDefault();
        closeBoardComposer(true);
      }
    });
  } else if (shellComposer) {
    mobileCompose.addEventListener('click', () => {
      setShellComposerOpen(shellComposer.hidden, false);
    });
  }
}

openComposerFromPalette = () => {
  const expandBtn = document.getElementById('ni-expand');
  if (expandBtn) {
    expandBtn.click();
    return;
  }
  if (shellComposer) {
    setShellComposerOpen(true, false);
  }
};

// LLL-531/532: single-key shortcuts. They never fire while typing, with a
// modifier held (⌘K and browser keys keep theirs), or over an open dialog,
// so a letter meant for a field is never eaten. "Open dialog" covers native
// modal <dialog>s (palette, shortcuts, new issue, bot prompt) and the
// Datastar-shown popover overlays (emoji and label pickers, divs with
// role="dialog"): a chord over any of them would navigate away from an
// unsaved draft. 'g' starts a chord whose
// second key picks a rail row by its data-g, so the destination is always
// the href the rail itself rendered.
const shortcutSheet = document.getElementById('kbd-help');
let chordAt = 0;
document.addEventListener('keydown', (event) => {
  if (event.metaKey || event.ctrlKey || event.altKey) return;
  if (event.target.closest?.('input, textarea, select, [contenteditable]')) return;
  const overlays = document.querySelectorAll('dialog[open], [role="dialog"]');
  if ([...overlays].some((el) => el.checkVisibility())) return;
  if (Date.now() - chordAt < 1000) {
    chordAt = 0;
    const row = document.querySelector(`#rail [data-g="${CSS.escape(event.key)}"]`);
    if (row) {
      event.preventDefault();
      row.click();
    }
    return;
  }
  chordAt = 0;
  if (event.key === 'g') {
    chordAt = Date.now();
  } else if (event.key === '[' && navigationRail && window.innerWidth > 720) {
    event.preventDefault();
    const folded = !navigationRail.classList.contains('rail-folded');
    applyRailFolded(folded);
    writeRailFolded(folded);
  } else if (event.key === '?' && shortcutSheet) {
    event.preventDefault();
    shortcutSheet.showModal();
  } else if (event.key === '/') {
    const search = document.getElementById('board-search-input')
      || document.querySelector('form.search-bar input[name="q"]');
    if (search) {
      event.preventDefault();
      search.focus();
    } else if (openPalette) {
      event.preventDefault();
      openPalette();
    }
  }
});
if (shortcutSheet) {
  shortcutSheet.addEventListener('click', (event) => {
    if (event.target === shortcutSheet) shortcutSheet.close();
  });
}

// LLL-1029: keep Tab and Shift+Tab cycling directly inside modal <dialog>s
// instead of leaving the document for browser chrome at the edges.
const trapDialogTab = (dialog) => {
  if (!dialog) return;
  dialog.addEventListener('keydown', (event) => {
    if (event.key !== 'Tab' || !dialog.open) return;
    const focusable = [...dialog.querySelectorAll(
      'a[href], button:not([disabled]), input:not([disabled]):not([type="hidden"]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])',
    )].filter((el) => el.checkVisibility());
    if (!focusable.length) return;
    const first = focusable[0];
    const last = focusable[focusable.length - 1];
    if (event.shiftKey && (document.activeElement === first || document.activeElement === dialog)) {
      event.preventDefault();
      last.focus();
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault();
      first.focus();
    }
  });
};
trapDialogTab(document.getElementById('ni-dialog'));

// LLL-1029: the one-time bot prompt is a native modal <dialog>. The /bot POST
// patches its body into #bot-result; open it modally as soon as content lands,
// and refuse Escape until Copy or Done has been pressed so the single-use token
// is never discarded accidentally.
const botDialog = document.getElementById('bot-result');
if (botDialog && typeof botDialog.showModal === 'function') {
  trapDialogTab(botDialog);
  let botCopied = false;
  const openBotDialog = () => {
    if (botDialog.childElementCount > 0 && !botDialog.open) {
      botCopied = false;
      botDialog.showModal();
    }
  };
  new MutationObserver(openBotDialog).observe(botDialog, {childList: true});
  openBotDialog();
  botDialog.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !botCopied) {
      event.preventDefault();
    }
  });
  botDialog.addEventListener('cancel', (event) => {
    if (!botCopied) {
      event.preventDefault();
    }
  });
  botDialog.addEventListener('lll-copied', () => {
    botCopied = true;
  });
  botDialog.addEventListener('click', (event) => {
    if (event.target.closest?.('[data-bot-done]')) {
      botCopied = false;
      botDialog.replaceChildren();
      botDialog.close();
    }
  });
  botDialog.addEventListener('close', () => {
    botCopied = false;
    botDialog.replaceChildren();
    document.querySelector('.rail-bot > summary')?.focus();
  });
}

// LLL-719: copy buttons. [data-copy-from] names the element whose text the
// button copies; the board's "Copy agent instructions" is the first. A board
// opened over plain HTTP on a LAN address has no Clipboard API (it is
// secure-context only), so a hidden selection and execCommand stand in.
// Delegate so one-time response patches get the same LAN-safe copy behavior.
document.addEventListener('click', async event => {
  const button = event.target.closest?.('[data-copy-from]');
  if (!button) return;
  const source = document.getElementById(button.dataset.copyFrom);
  if (!source) return;
  const copied = await copyTextToClipboard(source.textContent, button.closest('dialog') ?? document.body);
  button.focus();
  flashCopyButton(button, copied);
});

// LLL-1007 / LLL-1022: one datastar-fetch listener for the live stream
// (body -> streamEvent), stalled-write notices, and in-flight write buttons.
// Datastar sends a dropped request again for about three minutes before it
// gives up, so the first notice comes after 3 seconds of trying. Write buttons
// get aria-busy="true" without disabled so keyboard focus stays put and
// duplicate clicks send nothing while the request runs. Live morphs strip
// browser-only attributes from forms inside #issue-detail (Answer, Claim,
// Release), so active writes are tracked in memory and aria-busy is re-applied
// whenever a morph clears it.
const stillTrying = 'The change has not reached the server yet. Still trying.';
const stalledWrites = new Map(); // element that sent the write -> its timer
const busySubmitters = new WeakMap();
const activeWrites = new Map(); // element that sent the write -> [{button, formId}]
const busyButtonFor = (el) => {
  if (!(el instanceof Element)) return null;
  if (el.matches('button, input[type="submit"]')) return el;
  if (el.matches('form')) {
    const remembered = busySubmitters.get(el);
    if (remembered && el.contains(remembered)) return remembered;
    return el.querySelector('button[type="submit"], button:not([type]), input[type="submit"]');
  }
  return null;
};
const currentBusyButton = (entry) => {
  if (entry.button.isConnected) return entry.button;
  if (!entry.formId) return null;
  const form = document.getElementById(entry.formId);
  const fresh = form ? busyButtonFor(form) : null;
  if (fresh) entry.button = fresh;
  return fresh;
};
const hasActiveWrite = (button) => {
  if (!button) return false;
  const formId = button.form?.getAttribute('id') || '';
  for (const entries of activeWrites.values()) {
    for (const entry of entries) {
      if (entry.abandoned) continue;
      if (entry.button === button) return true;
      if (formId && entry.formId === formId && busyButtonFor(button.form) === button) return true;
    }
  }
  return false;
};
const hasAnyActiveWrite = () => {
  for (const entries of activeWrites.values()) {
    if (entries.some((entry) => !entry.abandoned)) return true;
  }
  return false;
};
const isWriteBusy = (button) => !!button && (button.getAttribute('aria-busy') === 'true' || hasActiveWrite(button));
const syncBusyAttributes = () => {
  for (const entries of activeWrites.values()) {
    for (const entry of entries) {
      if (entry.abandoned) continue;
      const button = currentBusyButton(entry);
      if (button && button.getAttribute('aria-busy') !== 'true') {
        button.setAttribute('aria-busy', 'true');
      }
    }
  }
};
const busyObserver = typeof MutationObserver === 'function'
  ? new MutationObserver(syncBusyAttributes)
  : null;
const updateBusyObserver = () => {
  if (!busyObserver) return;
  busyObserver.disconnect();
  if (hasAnyActiveWrite() && document.body) {
    busyObserver.observe(document.body, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ['aria-busy'],
    });
  }
};
const flashTargetFor = (el) => el.closest?.('form')?.elements.flash_target?.value || 'flash';
const setFlash = (target, text) => {
  const flash = document.getElementById(target);
  if (!flash) return;
  flash.textContent = text;
  flash.hidden = !text;
};
const clearStalledWrite = (el) => {
  clearTimeout(stalledWrites.get(el));
  stalledWrites.delete(el);
  const target = flashTargetFor(el);
  if (!stalledWrites.size && document.getElementById(target)?.textContent === stillTrying) setFlash(target, '');
};
const abandonWrite = (el) => {
  const entries = activeWrites.get(el);
  if (entries?.length) {
    // Keep the abandoned entry queued so the late `finished` event fired when
    // Datastar aborts this stalled promise on the next submit pops it instead
    // of clearing the new write.
    for (const entry of entries) entry.abandoned = true;
    updateBusyObserver();
    for (const entry of entries) {
      const button = currentBusyButton(entry) || entry.button;
      if (button && !hasActiveWrite(button)) button.removeAttribute('aria-busy');
    }
  }
  clearStalledWrite(el);
};
const clearWrite = (el) => {
  const entries = activeWrites.get(el);
  if (entries?.length) {
    const entry = entries.shift();
    if (!entries.length) activeWrites.delete(el);
    updateBusyObserver();
    const button = currentBusyButton(entry) || entry.button;
    if (button && !hasActiveWrite(button)) button.removeAttribute('aria-busy');
  }
  clearStalledWrite(el);
};
document.addEventListener('click', (event) => {
  const target = event.target instanceof Element ? event.target : event.target?.parentElement;
  const button = target?.closest?.('button, input[type="submit"]');
  if (!isWriteBusy(button)) return;
  event.preventDefault();
  event.stopImmediatePropagation();
}, true);
document.addEventListener('submit', (event) => {
  const form = event.target;
  if (!(form instanceof HTMLFormElement)) return;
  const submitter = event.submitter || form.querySelector('button[type="submit"], button:not([type]), input[type="submit"]');
  if (isWriteBusy(submitter)) {
    event.preventDefault();
    event.stopImmediatePropagation();
    return;
  }
  if (submitter) busySubmitters.set(form, submitter);
}, true);
// When Datastar retries a form POST whose required field was cleared,
// checkValidity() fires a non-bubbling `invalid` event and Datastar stops
// retrying without emitting `finished`. Release the busy lock and retry timer.
document.addEventListener('invalid', (event) => {
  const form = event.target?.form || event.target?.closest?.('form');
  if (!form) return;
  for (const el of new Set([...activeWrites.keys(), ...stalledWrites.keys()])) {
    if (el === form || el.closest?.('form') === form) abandonWrite(el);
  }
}, true);
// LLL-1027: remember the focused control inside #issue-properties so a refused
// property edit that replaces the panel restores keyboard focus when focus
// falls to body, without stealing focus if the user already moved elsewhere.
let lastPropertyFocus = null;
const describePropertyControl = (el) => {
  const panel = document.getElementById('issue-properties');
  if (!panel || !(el instanceof Element) || !panel.contains(el)) return null;
  const form = el.closest('form');
  return {
    formId: form?.getAttribute('id') || '',
    name: el.getAttribute('name') || '',
    value: el instanceof HTMLInputElement && el.type === 'checkbox' ? el.value : '',
    type: el.getAttribute('type') || '',
    tag: el.tagName.toLowerCase(),
  };
};
document.addEventListener('focusin', (event) => {
  lastPropertyFocus = describePropertyControl(event.target);
});
document.addEventListener('pointerdown', (event) => {
  const panel = document.getElementById('issue-properties');
  const target = event.target instanceof Element ? event.target : event.target?.parentElement;
  if (!panel || !target || !panel.contains(target) || !target.closest('select, input, button, textarea, a, label')) {
    lastPropertyFocus = null;
  }
}, true);
const restorePropertyFocus = (saved) => {
  if (!saved) return;
  if (document.activeElement && document.activeElement !== document.body) return;
  const panel = document.getElementById('issue-properties');
  if (!panel) return;
  const scope = saved.formId ? panel.querySelector(`#${CSS.escape(saved.formId)}`) : panel;
  if (!scope) return;
  let target = null;
  if (saved.name) {
    target = scope.querySelector(`[name="${CSS.escape(saved.name)}"]`);
  } else if (saved.tag === 'input' && saved.type === 'checkbox' && saved.value) {
    target = scope.querySelector(`input[type="checkbox"][value="${CSS.escape(saved.value)}"]`);
  } else if (saved.tag === 'button') {
    target = scope.querySelector(saved.type ? `button[type="${CSS.escape(saved.type)}"]` : 'button');
  }
  if (target && typeof target.focus === 'function') target.focus();
};
document.addEventListener('datastar-fetch', ({detail: {type, el, argsRaw}}) => {
  if (el === document.body) {
    streamEvent(type);
    if (type === 'datastar-patch-elements' && hasAnyActiveWrite()) {
      syncBusyAttributes();
    }
    return;
  }
  if (type === 'datastar-patch-elements' && argsRaw?.selector === '#issue-properties') {
    const saved = describePropertyControl(document.activeElement) || lastPropertyFocus;
    if (saved) queueMicrotask(() => restorePropertyFocus(saved));
  }
  if (type === 'started') {
    const button = busyButtonFor(el);
    if (button) {
      const form = button.form || (el instanceof HTMLFormElement ? el : null);
      if (!form || form.noValidate || form.checkValidity()) {
        const entries = activeWrites.get(el) || [];
        entries.push({button, formId: form?.getAttribute('id') || '', abandoned: false});
        activeWrites.set(el, entries);
        button.setAttribute('aria-busy', 'true');
        updateBusyObserver();
      }
    }
  }
  // The create dialog shows its errors inside itself, above the page's shade.
  const target = flashTargetFor(el);
  if (type === 'retrying') {
    if (!stalledWrites.has(el)) stalledWrites.set(el, setTimeout(setFlash, 3000, target, stillTrying));
  } else if (type === 'error' || type === 'retries-failed') {
    setFlash(target, 'The change did not reach the server. Try again.');
  } else if (type === 'finished') {
    clearWrite(el);
  }
});
