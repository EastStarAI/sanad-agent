---
title: "Read Aloud Spoken Text"
description: "Pure-Dart conversion of a reply's drawn Markdown blocks into spoken sentences pointing into the parsed tree for highlighting: what is read or skipped, sentence boundaries, and the one-pass cost."
---

# Read Aloud Spoken Text

`spokenSentencesFromBlocks` (`client/lib/features/read_aloud/domain/spoken_text.dart`)
turns a reply into the sentences to read aloud, in order. Nothing calls it
yet; a later task wires it to the voice engine and to sentence highlighting
in the rendered message.

## Input: the blocks really drawn

The caller passes the parsed blocks the renderer actually drew — the
renderer exposes them as clones in draw order through
`MarkdownBlockBodyState.drawnBlockAsts`, the sticky whole-document fallback
included as a single block. This layer neither splits nor parses, so pieces
always address drawn nodes even when the drawn partition differs from a
fresh split of the final text. Cost is one indexed pass over the given
trees (no rebuilt remainder, no list shifts); pathological trees — a text
node of repeated `()` pairs, one 200k-character token, or 200k spaces —
finish in well under a second.

## What is spoken

Read: text, headings, list items, quotes, link labels (below), and the
header row of a table (cells joined by `،` for Arabic headers, `,` otherwise).
Not read: code blocks and inline code, addresses and file paths, emoji and
other pictographs (a whole keycap sequence goes; ordinary digits stay),
formatting marks, table body rows, images, raw HTML, and horizontal rules.
A sentence left without a letter or a digit is dropped, removals leave no
double spaces, words are never glued across a removal (one space is left
instead), and brackets left holding only a few letters — `(with)` included —
disappear with their closer.

A link is judged by its visible label alone: an address-like label (URL,
bare domain, e-mail, or path) is not read, while any ordinary label is read
whatever the destination. The same address/path rules apply to plain text,
except that numeric slash text (`24/7`, `3/4`, dates) and `and/or` are read.

Sentences end at `. ! ? ؟`, the ellipsis, or the end of a paragraph,
heading, list item, or table header row. Dots inside numbers, versions,
one-letter abbreviations, file names, and times do not end sentences.
Sentences longer than about 250 characters are cut at `، ؛ , ; :` or, failing
that, at a space — never between two digits, so times and grouped numbers
are not split. Numbers, percent signs, and currency stay as written; the
voice engine speaks them.

## Pieces, not source ranges

Each `SpokenSentence` carries `pauseAfter` (true for the last sentence of a
heading) and its `pieces`: `(blockIndex, textNodeIndex, start, end)` with
offsets inside `md.Text.text`. The indexes count the caller's drawn blocks
and, inside each block, every text node in document order (skipped ones
included), so highlighting later uses exactly the drawn positions. Reading
the pieces back from that tree gives the words of the sentence.

## Ownership and limits

`spoken_text.dart` collects a drawn block's spoken text; `sentence_cutter.dart`
owns cleaning and cutting it into sentences. Parsing already happened in
the renderer, so parser failures and deep nesting are not this layer's
concern; traversal here is iterative and never throws. Sentences are handed
to the voice one by one by the future caller; this layer only produces them.
