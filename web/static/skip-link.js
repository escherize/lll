// LLL-1025: focus #main-content only when the skip link is activated.
// Static tabindex="-1" on .main makes ordinary content clicks focus .main,
// which stops Chromium's PageDown/Space/Arrow keys from scrolling inner
// scroll containers (.issue-wrap, .itbl-scroll, .pj-body, .search-body,
// .set-scroll, .perm-scroll).
const skipLink = document.querySelector('.skip-link[href="#main-content"]');
const mainContent = document.getElementById('main-content');
if (skipLink && mainContent) {
  const findScroller = () => {
    for (const el of mainContent.querySelectorAll('div, section, main, ul, ol')) {
      if (el.clientHeight > 0 && el.scrollHeight > el.clientHeight && /(auto|scroll)/.test(getComputedStyle(el).overflowY)) {
        return el;
      }
    }
    return null;
  };

  skipLink.addEventListener('click', (event) => {
    event.preventDefault();
    mainContent.setAttribute('tabindex', '-1');
    mainContent.focus({preventScroll: true});
  });

  mainContent.addEventListener('pointerdown', () => {
    mainContent.removeAttribute('tabindex');
  });

  mainContent.addEventListener('blur', () => {
    mainContent.removeAttribute('tabindex');
  });

  mainContent.addEventListener('keydown', (event) => {
    if (event.target !== mainContent || event.metaKey || event.ctrlKey || event.altKey) return;
    const scroller = findScroller();
    if (!scroller) return;
    const page = Math.max(40, scroller.clientHeight - 40);
    let top = null;
    if (event.key === 'PageDown' || (event.key === ' ' && !event.shiftKey)) {
      top = scroller.scrollTop + page;
    } else if (event.key === 'PageUp' || (event.key === ' ' && event.shiftKey)) {
      top = scroller.scrollTop - page;
    } else if (event.key === 'ArrowDown') {
      top = scroller.scrollTop + 40;
    } else if (event.key === 'ArrowUp') {
      top = scroller.scrollTop - 40;
    } else if (event.key === 'Home') {
      top = 0;
    } else if (event.key === 'End') {
      top = scroller.scrollHeight;
    }
    if (top !== null) {
      event.preventDefault();
      scroller.scrollTo({top});
    }
  });
}
