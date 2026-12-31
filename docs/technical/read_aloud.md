---
title: "Read Aloud Spoken Text"
description: "Pure-Dart conversion of a reply's Markdown into spoken sentences pointing into the parsed tree for highlighting: what is read or skipped, sentence boundaries, and untrusted-input limits."
---

# Read Aloud Spoken Text

`spokenSentencesFromMarkdown` (`client/lib/features/read_aloud/domain/spoken_text.dart`)
turns a reply's Markdown into the sentences to read aloud, in order. Nothing
calls it yet; a later task wires it to the voice engine and to sentence
highlighting in the rendered message.

## What is spoken

Read: text, headings, list items, quotes, the name of a link, and the header
row of a table (cells joined by `،` for Arabic headers, `,` otherwise).
Not read: code blocks and inline code, web/e-mail addresses, file paths,
emoji and other pictographs, formatting marks, table body rows, images, raw
HTML, and horizontal rules. A sentence left without a letter or a digit is
dropped, and removals leave no double spaces or stray empty brackets.

Sentences end at `. ! ? ؟`, the ellipsis, or the end of a paragraph,
heading, list item, or table header row. Dots inside numbers, versions,
one-letter abbreviations, file names, and times do not end sentences.
Sentences longer than about 250 characters are cut at `، ؛ , ; :` or, failing
that, at a space, so the first sound comes early. Numbers, percent signs,
and currency stay as written; the voice engine speaks them.

## Pieces, not source ranges

Each `SpokenSentence` carries `pauseAfter` (true for the last sentence of a
heading) and its `pieces`: `(blockIndex, textNodeIndex, start, end)` with
offsets inside `md.Text.text`. The indexes count splitter blocks and, inside
each block, every text node in document order (skipped ones included) — the
same parsed tree the app draws each reply block from, so highlighting later
uses exactly these positions. Reading the pieces back from that tree gives
the words of the sentence.

## Ownership and limits

`spoken_text.dart` owns splitting and collecting a block's spoken text;
`sentence_cutter.dart` owns cleaning and cutting it into sentences. The
input is split by the same `MarkdownBlockSplitter` and parsed with the same
`parseMarkdownSource` settings as a final reply, including the splitter's
whole-document fallback, so both see the same structure. Sentences are
handed to the voice one by one by the future caller; this layer only
produces them.

The input is untrusted: traversal is iterative, a parser failure returns an
empty list, and the function never throws.
