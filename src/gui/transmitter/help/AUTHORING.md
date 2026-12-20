# Writing help articles

Link to another article or directly to one of its headings:

```markdown
[Local Key setup](key_exchanges/local_key_setup.md)
[Check isolation](overview.md#double-check-isolation)
[MITM attacks](key_exchanges/fingerprints.md#man-in-the-middle-mitm-attacks)
[Earlier section in this article](#section-heading)
```

Paths are relative to the current article, so an article in `usage/` uses
`../key_exchanges/local_key_setup.md` to link to Local Key setup. Section links open
inside help and scroll to the heading; the sidebar and title continue to identify the article.

All heading levels get anchors based on their displayed text, following
[GitHub's section-link convention](https://docs.github.com/en/get-started/writing-on-github/getting-started-with-writing-and-formatting-on-github/basic-writing-and-formatting-syntax#section-links):
lowercase letters, replace spaces with hyphens, and remove punctuation
apart from hyphens and underscores. Markdown formatting is omitted; Unicode letters
are retained. Repeated anchors get suffixes such as `#setup-1` and `#setup-2`.
Update incoming links when renaming or reordering headings. A missing heading
leaves the article open without a section jump.

Use a GitHub-style alert to highlight a passage. Put the marker on the first
line of a blockquote and prefix every line in the alert with `>`.

```markdown
> [!NOTE]
> Read the overview before starting setup.
>
> Keep these instructions available while you work.
```

The markers are `[!NOTE]` (blue), `[!TIP]` (lime green), `[!IMPORTANT]` (purple),
`[!WARNING]` (orange), and `[!CAUTION]` (red). Marker names are case-insensitive.

To center a paragraph, put it on its own line between `<center>` and `</center>`
and separate it from surrounding text with blank lines. Markdown still works
inside the tags, as in `<center>**Read this before getting started.**</center>`.

Inline HTML can also set a named text color and an exact font size.

For a large warning:

```html
<span style="color: red; font-size: 22px; font-weight: bold;">WARNING: Read this before continuing.</span>
```

For a caution:

```html
<span style="color: orange; font-size: 18px; font-weight: bold;">CAUTION: Check the selected computer.</span>
```

Use standard color names such as `red`, `orange`, `gold`, `yellow`, `blue`, `cyan`,
and `white`. Font sizes accept pixels (`20px`) or points (`16pt`). Color and size
can also be used separately:

```html
<span style="color: gold;">Highlighted text</span>
<span style="font-size: 20px;">Larger text</span>
```

Put `font-weight: bold` on the same span when a colored warning needs bold text.
Keep a span within one paragraph. Other text can continue to use ordinary Markdown.
Code spans and fenced code blocks display formatting tags literally.

Computer names keep their automatic role colors: Source Computer is blue,
Networker and Networked Computer are red, and Destination Computer is yellow.
Local Key is green; Protection Key and Local Key Protection Key are purple.
These automatic colors also apply when a matching phrase appears inside a
manually colored span; the span's font size still applies.

Use keyboard keycaps inline with either Markdown or styled text:

```html
Press <kbd>Ctrl</kbd> + <kbd>C</kbd> to copy.
<span style="color: orange; font-size: 18px;">Press <kbd>Esc</kbd> to cancel.</span>
```

Keycaps retain their own colors and size so they remain readable alongside text.

Show a TFC button by putting its label inside a `btn` tag:

```html
Press <btn class="danger">Delete Contact</btn> to confirm removal.
Press <btn class="primary">Continue</btn> to proceed.
Press <btn class="neutralAction">Cancel</btn> to go back.
Press <btn class="danger" scale=0.5>Delete Contact</btn> for a half-size example.
Press <btn class="danger" fontsize=18px>Delete Contact</btn> for larger button text.
```

The classes match TFC's `danger`, `primary`, and `neutralAction` button roles.
Omitting the class, as in `<btn>Cancel</btn>`, uses `neutralAction`.
The optional `scale` multiplies the entire button's width and height, including
its text. It defaults to `1`; `0.5` is half size, and `1.5` is 150% size. Use a
positive finite number, either unquoted (`scale=0.5`) or quoted (`scale="0.5"`).
The attributes can appear in either order. Invalid scales leave the label as
ordinary text.

The optional `fontsize` sets the button font to a positive whole number of pixels,
for example `fontsize=18px` or `fontsize="18px"`. A bare number (`fontsize=18`)
also means pixels. Omitting it keeps TFC's theme font size. The button adjusts its
dimensions to fit the text. Help examples use 25% of the normal button padding
and no minimum height so they fit inline with the surrounding text.
Invalid font sizes leave the label as ordinary text.

`scale` is applied after the font size, so it also scales the text. For example,
`<btn class="danger" fontsize=28px scale=0.5>Delete Contact</btn>` produces a
half-size button whose text is displayed at approximately 14 pixels.

Other classes leave the button label as ordinary text.
Button examples use the current application theme and are illustrative images.
Tags in code examples remain literal, just like `kbd` tags.
