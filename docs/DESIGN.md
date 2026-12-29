# Design

How Dobase looks and behaves, for whoever changes a screen. The values are in
`app/assets/tailwind/tokens.css`, the parts in `app/views/components`.

## Principles

- **The content gets the room.** A tool has one quiet header: its name, at most one main
  action, the rest under ⋯. No boxes in boxes; a hairline or some space is enough.
- **State by weight, not by a new colour.** What you work in carries the heavier mark (a deeper
  shadow, a title at full weight), the rest steps back. The accent says what is new or what the
  main action is.
- **Designed, not placed.** Something new has to belong to the page it lands on: its lines, its
  spacing, its sizes.
- **A phone's width is for content.** No indents beside a face, one line for what every screen
  repeats.
- **What floats is opaque.** A notice, a menu or a sheet never lets the page show through.
  The bar at the foot of a phone is the one exception.
- **Nothing hides behind hovering.** What can be done is in reach of touch and keyboard too.

## Type and colour

- Inter, Vazirmatn for Persian. People can choose the monospace font.
- Regular text at 400, emphasis at 500 or 600, nothing heavier for it. Sizes and spacing come
  from the tokens.
- Sentence case for everything new. Some small section headings are still in capitals.
- **Only tokens, never a hex in a view** (mail's layout has the few it needs). There are 22 themes besides the app's own light and
  dark look, and a theme goes everywhere: labels, logo, sign-in page, mail. On an accent or
  danger fill, text is `text-text-inverse`.
- Text carries WCAG AA against its background. `Theme` sees to it for the themes.
- **A colour someone picked is theirs.** A card's colour is the same in every theme.

## Layout

- From 1024px the app is a workspace of tiles; narrower is one tool at a time, with a bar at the
  foot of a phone. A tool in a narrow tile gets its narrow layout, so width is asked of the
  container, not of the window.
- Logical properties (`ms-`, `inset-inline-start`), never left and right: the app is also read
  from right to left. Icons that point along the line are mirrored.

## Words

Short and plain: say what happened and what can be done. Whole sentences go through `_()`, with
values as `%{name}`. An error names the problem, not the code.

## Before it is done

Look at it in light, in dark and in a theme, wide and at 390px, in a page that is full and one
that is empty. `bin/screenshots` lays before and after side by side; the
[verify skill](../.claude/skills/verify/SKILL.md) opens any page.
