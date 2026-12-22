---
name: lll
description: Dark instrument-panel issue board — Linear's grammar with lll's own orange.
colors:
  ink-ground: "#0e0f11"
  rail-ground: "#111316"
  panel: "#141619"
  raised: "#191c20"
  hover: "#1d2126"
  hairline: "rgba(255, 255, 255, 0.07)"
  hairline-strong: "rgba(255, 255, 255, 0.12)"
  text-primary: "#e8eaed"
  text-secondary: "#9299a2"
  text-tertiary: "#828994"
  ember-orange: "#f0883e"
  ember-orange-hover: "#f79b57"
  ember-orange-deep: "#c96a25"
  ember-ink: "#1a0f06"
  ember-glow: "rgba(240, 136, 62, 0.16)"
  error-text: "#f0827b"
  error-border: "rgba(229, 83, 75, 0.4)"
  error-wash: "rgba(229, 83, 75, 0.12)"
  state-backlog: "#828994"
  state-todo: "#9299a2"
  state-in-progress: "#e0b13e"
  state-in-review: "#8d7ce6"
  state-done: "#4cb782"
  state-cancelled: "#828994"
  avatar-sky: "#7cc0e8"
  avatar-sand: "#d8b06a"
  avatar-violet: "#9d8fe0"
  avatar-moss: "#82c99a"
  avatar-ink: "#0a1620"
  scrim: "rgba(6, 7, 8, 0.62)"
  landing-door-text: "#f3e3d3"
  landing-ink-voice: "#3b2a18"
  landing-ink-wash: "rgba(26, 15, 6, 0.1)"
  landing-ink-wash-hover: "rgba(26, 15, 6, 0.18)"
  landing-ink-hairline: "rgba(26, 15, 6, 0.22)"
  landing-scrollbar: "#2a2e34"
typography:
  title:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "19px"
    fontWeight: 600
    lineHeight: 1.3
    letterSpacing: "-0.012em"
    fontFeature: "cv05"
  body:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.45
    fontFeature: "cv05"
  label:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "11px"
    fontWeight: 600
    letterSpacing: "0.02em"
    fontFeature: "cv05"
  micro:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "11.5px"
    fontWeight: 500
    fontFeature: "cv05"
  code:
    fontFamily: "ui-monospace, SFMono-Regular, Menlo, monospace"
    fontSize: "12px"
  emoji:
    fontSize: "14px"
  dialog-glyph:
    fontSize: "16px"
  scale:
    avatar-initials: "8.5px"
    mark-letter: "10px"
    chip: "10.5px"
    props-heading: "11px"
    card-key: "11.5px"
    prop-key: "12px"
    select-flash: "12.5px"
    base: "13px"
    title: "19px"
  docs-title:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "2.25rem"
    fontWeight: 600
    lineHeight: 1.15
    letterSpacing: "-0.025em"
    fontFeature: "cv05"
  docs-title-mobile:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "1.875rem"
    fontWeight: 600
    lineHeight: 1.15
    fontFeature: "cv05"
  docs-section:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "1.5rem"
    fontWeight: 600
    lineHeight: 1.3
    fontFeature: "cv05"
  docs-body:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "1.0625rem"
    fontWeight: 400
    lineHeight: 1.75
    fontFeature: "cv05"
  landing-display:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "clamp(44px, 6.5vw, 84px)"
    fontWeight: 800
    lineHeight: 0.98
    letterSpacing: "-0.038em"
    fontFeature: "cv05"
  landing-door-command:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "clamp(34px, 4.2vw, 54px)"
    fontWeight: 800
    lineHeight: 1
    letterSpacing: "-0.035em"
    fontFeature: "cv05"
  landing-headline:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "clamp(32px, 4.4vw, 52px)"
    fontWeight: 800
    lineHeight: 1.04
    letterSpacing: "-0.032em"
    fontFeature: "cv05"
  landing-intro:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "17.5px"
    fontWeight: 400
    lineHeight: 1.6
    fontFeature: "cv05"
  landing-body:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "16px"
    fontWeight: 400
    lineHeight: 1.6
    fontFeature: "cv05"
  landing-lede:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "clamp(17px, 1.6vw, 20px)"
    fontWeight: 400
    lineHeight: 1.5
    fontFeature: "cv05"
  landing-chip:
    fontFamily: "Inter Variable, system-ui, sans-serif"
    fontSize: "15px"
    fontWeight: 600
    fontFeature: "cv05"
rounded:
  indicator: "1px"
  focus: "4px"
  mark: "5px"
  base: "6px"
  lg: "8px"
  pill: "999px"
  landing-panel: "10px"
  landing-frame: "12px"
spacing:
  hairline: "2px"
  xs: "5px"
  sm: "8px"
  md: "12px"
  lg: "16px"
  xl: "28px"
