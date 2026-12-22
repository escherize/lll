// Shared shell behavior also runs on pages without Datastar or an SSE stream.
const navigationToggle = document.getElementById('nav-toggle');
const navigationRail = document.getElementById('rail');
if (navigationToggle && navigationRail) {
  const setOpen = (open) => {
    navigationToggle.setAttribute('aria-expanded', String(open));
    navigationRail.classList.toggle('mobile-open', open);
  };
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
const palette = document.getElementById('cmdk');
if (palette && typeof palette.showModal === 'function') {
  const field = document.getElementById('cmdk-q');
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
    if (el && el.id) {
      field.setAttribute('aria-activedescendant', el.id);
      el.scrollIntoView({block: 'nearest'});
    } else {
      field.removeAttribute('aria-activedescendant');
    }
  };
  const move = (step) => {
    const items = shown();
    if (!items.length) return;
    const at = items.indexOf(palette.querySelector('.cmdk-sel'));
    if (at < 0) return select(items[step > 0 ? 0 : items.length - 1]);
    select(items[(at + step + items.length) % items.length]);
  };
  // The Go-to rows are this page's own destinations, so filtering them needs
  // no server. The issue rows are the server's answer and are left alone.
  const filter = () => {
    const q = field.value.trim().toLowerCase();
    for (const row of goTo.querySelectorAll('[data-cmdk-item]')) {
      row.hidden = q !== '' && !row.textContent.toLowerCase().includes(q);
    }
    goTo.hidden = !goTo.querySelector('[data-cmdk-item]:not([hidden])');
    sayNone();
    select(shown()[0]);
  };
  const open = () => {
    if (palette.open) return;
    palette.showModal();
    field.setAttribute('aria-expanded', 'true');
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
        // take the top of the new one. Enter has to follow the best match,
        // not whichever destination happened to be selected while the
        // answer was still in flight.
        select(shown()[0]);
        sayNone();
      })
      .catch(() => {
        if (request.signal.aborted) return;
        searchFailed = true;
        results.innerHTML = '';
        select(shown()[0]);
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
      field.setAttribute('aria-expanded', 'false');
      field.removeAttribute('aria-activedescendant');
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
  // A click on the backdrop is outside the dialog's own box.
  palette.addEventListener('click', (event) => {
    if (event.target === palette) palette.close();
  });
  // Closing the dialog can leave focus on the hidden #cmdk-q input, which
  // would swallow subsequent single-key shortcuts like '/' and g-chords.
  // Guard with palette.open so a queued close event never blurs a reopened palette.
  palette.addEventListener('close', () => {
    if (palette.open) return;
    field.setAttribute('aria-expanded', 'false');
    field.removeAttribute('aria-activedescendant');
    if (palette.contains(document.activeElement)) document.activeElement.blur();
  });
}

// LLL-531/532: single-key shortcuts. They never fire while typing, with a
// modifier held (⌘K and browser keys keep theirs), or over an open dialog,
// so a letter meant for a field is never eaten. "Open dialog" includes the
// Datastar-shown overlays (new issue, emoji and label pickers): they are
// divs with role="dialog", and a chord over them would navigate away from
// an unsaved draft. 'g' starts a chord whose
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

// LLL-719: copy buttons. [data-copy-from] names the element whose text the
// button copies; the board's "Copy agent instructions" is the first. A board
// opened over plain HTTP on a LAN address has no Clipboard API (it is
// secure-context only), so a hidden selection and execCommand stand in.
// Delegate so one-time response patches get the same LAN-safe copy behavior.
const copyStates = new WeakMap();
document.addEventListener('click', async event => {
  const button = event.target.closest?.('[data-copy-from]');
  if (!button) return;
  const state = copyStates.get(button) || {label: button.textContent, restore: 0};
  copyStates.set(button, state);
  const source = document.getElementById(button.dataset.copyFrom);
  if (!source) return;
  const text = source.textContent;
  let copied = false;
  try {
    await navigator.clipboard.writeText(text);
    copied = true;
  } catch (_) {
    const area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.opacity = '0';
    document.body.append(area);
    area.select();
    try { copied = document.execCommand('copy'); } catch (_) { copied = false; }
    area.remove();
    button.focus();
  }
  button.textContent = copied ? 'Copied' : 'Copy failed';
  clearTimeout(state.restore);
  state.restore = setTimeout(() => { button.textContent = state.label; }, 1600);
});

// LLL-1007: say when a write does not reach the server. Datastar sends a
// dropped request again for about three minutes before it gives up, so the
// first message comes after 3 seconds of trying. Refusals from the board
// itself arrive as flash patches, not here. The live stream belongs to the
// body and is not a write: its events go to the status strip.
const stillTrying = 'The change has not reached the server yet. Still trying.';
const stalledWrites = new Map(); // element that sent the write -> its timer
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
  if (el === document.body) return streamEvent(type);
  if (type === 'datastar-patch-elements' && argsRaw?.selector === '#issue-properties') {
    const saved = describePropertyControl(document.activeElement) || lastPropertyFocus;
    if (saved) queueMicrotask(() => restorePropertyFocus(saved));
  }
  // The create dialog shows its errors inside itself, above the page's shade.
  const target = el.closest('form')?.elements.flash_target?.value || 'flash';
  const say = (text) => {
    const flash = document.getElementById(target);
    if (!flash) return;
    flash.textContent = text;
    flash.hidden = !text;
  };
  if (type === 'retrying') {
    if (!stalledWrites.has(el)) stalledWrites.set(el, setTimeout(say, 3000, stillTrying));
  } else if (type === 'error' || type === 'retries-failed') {
    say('The change did not reach the server. Try again.');
  } else if (type === 'finished') {
    clearTimeout(stalledWrites.get(el));
    stalledWrites.delete(el);
    if (!stalledWrites.size && document.getElementById(target)?.textContent === stillTrying) say('');
  }
});
