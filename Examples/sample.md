---
title: macDVI Markdown sample
author: macDVI
tags: markdown, svg, katex
---

# Markdown Sample

This document exercises the macDVI Markdown pane: **bold**, *italic*, ~~struck~~,
`inline code`, [links](#tables), and LaTeX math.

## Math

Inline math stays on the baseline, for example $E = mc^2$ and the
Pythagorean identity \(a^2 + b^2 = c^2\) while currency like $5 and $10 is
left alone.

Display math gets its own block:

$$
\int_0^1 x^2 \, dx = \frac{1}{3}
$$

And a fenced math block:

```math
\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}
```

## Tables

| Feature | Status | Notes |
| :------ | :----: | ----: |
| SVG | Done | Vector sheet |
| Markdown | Done | Reflowable |
| Math | Done | Offline KaTeX |

## Task list

- [x] Render GFM tables
- [x] Render task lists
- [ ] Invent new features

## Code

```swift
let document = try MarkdownDocumentLoader.load(url: url)
print(document.title ?? "")
```

## Nested content

> Quotes can contain lists:
>
> 1. first
> 2. second
>    - nested bullet

The relative link below opens the bundled SVG sample in a new window:
[sample.svg](sample.svg).

![Sample SVG](sample.svg)