components:
  button:
    backgroundColor: "{colors.raised}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.base}"
    padding: "5px 10px"
  button-hover:
    backgroundColor: "{colors.hover}"
  button-primary:
    backgroundColor: "{colors.ember-orange}"
    textColor: "{colors.ember-ink}"
    rounded: "{rounded.base}"
    padding: "5px 10px"
  button-primary-hover:
    backgroundColor: "{colors.ember-orange-hover}"
  card:
    backgroundColor: "{colors.raised}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.base}"
    padding: "6px 8px"
  card-hover:
    backgroundColor: "{colors.hover}"
  input:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.base}"
    padding: "5px 8px"
  chip:
    textColor: "{colors.text-secondary}"
    rounded: "{rounded.pill}"
    padding: "0 7px 0 5px"
  flash:
    backgroundColor: "{colors.error-wash}"
    textColor: "{colors.error-text}"
    rounded: "{rounded.base}"
    padding: "6px 10px"
  landing-door-online:
    backgroundColor: "{colors.ember-ink}"
    textColor: "{colors.landing-door-text}"
    rounded: "{rounded.landing-panel}"
    padding: "22px 26px"
  landing-door-pre:
    backgroundColor: "{colors.ember-ink}"
    textColor: "{colors.landing-door-text}"
    rounded: "{rounded.lg}"
    padding: "13px 16px"
  landing-harness-chip:
    backgroundColor: "{colors.ember-ink}"
    textColor: "{colors.landing-door-text}"
    rounded: "{rounded.pill}"
    padding: "8px 15px 8px 12px"
  landing-version-tag:
    backgroundColor: "{colors.landing-ink-wash}"
    textColor: "{colors.ember-ink}"
    rounded: "{rounded.base}"
    padding: "6px 8px"
  landing-version-tag-hover:
    backgroundColor: "{colors.landing-ink-wash-hover}"
  landing-panel:
    backgroundColor: "{colors.panel}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.landing-panel}"
  landing-download:
    backgroundColor: "{colors.raised}"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.base}"
    padding: "8px 11px"
  landing-download-hover:
    backgroundColor: "{colors.hover}"
---

# Design System: lll

## Overview

**Creative North Star: "The Instrument Panel"**

lll uses a dark, dense board layout with compact controls and visible issue
states. Its Linear-inspired layout uses a near-black background, thin
translucent white borders, one variable typeface at 13px, muted gray text and
semantic state colors carried by small drawn icons. Controls and navigation
use subdued colors to keep issue content prominent.

