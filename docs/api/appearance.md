# Appearance

The colours someone sees Dobase in. Without a theme the app keeps its own look,
light or dark with the system. The built-in themes are the ones
[Omarchy](https://omarchy.org) ships; a theme can also be a palette of your own.

## Show the theme

`GET /appearance`

```json
{
  "name": "tokyo-night",
  "label": "Tokyo Night",
  "mode": "dark",
  "custom": false,
  "typeface": null,
  "color_scheme": "system",
  "colors": { "background": "#1a1b26", "foreground": "#a9b1d6", "accent": "#7aa2f7", "red": "#f7768e" },
  "version": "tokyo-night-5b0c2a91",
  "style": "color-scheme: dark; --color-background: #1a1b26; …",
  "chrome_color": "#13141c",
  "themes": [
    { "name": "catppuccin", "label": "Catppuccin", "mode": "dark" },
    { "name": "catppuccin-latte", "label": "Catppuccin Latte", "mode": "light" }
  ]
}
```

- `name` and `label` are `null` on the app's own look; `mode` is the forced
  `color_scheme` (`"light"` or `"dark"`) or `null` when following the system.
- `typeface` is `"mono"` when the whole interface is set in the monospace font,
  `null` for the app's own typeface.
- `color_scheme` is `"system"`, `"light"`, or `"dark"`.
- `custom` says the colours are your own rather than a built-in theme's.
- `colors` is the palette the theme is made from (`null` on the app's own
  look), for a client that draws itself.
- `themes` lists the built-in themes.
- `version`, `style` and `chrome_color` are what the web app puts on the page:
  the design tokens worked out from the palette, and the colour for the
  browser's own chrome.

A read token is enough.

## Pick a theme

`PATCH /appearance` with the name of a built-in theme:

```json
{ "theme": "gruvbox" }
```

`{ "theme": null }` goes back to the app's own look.

To bring a palette of your own, send its colours along. The names are the ones
Omarchy's `colors.toml` uses, and every value is a six-digit hex colour:

```json
{
  "theme": "my-desktop",
  "colors": {
    "mode": "dark",
    "background": "#1a1b26",
    "dark_background": "#13141c",
    "foreground": "#a9b1d6",
    "bright_foreground": "#c0caf5",
    "accent": "#7aa2f7",
    "red": "#f7768e",
    "yellow": "#e0af68",
    "orange": "#eb927b",
    "green": "#9ece6a",
    "cyan": "#449dab",
    "blue": "#7aa2f7",
    "magenta": "#ad8ee6"
  }
}
```

- `background`, `foreground` and `accent` are required. The rest fall back to
  something derived from those, or to the app's own status colours.
- `mode` is `light` or `dark`; without it the background decides.
- Other keys are ignored. Text, the accent and buttons are adjusted where
  needed so they stay readable (WCAG AA) on the palette's background.
- A palette that is the same as the built-in theme of that name is stored as
  the built-in theme.

Both answer with the theme as above. Every page the person has open takes the
new colours at once.

An unknown name without colours, or colours that don't make a palette, is a
`422`:

```json
{ "error": "Unknown theme. Pick one of the built-in themes, or send its colors." }
```

## Pick a color scheme

`PATCH /appearance` with `{ "color_scheme": "dark" }` or `{ "color_scheme": "light" }`
forces the app's own look — or picks the matching half of a light/dark theme
pair — regardless of the system preference. `{ "color_scheme": "system" }` (or
`null`) follows the system again. A single fixed theme is unaffected.

An unknown value is a `422`:

```json
{ "error": "Unknown color scheme. Pick system, light or dark." }
```

## Pick a typeface

`PATCH /appearance` with `{ "typeface": "mono" }` sets the whole interface in
the system's monospace font; `{ "typeface": null }` goes back to the app's own.
On an Omarchy desktop the monospace font is the one the desktop is set in
(`omarchy font set`), so there is nothing to send along.

## One theme for light, one for dark

Someone can have a theme for when their system is light and another for when it
is dark. Send a theme with the `scheme` it is for:

```json
{ "theme": "catppuccin-latte", "scheme": "light" }
```

```json
{ "theme": "tokyo-night", "scheme": "dark" }
```

- The dark one is a built-in theme, or `null` for the app's own dark look. A
  palette of your own is the light one, or the only one.
- `{ "follow_system": true }` turns the two on without picking either: a dark
  theme that was the only one becomes the one for dark. `{ "follow_system": false }`
  goes back to one theme, the light one unless you send `"scheme": "dark"` along.
- A theme **without** a `scheme` is the one theme for both again. That is what
  `dobase theme set` and `dobase theme sync` send.

With two themes the answer has both, and `name`, `style` and the rest are of
the one for the `scheme` you asked with (`GET /appearance?scheme=dark`); without
one, the light theme:

```json
{
  "name": "catppuccin-latte",
  "follows_system": true,
  "light": { "name": "catppuccin-latte", "label": "Catppuccin Latte" },
  "dark": { "name": "tokyo-night", "label": "Tokyo Night" }
}
```

`follows_system` is `false`, and `light` and `dark` are left out, with one theme.

A request changes what it names: `theme`, `color_scheme`, `typeface`, `follow_system`, `clock`, `date_order`, or several.

## Date and time format

How times and dates are written in the app: a 12- or 24-hour clock ("7:46 PM"
or "19:46"), and the day before or after the month ("8 Dec 2026" or
"Dec 8, 2026"). The API itself always answers in ISO 8601.

`PATCH /appearance` with either or both:

```json
{ "clock": "24", "date_order": "day_month" }
```

- `clock` is `"12"`, `"24"`, or `null` for automatic.
- `date_order` is `"day_month"`, `"month_day"`, or `null` for automatic.
- Automatic goes by the browser's language: an American English browser
  (`en-US`) gets the 12-hour clock and the month first, every other one the
  24-hour clock and the day first. That is for the English interface; another
  language keeps its own way of writing a date and a time, unless a clock was
  chosen.

`GET /appearance` says what was chosen (`clock`, `date_order`, `null` when
automatic) and what the request was answered with (`clock_in_use`,
`date_order_in_use`, `null` where the language's own formats hold):

```json
{ "clock": null, "date_order": "day_month", "clock_in_use": "24", "date_order_in_use": "day_month" }
```

Another value is a `422`:

```json
{ "errors": ["Clock is not included in the list"] }
```

The same two settings are under **Profile → Profile**, beside the language.

## Following an Omarchy desktop

`dobase theme sync` sends the palette of the theme an Omarchy desktop is on, and
`dobase theme follow` installs a `theme-set` hook that does so on every switch.
See the [CLI](../../cli/README.md#themes).
