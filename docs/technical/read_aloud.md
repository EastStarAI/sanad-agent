---
title: "Read Aloud Spoken Text"
description: "Pure-Dart conversion of a reply's Markdown into spoken sentences with source ranges for highlighting: what is read or skipped, sentence boundaries, the exact/enclosing range fallback, and untrusted-input limits."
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

Each `SpokenSentence` carries the text to speak, the ranges of the original
Markdown it came from (so the app can highlight it), `pauseAfter` (true for
the last sentence of a heading), and `rangesAreExact`. Exact ranges are
recovered by locating text nodes in a normalized copy of the source that
maps back to original offsets. Paragraphs, headings, list items, quotes,
link names, and table headers align exactly; parser-normalized text that
cannot be located in the source (for example text produced by entity
decoding the normalizer does not know) falls back to the smallest enclosing
range — its block's range — with `rangesAreExact: false`.

## Ownership and limits

The read-aloud domain owns this conversion. It reuses the message
renderer's parser settings (`ExtensionSet.gitHubFlavored`,
`encodeHtml: false`), so both see the same structure, but it does not import
presentation code. Sentences are handed to the voice one by one by the
future caller; this layer only produces them.

The input is untrusted: at most the first 200,000 code units are processed,
traversal is iterative, pathological nesting falls back to plain-text
extraction, and the function never throws.