The single accent, ember orange (#f0883e), marks primary buttons, focus rings,
selection, the workspace mark and urgent priority. Errors use a muted red
flash strip patched over SSE. Other content uses three grays and six semantic
state hues. Five closely spaced dark surfaces provide depth, with a small
shadow under cards. The landing page and documentation reading surface have
the scoped exceptions described below.

Orange #f0883e is the canonical accent, matching PRODUCT.md and the shipped
tokens and icons.

**Key Characteristics:**
- Dark-only; near-black tonal surfaces, no light theme.
- Compact density: 13px base type, 5-8px internal padding, 18px avatars.
- One accent (ember orange), reserved for interactivity + urgent priority.
- One error voice (muted red flash strip), server-patched, self-clearing.
- Semantic state colors expressed through drawn 14px SVG circle icons.
- Tabular numerals everywhere counts and keys appear.
- Server-rendered HTML morphed live over SSE; stable element ids are a design constraint.

## Colors

A near-black tonal ladder, three gray text roles, one orange accent,
one muted error red, and six semantic state hues.

### Primary
- **Ember Orange** (`--accent`, #f0883e): the only accent. Interactive
  affordances — primary buttons, input focus borders, `:focus-visible`
  outlines, the workspace mark gradient — plus one data meaning: the urgent
  priority icon's filled square. Hover shifts to **Ember Orange Hover**
  (#f79b57). The workspace mark's gradient deepens to **Ember Orange Deep**
  (#c96a25) at its dark end. Text on orange is **Ember Ink** (#1a0f06), a
  near-black warm brown, never white. **Ember Glow** (rgba(240,136,62,0.16))
  is the soft form: focus halo (`box-shadow: 0 0 0 3px`) and `::selection`
  background.

### Secondary
Semantic state colors (`--st-*`), used only via the drawn state icons and their
`currentColor`:
- **State In-Progress** (#e0b13e): muted yellow; half-filled circle.
- **State In-Review** (#8d7ce6): violet; three-quarter-filled circle.
- **State Done** (#4cb782): green; filled circle with dark check.
- **State Backlog / Todo / Cancelled** (#828994 / #9299a2 / #828994): gray;
  the resting and terminal states stay in the neutral register.

The error voice lives beside them, confined to the flash strip:
- **Error Text** (#f0827b) on **Error Wash** (rgba(229,83,75,0.12)) inside an
  **Error Border** (rgba(229,83,75,0.4)) hairline — the system's only red,
  and its only use of a tinted background.

### Tertiary
Per-member avatar hues, assigned server-side by name hash (classes `av-0`
through `av-3`) so a member's color is stable across sessions and surfaces:
- **Avatar Sky** (#7cc0e8), **Avatar Sand** (#d8b06a), **Avatar Violet**
  (#9d8fe0), **Avatar Moss** (#82c99a). All carry **Avatar Ink** (#0a1620)
  initials — dark, never white.

### Neutral
- **Ink Ground** (`--bg`, #0e0f11): page background and the ink inside filled
  state icons (done check and cancelled X). The urgent priority mark uses
  **Ember Ink** (`--accent-ink`), which adapts to the team accent for contrast.
- **Rail Ground** (`--bg-rail`, #111316) and **Panel** (`--bg-panel`,
  #141619): first tonal steps — left rail, board columns, inputs.
- **Raised** (`--bg-raised`, #191c20): cards, buttons, active rail item.
- **Hover** (`--bg-hover`, #1d2126): hover state for cards, buttons, rail links.
- **Hairline** (`--border`, rgba(255,255,255,0.07)) and **Hairline Strong**
  (rgba(255,255,255,0.12)): all borders are translucent white, never opaque
  gray. Hairline for structure (rail edge, topbar, columns, cards, chips);
  Strong for interactive edges (buttons, inputs, card hover) and scrollbar
  thumbs.
- **Text Primary / Secondary / Tertiary** (#e8eaed / #9299a2 / #828994):
  titles and body; secondary chrome (rail links, crumbs, descriptions,
  prop values); metadata (issue keys, placeholders, counts, prop labels).

### Named Rules
**The Ember Budget Rule.** Orange means "you can act here" or "urgent" —
nothing else. Never use it for decoration, emphasis, headings, or non-urgent
data.

**The One Error Voice Rule.** Display failures through the flash strip's
muted red trio (#f0827b on rgba(229,83,75,0.12), rgba(229,83,75,0.4) border).
No other red, no red text inline, no red icons.

**The Icon-Carries-Color Rule.** Apply state color through the
14px state icon (`color: var(--st-*)` + `currentColor`). Text next to the icon
stays gray; no colored text, no colored column headers, no tinted card
backgrounds.

**The White-Alpha Border Rule.** Borders are translucent white (0.07 structural,
0.12 interactive), so they read correctly over every tonal surface. No opaque
border grays. The one exception is the error flash, whose border is the red at
0.4 alpha — still translucent, never opaque.

## Typography

**Body Font:** Inter Variable (self-hosted woff2, weights 100-900), falling
back to system-ui, sans-serif. There is no second face.

**Letter form:** Inter's `cv05` applies everywhere Inter does: the board, the
landing page and the documentation. It gives the lowercase l a tail, so "lll"
never reads as "III". In the product, one `font-feature-settings: "cv05"` rule
on `html, body` in `theme.css` sets it, and text set in Inter inherits it; do not
repeat it on a component. The sign-in pages use the system font because they
load no assets before sign-in, so the feature does not apply there.

**Character:** One quiet variable face at small sizes, differentiated by weight
(400-800), tight negative tracking on headings, and tabular numerals for
anything countable. Antialiased, line-height 1.45 base.

### Hierarchy
- **Title** (600, 19px, 1.3, -0.012em): the issue page `h1`, the largest type
  in the board and issue controls. The landing page and
  [documentation reading surface](#documentation-reading-surface) have separate
  typography roles.
- **Body** (400, 13px, 1.45): base size for board columns, cards,
  comments, rail. Column headers and section headings are the same 13px at
  weight 600 (letter-spacing -0.005em); hierarchy comes from weight, not size.
- **Label** (600, 11px, +0.02em, UPPERCASE): sidebar section headers
  ("Properties"). Uppercase in board and issue controls is limited to these labels.
- **Micro** (500-800, 8.5-12.5px): the enumerated small steps — avatar
  initials (8.5px, 700), workspace mark letter (10px, 800), chips (10.5px),
  card key rows (11.5px, tabular-nums), comment meta and prop keys (12px),
  prop selects and the flash strip (12.5px).
- **Max measure:** descriptions 68ch, comments 65ch.

### Named Rules
**The Weight-Not-Size Rule.** In board and issue controls, hierarchy between
10.5px and 19px is expressed by weight and color voice (text/text-2/text-3),
rarely by size. Keep large display type out of these controls.

**The Tabular Numerals Rule.** Issue keys, counts, and any aligned numbers set
`font-variant-numeric: tabular-nums`.

## Layout

Full-viewport app frame: fixed 220px left rail (`--bg-rail`, hairline right
border) beside a fluid main column with a 46px topbar (hairline bottom border,
16px horizontal padding). No page scroll; each region scrolls itself
(`height: 100vh; overflow: hidden` on `.app`).

**Board:** a flex row of six equal-width state columns (`flex: 1 1 0`,
min-width 170px), 12px gaps, 14-16px page padding, columns top-aligned and
independently scrollable. Cards stack with 5px gaps inside 6px column padding.

**Issue page:** a two-column grid — fluid main column (issue text max-width
760px, 28px top padding at the reading gutter) plus a fixed 280px properties panel with a hairline
left border running the full height. Comments thread and composer sit under
the main column at max-width 680px, separated by a hairline top border.

**Two gutters (LLL-1046):** the content of every page in the app frame starts
at one of two left edges. Pages of rows or columns (the board, issues,
projects, docs index, search, errors) use `--gutter-list`, 16px. Pages you read (an issue, a doc,
settings, permissions) use `--gutter-read`, 40px. Below 720px they are 12px and
16px. The topbar and the notices under it use the list gutter on every page. A
row's text sits on the gutter and its hover wash reaches past it. A new page
uses one of these tokens for its left edge, never a number. The standalone
pages (sign in, `/join`, Your login) are outside this rule: they have no rail,
centre one narrow column, and share one shell with its own styles, because
sign in is served before the board will serve `theme.css`.

**Create dialog:** a fixed overlay over the whole frame (z-index 60). It and
the toast are the two surfaces that float. Everything else displaces content.

**Flash strip:** sits between topbar and content (`margin: 10px 16px 0`),
patched over SSE by server actions and hidden when clear; it displaces
content rather than overlaying it.

**Spacing rhythm:** small steps, tightly packed — 2/5/6/8px inside components,
10/12/14/16px between regions, 24-28px only for page-level breathing room on
the issue page.

**Responsive (single breakpoint, 720px):** a compact Navigation disclosure
replaces the permanent rail. It opens the same links in a scrollable region;
Escape closes it and returns focus to its button. Pages use device-width
viewport metadata. The topbar
wraps and the create form goes full-width; board columns become fixed 240px
and scroll horizontally; the issue grid stacks to one column with the
properties panel moving between title and comments (hairline top+bottom
borders instead of a left border).

### Named Rules
**The Stable Id Rule.** `#board`, `#issue-detail`, and `#comments` are SSE
morph boundaries; cards are `#issue-{id}`, columns `#col-{state}`, comments
`#comment-{id}`. New surfaces must keep ids stable and semantic — Datastar
morphs by id, and agents are first-class consumers of the markup.

**ARIA values are strings.** For Datastar bindings to enumerated ARIA
attributes (`aria-pressed`, `aria-expanded`, `aria-checked`, `aria-selected`),
return the string value explicitly, for example
`data-attr:aria-pressed="$fav ? 'true' : 'false'"`. A bare boolean signal
produces a presence attribute (`aria-pressed=""`), which does not communicate
the control's state. Boolean presence bindings remain appropriate for HTML
attributes such as `disabled` and `hidden`.

## Elevation & Depth

Depth is tonal, not shadowed. Five closely-spaced dark surfaces do the work:
ground (#0e0f11) → rail (#111316) → panel (#141619) → raised (#191c20) →
hover (#1d2126), each step subtly lighter, always paired with white-alpha
hairlines. Hover means "step one surface lighter," not "lift."

### Shadow Vocabulary
- **Card whisper** (`--shadow-card: 0 1px 2px rgba(0, 0, 0, 0.25)`): the only
  resting shadow, barely perceptible. Cards and their popovers use
  `box-shadow: var(--shadow-card)`; keep this approved black-alpha value in
  the token declaration rather than repeating color literals on components.
- **Focus glow** (`box-shadow: 0 0 0 3px var(--accent-dim)`): input focus,
  paired with an orange border; a ring, not a shadow.

### Named Rules
**The Tonal Ladder Rule.** New surfaces pick a rung on the existing ladder;
never invent a new dark gray, and never use large soft drop shadows.

## Shapes

Small consistent radii: 6px (`--radius`) on cards, buttons, inputs, selects,
rail links, and the flash strip; 8px (`--radius-lg`) on board columns only;
5px on the workspace mark and scrollbar thumbs; 4px on the `:focus-visible`
outline's rounding; full pill (999px) on label chips; circles for avatars and
state icons. Everything is a hairline-bordered rounded rectangle — no sharp
corners, no large radii, no clipping tricks.

Iconography is part of the form language: all icons are hand-drawn inline SVGs
defined once in a `<defs>` sprite (icons.html) and referenced via `<use>`.
State icons are a 14px circle grammar — dashed stroke (backlog), empty stroke
(todo), half fill (in-progress), three-quarter fill (in-review), filled+check
(done), filled+X (cancelled). Priority is a three-bar chart at three fill
levels (opacity 0.25 for unfilled bars), a dashed triple-dash for none, and an
orange filled square with an exclamation mark for urgent. Strokes run
1.3-1.7px with round caps.

### Named Rules
**The Drawn Icon Rule.** Icons are drawn inline SVG in the shared sprite —
never icon fonts, emoji, or third-party icon packages. New icons match the
14px grid, ~1.5px round-capped strokes, and `currentColor`.

## Code and Diagrams

Code belongs to the prose surface, not a separate editor theme. Inline code
uses the system monospace stack at 12px, a raised background, a hairline border,
and 4px rounding. Fenced blocks use the same raised surface with the standard
6px radius, 8px/10px padding, and horizontal scrolling; their inner code adds
no second background or border.

Syntax highlighting is monochrome. Chroma emits classes on the server; the
`.md .chroma` rules in `web/static/theme.css` assign the existing three text
voices. Ordinary code uses `--text-2`; comments use italic `--text-3`;
keywords use `--text` at weight 600. Names, strings, and numbers use `--text`;
operators and punctuation recede to `--text-3`. Do not add a language-specific
rainbow palette. Unknown fences remain plain code, and language guessing is
disabled. Code content remains escaped rather than interpreted as HTML.

Mermaid diagrams are another reading surface. Use Mermaid's base theme with
the existing neutral tokens: raised/hover/panel fills, `--border-strong` edges,
`--text` labels, and `--text-3` connecting lines. Labels inherit the page font
at 13px. Keep the token mapping in `web/static/mermaid-init.js`; do not maintain
an unrelated diagram palette. The rendered diagram replaces its code-block
frame, and its SVG fits the available width with automatic height.

The vendored Mermaid renderer loads only when a Mermaid fence is present;
strict security mode stays enabled. Issue/comment updates can introduce new
fences, so rendering also handles DOM changes without rerendering existing
diagrams. These are implementation constraints of the documented treatment,
not a reason to add a persistent stream or a new visual language to prose.

## Components

### Buttons
- **Shape:** gently rounded (6px), 5px 10px padding, inline-flex with 6px icon gap.
- **Default:** raised surface (#191c20) with a strong hairline border, primary
  text, weight 500; hover steps to the hover surface (#1d2126).
- **Primary:** ember orange fill, borderless, ember-ink text at weight 600;
  hover lightens to #f79b57. Reserved for the main action per view ("New
  issue", "Comment"), usually with a small drawn glyph (e.g. a stroked plus).
- **Focus:** the global 2px orange `:focus-visible` outline, offset 1px, with
  4px rounding.

### Cards / Containers
- **Board card:** raised surface, hairline border, 6px radius, 6px 8px padding,
  card-whisper shadow. Three-row anatomy: micro key row (key left, priority
  icon right, tabular-nums, text-3), 500-weight title clamped to two lines,
  then chips left / 18px avatar right. Hover: strong border + hover surface;
  the whole card is a link.
- **Column:** panel surface, hairline border, 8px radius, 6px padding; header
  is 13px/600 with state icon and a text-3 count.

### Chips (labels)
- **Style:** pill (999px), hairline border, transparent background, 10.5px
  text-2 text, with a 7px color dot fed by the label's stored color (falls
  back to text-3). Read-only metadata — chips are not buttons.

### Inputs / Fields
- **Style:** panel background, strong hairline border, 6px radius, 5px 8px
  padding, inherited 13px type; placeholders in text-3.
- **Focus:** orange border + 3px ember-glow ring (`outline: none`).
- **Selects and textareas** share the treatment; the comment textarea is
  min-height 64px, vertically resizable.

### Dialog (create issue)
- **Surface:** the panel rung (#141619) with a strong hairline and the 6px
  radius — `--radius-lg` stays the board columns' alone. Max-width 600px,
  8vh from the top, 84vh tall at most and scrolling inside itself.
- **Depth:** tonal, not shadowed. Separation comes from a plain dim
  (`rgba(6, 7, 8, 0.62)`) over the board, never a drop shadow. The board stays
  legible behind it, which is the reason it is a dialog and not a page.
- **Anatomy:** 13px/600 heading row with a text-3 close glyph, then the title
  input, the description textarea (min-height 108px, resizable), one wrapping
  row of 12.5px property selects, one wrapping row of label chips, and a
  footer with a hairline top border carrying a text-3 hint and the actions.
- **Labels are the one control that needs telling,** because the four selects
  say their own name and a chip does not; it gets a 12px text-3 key in the
  properties-panel register. A checked chip spends the accent (orange border,
  ember-dim wash) — chips are read-only metadata everywhere else, but here the
  chip *is* the affordance, so it is inside the Ember Budget.
- **Behavior:** Escape and a scrim click close it, `c` opens it from the board.
  Nothing in it closes on its own: the SERVER patches the open signal, and
  only on success, so a rejected create keeps everything typed.

### Flash (error strip)
- **The system's error voice.** A quiet red strip under the topbar
  (`margin: 10px 16px 0`, 6px 10px padding, 6px radius): 0.4-alpha red border
  (rgba(229,83,75,0.4)), 0.12-alpha red wash background (rgba(229,83,75,0.12)),
  muted red text (#f0827b) at 12.5px.
- **Behavior:** patched over SSE by server actions when a board action fails;
  hidden entirely when there is nothing to say. No icons, no dismiss button,
  no animation — it appears, states the failure, and clears. A failure is
  never a toast: it stays until the next action answers it.

### Toast (confirmation)
- **The system's success voice** (LLL-1043). A successful write on the board or
  the issue page shows one short line that names the issue and the change
  (`LLL-12: moved to Done`). A new issue's toast says `Filed KEY-N` and links
  to the issue. Settings keeps its green `.flash-ok` strip.
- **Placement:** fixed, over the page, 16px from the bottom left corner of the
  main area and at most 360px wide. On a phone it leaves the right 108px free.
  Submit buttons sit on the right, and a toast must never cover the button
  that caused it. A click on its text reaches the page underneath. While the
  create dialog is open the toast sits in the dialog's header row, between the
  heading and Close, so its link still works. It must never overlay the
  backdrop, where a click closes the draft. It never displaces content.
- **Anatomy:** bg-raised, strong hairline, a 2px left edge in the done green,
  the card-whisper shadow, 12.5px text, and a 14px close glyph in text-3.
- **One at a time.** A new toast replaces the last. There is no stack.
- **Duration:** 6 seconds. The pointer on its link or close button, or
  keyboard focus in it, holds it. The close button dismisses it.
- **Motion:** a 150ms rise of 6px on entry and a 180ms fade at the end. With
  `prefers-reduced-motion: reduce` it appears and disappears without movement
  or fade, after the same 6 seconds.
- **Accessibility:** `#toasts` is a `role="status"` live region that is on the
  page before the first toast, so a screen reader announces each one politely.
  A toast never takes focus. Showing one, or dismissing one with a pointer,
  never moves focus or changes a draft.

### Navigation

Navigation rows have no section counts: totals belong to the current page
and its filters. Favorites keep live titles and state icons on the board and
issue pages through their own `#rail-favorites` fragment; the surrounding rail
stays outside page morphs. Static pages update their snapshot on reload.
- **Rail:** 220px, rail surface, 14px 10px padding. Workspace row: 18px
  orange-gradient rounded mark (5px radius, #f0883e → #c96a25 at 135deg) with
  an ember-ink 10px/800 letter, 600-weight name. Links: 13px/500 text-2 with
  a 14px drawn icon, 6px radius; hover = hover surface + primary text; active
  = raised surface + primary text.
- **Breadcrumbs:** 500-weight text-2 links, `›` separator in text-3, current
  page in primary text.

### Avatars (signature)
- 18px circles with 8.5px/700 avatar-ink initials on a per-member pastel hue
  (`av-0`..`av-3`), assigned server-side from a name hash so the color never
  shifts between renders, surfaces, or sessions. Appear on cards
  (right-aligned), comments, and the assignee prop.

### Properties Panel (signature)
- 280px sidebar under an uppercase 11px "Properties" label; each prop is a
  72px fixed-width text-3 key beside a 500-weight text-2 value row (min-height
  24px, 12px stacked gap). Editable props embed a small select (12.5px);
  read-only values render as icon + text.

## Do's and Don'ts

### Do:

- Use `prose-link` on inline help and empty-state anchors. It shares Markdown
  link styling: team accent, no resting underline, underline on hover.

- **Scope component classes.** Stylesheets share one global class namespace.
  Use names such as `.issue-desc` for the issue description and `.cr-desc`
  for a descending sort caret; a generic `.desc` once applied the description
  block's 24px margin to an icon. Keep shared utilities explicit and intentional.
- **Do** route every color through the `:root` custom properties in theme.css;
  the tokens are the design system, and SSE-morphed fragments must inherit them.
- **Do** keep ids stable and semantic on any element inside a morph boundary
  (`#board`, `#issue-detail`, `#comments`).
- **Do** express state with the drawn circle icons and priority with the bar
  icons — the icon carries the hue, the adjacent text stays gray.
- **Do** surface failures through the flash strip's single red voice; hide it
  when there is nothing to report.
- **Do** confirm a successful board or issue write with one toast.
- **Do** use `font-variant-numeric: tabular-nums` for keys and counts.
- **Do** step one rung up the tonal ladder for hover, and pair every surface
  with a white-alpha hairline.

### Don't:
- **Don't** spend orange on anything except interactive affordances and the
  urgent priority icon.
- **Don't** use red outside the flash strip — no inline error text, no red
  icons, no second error treatment.
- **Don't** introduce a second typeface. Keep board and issue controls at or
  below 19px, with uppercase limited to sidebar section labels. Follow the
  separate typography roles for the landing page and documentation reading
  surface.
- **Don't** add drop shadows beyond the card whisper, or invent new dark grays
  off the ladder.
- **Don't** use icon fonts, emoji glyphs, or imported icon packs; draw new
  icons into the shared sprite. One exception: the per-issue emoji, a marker
  the author picks for one issue. System iconography — state, priority,
  navigation — must inherit `currentColor` for the Icon-Carries-Color Rule and
  stay legible at 14px next to hairline strokes, and emoji are full-colour
  bitmaps that ignore the palette and redraw themselves per platform. A
  personal marker is the opposite category: arbitrary colour is the whole
  point of it, and it spends nothing from the Ember Budget because it is not
  an affordance. The exception covers that field and nothing else.
- **Don't** add a light theme or theme switching; the world is dark-only.

## Landing page (docs/index.html)

The static landing page at escherize.com/lll is the Instrument Panel seen from
outside: the same tonal ladder, Inter Variable, white-alpha hairlines and six
state hues, with the board itself as the hero. Everything above stays in force
on this page except the deviations named here. They are scoped to
`docs/index.html` and do not license the same moves inside the product. Tokens
prefixed `landing-` in the frontmatter belong to this page alone.

### Colors

The page splits into two grounds: an ember orange band (the header) carrying
ink type, and the product's near-black ground below it.

- **The band spends orange as a ground.** Ember Orange (#f0883e) fills the
  whole header. Everything on it is Ember Ink (#1a0f06) or **Landing Ink
  Voice** (`--ink-2`), the band's secondary text: nav links, the lede, the
  starter guidance and the machine names under the chips. The band has its own
  hairline, **Landing Ink Hairline**, used for the top-bar rule, the seam
  between the doors and the version tag's border. The same ink at 0.1 alpha
  (**Landing Ink Wash**, 0.18 on hover) fills the version tag. Selection and
  focus invert inside the band: ink selection with orange text, and an ink
  focus outline.
- **Ink surfaces carry warm light text.** On the ink panels inside the band
  (the starter command block and harness chips), text is
  **Landing Door Text**, a warm off-white, never the product's cool
  text-primary.
- **Harness identity reuses the avatar palette.** Each harness keeps one hue
  wherever it appears (chip dot, terminal prompt, card claim dot): Claude Code
  = Avatar Sand, Codex = Avatar Sky, pi = Avatar Moss, opencode = Avatar
  Violet, any shell or CI = text-secondary gray. Set per element as `--h`;
  no new hues.
- **Scrollbar** uses **Landing Scrollbar** on the ground color.

**The Two Grounds Rule.** Orange is a ground only in the band and in the
closing band that echoes it above the footer. Between them, the Ember Budget
applies as it does in the product: orange marks focus, the playback cursor,
the card that just moved, a docs link on hover, and the retrieved finding in
the handoff (its slug, the wash behind the returned line and the dot that
carries it across). Data
below the band, such as the exit codes in the 1.0 table, stays in the gray
text voices.

### Typography

One face, Inter Variable, with the same `cv05` letter form as the product (see
[Typography](#typography)). Page body text is 16px/1.6 (the product's 13px is
too small for reading copy at page width).

- **Display** (landing-display): the h1 only, balanced wrapping.
- **Lede** (landing-lede): the one line under the h1, ink-2 with the harness clause in ink at 650.
- **Chip** (landing-chip): the harness chips on the band, 15px 600.
- **Headline** (landing-headline): section titles, max 18ch, balanced.
- **Intro** (landing-intro): the paragraph under each section title, text-2
  with text-primary `strong`, measure 62ch. The lede under the h1 is
  `clamp(17px, 1.6vw, 20px)`/1.5 in Landing Ink Voice, 46ch.
- **Small steps** reuse the product register: 11px/600 uppercase +0.02em for
  ledger headers and tier rows, 12-13.5px monospace for code, ledger counts
  and exit codes, 13.5px text-3 captions.

**The Display Exception Rule.** The landing page uses display type above the
board controls' 19px ceiling. Size comes with weight 800 and tracking between
-0.032em and -0.038em, in three steps (display, door command, headline). The
Weight-Not-Size Rule still governs board and issue controls; the
[documentation reading surface](#documentation-reading-surface) has its own
typography roles.

### Layout

- Container 1120px with 28px gutters (20px under 560px); sections open with
  136px of top space (104px under 900px).
- **The band and the board straddle.** The board screenshot is the first
  thing after the header. Its figure paints orange behind its top 168px (96px
  under 900px), so the real board raster sits across the band's lower edge and
  shows in the first screen. The frame widens to 1240px, past the text column.
- **One starter path.** The hero is a two-column grid under the lede: the
  command block with the keep-running instruction and the next agent step on
  the left, and the download, data-location and compatibility notes on the
  right. It stacks under 900px. Hosting choices live in the setup guide.
- **Retained-knowledge handoff.** Two terminal panels side by side (1.35fr,
  a 72px gap, 1fr): one session records a finding, the next retrieves it. A
  hairline crosses the gap. The finding's slug is orange in both panels and
  the returned line sits on an Ember Dim wash. Under 900px the panels stack
  and the hairline turns vertical.
- **Outcome tally.** Beside the proof headline, a 20 by 10 grid of squares in
  the done hue, with the misses hollow and last. It states the headline's own
  count and carries no other data.
- **Closing band.** An orange band above the footer holds the start link in
  the door-command type role with a drawn arrow, and the guides link in
  Landing Ink Voice.
- **Native disclosures.** Historical fleet charts/ledger and the exit-code
  table and secondary documentation references are closed by default, with a visible summary and their existing
  section anchors. They remain usable with keyboard navigation and without JS.
- **Harness row.** Five chips in a five-column grid, each with its machine
  name below, wired into the board by a straight ink drop line (1.25px, 0.55
  opacity, 46px) that ends on the frame's top edge. An ink dot travels down
  each line on a 3s loop, staggered 0.55s per chip. The wires are hidden under
  900px; the chips go to three columns, then two.
- Playback is a 0.9fr / 1.1fr grid (terminal, board); the proof ledger is a
  table beside a 300px sticky aside. Both stack under 900px.
- Breakpoints: 900px and 560px.

### Elevation & Depth

The product's tonal ladder and card whisper apply below the band. The page
adds two shadows, both on hero objects only:

- **Starter command shadow**: ink-tinted, under the command block
  (`0 12px 28px -14px rgba(26,15,6,0.55)`), warm against the orange.
- **Board frame**: `0 40px 80px -30px rgba(0,0,0,0.7), 0 2px 6px rgba(0,0,0,0.35)`
  on the screenshot frame, lifting the board off the band edge.

**The Hero-Only Shadow Rule.** Large shadows exist on the doors and the board
frame and nowhere else. Panels below the band (terminal, mini board, code
block, exit-code table) stay tonal: panel surface plus strong hairline.

### Shapes

Product radii carry over (6px buttons and cards, 8px code blocks and mini-board
columns, 5px tags and the mark, pill chips). The page adds **10px**
(landing-panel) for its own containers: the online door, the terminal and
mini-board panels, the code block, the exit-code table, the aside image. It
also adds **12px** (landing-frame) for the board screenshot frame alone.

### Components

- **Starter commands.** An ink block with warm light monospace text at 14px,
  1.8 line height, 16px/20px padding and 8px radius. Prompts are dimmed and
  unselectable. The task title uses the display role; no competing deployment
  headline or version tag. The agent setup follows the handoff example and
  uses the current README's private prompt flow.
- **Harness chip.** An ink pill with warm light text and an 8px dot in the
  harness hue. It labels identity and is not a control.
- **Terminal-to-board playback.** A terminal panel and a four-column mini
  board (todo, in progress, in review, done) with the product's drawn state
  icons. It starts when 35% of it is in view. Commands type at 22ms per
  character after a 260ms lead, output follows 320ms later, then the affected
  card updates and moves. The move is FLIP: the node is reparented, then
  animated from its old position over 650ms on `cubic-bezier(0.16, 1, 0.3, 1)`.
  The card that just changed takes an orange border on the hover surface
  (`hot`, 0.4s transition). Prompt names are colored by harness hue; the
  cursor is an orange block on a 1s step blink. A Replay button appears when
  the run ends. Under `prefers-reduced-motion` the whole script renders at once
  in its final state, with no typing and no movement; without JavaScript a
  `<noscript>` transcript stands in.
- **Reveal once.** The handoff and the outcome tally each play one time, when
  55% of the element is in view. In the handoff the orange dot crosses the
  gap over 0.9s, then the returned line takes its wash. The tally wipes in
  left to right in 20 steps over 1.5s. Both use
  `cubic-bezier(0.16, 1, 0.3, 1)` except the stepped wipe. Without JavaScript
  or under `prefers-reduced-motion` both show their final state. No other
  section animates on entry.
- **Verification hierarchy.** The landing leads with the documented research
  scale and concise unboxed origin, retry and upgrade checks. Small release
  cohorts live on the evidence page, with dates, source and retained misses.
  Historical replay outcomes remain in a closed disclosure; paired workers
  share boards, so its per-agent outcomes are not independent-board counts.
- **Proof ledger.** A table with tabular numerals: two-digit case numbers,
  the use case with an optional text-3 note, a row of 11px dots (one per
  agent) and a right-aligned count. A correct board is a filled State Done dot;
  a miss traced to the agent is a hollow dot with a 1.5px text-3 ring; a miss
  caused by lll is a drawn X in Error Text (#f0827b), the only red in the
  proof section. Rows with a miss lift their count to text-primary. Uppercase
  tier rows (Read, Write, Multi-step, Two agents at once) group the cases. In
  two-agent cases the dots sit in pairs on a white-alpha 0.07 pill, so a shared
  board's miss reads as one event. A three-entry key sits in the aside.
- **Trend bars.** Above the ledger, on a panel figure: "Agents tripped up by
  lll, per 100" for each fleet round (first pass, 1.0.0 replay, latest), as
  10px pill bars in Error Text on a white-alpha 0.05 track, scaled to 25, with
  the value in 15px/600 monospace. The bar is red because it counts lll's own
  failures; a note names the denominator and what is excluded.
- **Waffle.** Beside the trend, one 1px-radius square per agent of the latest
  replay in a 20-column grid, in case order: State Done fill for correct,
  a 1.5px text-3 inset ring for a miss traced to the agent. A one-line note
  gives the three counts.
- **Exit-code strip.** A 520px table on the panel surface with a 10px radius and
  hairline rows. Codes are 13.5px/600 monospace; meanings are in text-2. The
  shipped codes are orange (see the Two Grounds Rule).
- **Docs index.** A three-column grid (two under 900px, one under 560px) under a
  strong hairline: 16px/650 title with a text-3 trailing arrow, 14px text-2
  description at 32ch, hairline row dividers, title turns orange on hover.
- **Downloads.** Monospace link buttons on the raised surface with a strong
  hairline, 36px minimum height, hover steps to the hover surface.

### Do's and Don'ts (page)

- **Do** take harness color from the avatar palette through `--h`, so a
  harness reads the same in the chip, the terminal and on the card.
- **Do** render the playback's final state at once under reduced motion.
- **Do** mark a miss with a hollow ring, not a red or tinted dot. The One
  Error Voice Rule still holds.
- **Don't** carry the band's orange ground, display sizes or hero shadows
  into the product.

## Documentation reading surface

The public Markdown guides use the landing page's Inter Variable face, dark
palette and restrained orange links. Reading roles are deliberately larger
than board controls: 17px body at 1.75 line height, a 70ch column, 36px page
titles (30px on mobile), and 24px section headings. Desktop navigation sits
beside the text; mobile navigation uses a native disclosure. Tables and code
scroll inside the reading column. Content and navigation work without JavaScript.
