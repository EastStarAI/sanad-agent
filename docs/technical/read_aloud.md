---
title: "Read Aloud"
description: "How the Client reads a final answer aloud: the drawn Markdown blocks become spoken sentences, the Agent speaks them one by one, and the present sentence is highlighted; what is read or skipped, the wire events, playback, and the button states."
---

# Read Aloud

`spokenSentencesFromBlocks` (`client/lib/features/read_aloud/domain/spoken_text.dart`)
turns a reply into the sentences to read aloud, in order. `ReadAloudCubit`
asks the Agent to speak them and plays the sound.

## Button and lifetime

A final answer shows one icon beside Copy while the presented Agent declares
the capability `read_aloud: true`, is online with a ready route, and no voice
call is active; otherwise nothing is shown. The icon is a
speaker, a blue loading ring, blue outlined pause, then blue outlined resume,
and the speaker again at the end. It is the first footer action, followed by
Copy, at the leading edge in either text direction.
Pressing the loading mark pauses too. Nothing is read without a press.

`ReadAloudScope` wraps the open conversation and owns the one cubit, so a
second answer replaces the first, and another conversation, another device,
leaving the page, losing the connection, or starting a voice call stops the
sound. A call and reading share the one native output of `mp_audio_stream`, so
they exclude each other. Availability updates on route, presence, capability,
and call changes, independently of conversation builds. An error shows one
short localized message and brings the speaker back. This includes an unavailable
native audio library and 30 seconds without audio or a terminal event for the
current sentence.

## Wire and playback

`ReadAloudClient` sends `read_aloud.speak {request_id, text, voice}` for one
sentence and `read_aloud.cancel {request_id}` over the device's current
connection. The Agent answers with `read_aloud.audio {request_id, seq,
sample_rate, pcm}` (base64 of 16-bit little-endian mono) and exactly one
`read_aloud.done {request_id, cancelled}` or `read_aloud.error {request_id,
code}`, where the code is `not_installed`, `unsupported_language`, or `failed`.

The next sentence is asked for when the present one starts to sound, never
further ahead. Its sound waits in the Client until the present sentence ends;
that moment comes from the number of samples, because the audio package reports
no position. A heading is followed by a short pause, and after the last sentence
the output stays open 200 ms so the sound still buffered in it is heard. The
output is opened without the package's recovery threshold (100 ms by default),
which would keep a shorter tail silent after an underrun. Pause silences the output
at once and cancels both requests; resume asks for the same sentence again.

## Highlight

`ReadAloudHighlight` paints the present sentence behind the finished layout,
so a new sentence is one repaint: no Markdown is parsed, built, or laid out
again, and the renderer is unchanged. It walks the painted paragraphs and the
`spokenTextOfBlock` strings together, comparing letters and digits only, and
looks past text that only one side has (list numbers, code labels, raw tags).
The alignment and the sentence's ranges are kept while the painted paragraphs
and the width stay the same, so repainting does not walk the text again.
Each painted line box has rounded corners and side padding, without changing
the text layout.

## Input: the blocks really drawn

The caller passes the parsed blocks the renderer actually drew — the
renderer exposes them as clones in draw order through
`MarkdownBlockBodyState.drawnBlockAsts`, the sticky whole-document fallback
included as a single block. This layer neither splits nor parses, so
sentences always address drawn content even when the drawn partition
differs from a fresh split of the final text.

## One string per block, with skipped ranges

`spokenTextOfBlock(ast)` builds, for one drawn block, a single plain string
of its visible text plus the ranges that are not spoken (code, addresses,
paths, emoji, and the like) and the unit ranges (paragraphs, headings, and
table header rows). A `SpokenSentence` is then `(blockIndex, start, end)`
with character offsets into that string, and its `text` is the slice with
the skipped ranges removed — one space where a removal fell between two
words, so words are never glued across a removal. There are no text-node
indexes anywhere: an empty text node adds no characters and moves nothing,
and inline formatting inside a word (bold across part of a word) has no
border in the string, so nothing splits there.

The highlight reuses this one helper (`spokenTextOfBlock`), so the offsets
it paints are the offsets produced here, never a second counting of its own.

Block traversal is iterative. Trailing punctuation and tag-like runs are
scanned without backtracking; the cutter sorts and merges the skip ranges
and walks them forward. Pathological trees — a
text node of repeated `()` pairs, one 200k-character token, 200k spaces, a
199999-period run, or `<b ` repeats with or without a closer — finish in
well under a second and never throw.

## What is spoken

Read: text, headings, list items, quotes, link labels (below), and the
header row of a table (cells joined by `،` for Arabic headers, `,` otherwise).
Not read: code blocks and inline code, addresses and file paths, emoji and
other pictographs (a whole keycap sequence goes; ordinary digits stay),
formatting marks, table body rows, images, raw HTML, and horizontal rules.
Punctuation inside a skipped range does not end a sentence. A sentence left
without a letter or a digit is dropped, and removals leave no double spaces. Underscores inside a word stay (`snake_case_names` is
read as written); a bracket pair is skipped only when a skipped range lies
inside it and at most five letters remain, so `(not)` and other short
qualifiers stay while `(with \`x\`)` or `(https://example.com)` disappear
with their closer.

A link is judged by its visible label alone: an address-like label (URL,
bare domain, e-mail, or path) is not read, while any ordinary label is read
whatever the destination. The same address/path rules apply to plain text,
except that numeric slash text (`24/7`, `3/4`, dates) and `and/or` are read.
A hostname-shaped label ending in a two-letter country suffix (`Example.de`,
`example.co`) counts as an address, except for known file endings (`md`,
`py`, `js`, `ts`, `sh`, `go`, `rs`, and the like) — `notes.txt`, `file.py`,
and `notes.md` stay readable as file names.

Sentences end at `. ! ? ؟`, the ellipsis, or the end of a paragraph,
heading, list item, or table header row. Dots inside numbers, versions,
one-letter abbreviations, file names, and times do not end sentences.
Sentences longer than about 250 characters are cut at `، ؛ , ; :` or, failing
that, at a space — never between two digits and never at a space between
two digits, so times and space-grouped numbers are not split; a single
token longer than the limit is cut at the limit. Numbers, percent signs,
and currency stay as written; the voice engine speaks them.

## Ownership and limits

`spoken_text.dart` builds one block's string and its skipped and unit
ranges; `sentence_cutter.dart` cuts that string into sentences and derives
each sentence's spoken text. Parsing already happened in the renderer, so
parser failures and deep nesting are not this layer's concern. This layer
only produces sentences; `ReadAloudCubit` hands them to the voice one by one.
