# Performance

Where a render's time goes, measured with `nvcat --timings` (see the README) on 2026-12-11 with nvcat 0.40.0, NVIM
v0.14.0-dev-5, 8 CPUs at a 1-minute load of 4 to 7. Each figure is a median of three runs; expect +-20% from
the load on this desktop. Regenerate the per-filetype table with `benchmarks/filetypes`; the Markdown samples
are tracked by `benchmarks/run` in [SYNTAX.md](../SYNTAX.md#markdown-rendering-benchmarks).

## Phases

| Document | Mode | Total | Python imports | Startup | Open | Frames | of which render / queued / redraw | RPC (Python) | ANSI | Neovim RSS |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| tmux fixture | `--all` | 91 | 32 | 28 | 17 | 3 | 0 / 0 / 2 | 2 | 0 | 17 MiB |
| benchmarks/medium.md, 353 lines | `--all` | 753 | 31 | 25 | 27 | 641 | 608 / 62 / 28 | 11 | 10 | 60 MiB |
| benchmarks/large.md, 888 lines | `--all` | 993 | 30 | 28 | 30 | 863 | 772 / 173 / 82 | 22 | 10 | 62 MiB |
| benchmarks/large.md | `--lines 40` | 351 | 32 | 32 | 27 | 247 | 232 / 27 / 13 | 3 | 1 | 26 MiB |

Milliseconds. The parts of frames overlap. Python's
interpreter start (about 17 ms, `python3 -c pass`) comes before the first import and is not in the totals.

Findings, in order of what they cost:

1. **Queries for embedded languages dominate Markdown.** Loading the parsers and compiling the queries of the
   languages in code blocks (`frames: neovim injected languages`) takes 465 of large.md's 993 ms, and 190 of a
   viewport's 351. It grows with the number of languages, not the length: medium.md pays as much as large.md.
   The worker (see the README) pays it once, which is why its previews take about 80 ms.
2. **Redraw no longer matters.** It was 1.2 s of large.md's 2 s on v0.13.0-dev-1915; Neovim's own fix (below)
   left 82 ms.
3. **Query compilation dominates cuda.** `vim.treesitter.start` takes about 370 ms for cuda (its highlights
   query inherits cpp's and c's), against 1-10 ms for most languages; `--syntax regex` renders the same file
   in about a third of the time. nu, fennel and cue pay 30-40 ms the same way.
4. **Injected languages load during parsing elsewhere too.** astro's 5-line fixture spends about 225 ms in `parse`
   on the TypeScript and CSS it injects, pug 114 ms, just 79 ms; `parser load` covers only the root language.
5. **Startup is a fixed ~60 ms, half of it Python.** Python imports take about 30 ms, Neovim before the profile
   10 ms, setup 15 ms. For the small files fzf previews mostly show, that is most of a fresh render.
6. **Python's share is small.** Decoding redraw events, maintaining the grid and encoding ANSI take about 30 ms of
   large.md's complete render, 3%; before 0.39.1 it was about 125 ms.
7. **A Markdown frame signals three times but redraws once.** render-markdown calls `on.render` for three updates, all
   before the first scheduled `notify_ready`, so the first redraw does the work (`ready_callbacks` in `--timings`
   shows the count). `render_passes` is 1 plus one per resize.
8. **Memory is modest.** Neovim peaks at 17-28 MiB for small files and about 60 MiB for 350-900-line Markdown,
   Python at 17-21 MiB.

## Render time per filetype

<!-- filetypes:start -->

Recorded 2026-12-11T18:05Z, version 0.40.0 (e955ac6-dirty), load 1.41, NVIM v0.14.0-dev-5+ga130e44f5a, 3 runs per command. 80 columns, medians from hyperfine; regenerate with `benchmarks/filetypes`. Fixture: the file in `tests/fixtures/<filetype>`; large: that file repeated. Overhead is dispatch minus complete on the fixture. Query is `vim.treesitter.start` (query compilation), parse is the synchronous parse or the regex syntax load, frames is render and redraw, all from one `--timings-json` run of the large file.

| Filetype | Engine | Fixture (ms) | Large lines | Large (ms) | Large regex (ms) | Large viewport (ms) | bat large (ms) | Dispatch overhead (ms) | Startup (ms) | Query (ms) | Parse (ms) | Frames (ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| markdown | render-markdown | 225 | 504 | 358 | 201 | 238 | 56 | 6 | 69 | 0 | 0 | 185 |
| helm | treesitter | 151 | 504 | 240 | 131 | 167 | 61 | 14 | 68 | 3 | 30 | 10 |
| htmldjango | treesitter | 145 | 500 | 252 | 217 | 155 | 31 | 18 | 69 | 2 | 9 | 8 |
| log | treesitter | 117 | 500 | 144 | 164 | 123 | 27 | 16 | 64 | 1 | 1 | 3 |
| tmux | syntax | 119 | 500 | 184 | - | 131 | 28 | 22 | 68 | 0 | 8 | 6 |
| kitty | treesitter | 114 | 500 | 188 | 146 | 122 | 28 | 16 | 63 | 5 | 4 | 11 |
| hyprlang | treesitter | 199 | 504 | 269 | 133 | 206 | 20 | 12 | 63 | 1 | 77 | 12 |
| i3config | syntax | 113 | 500 | 151 | - | 116 | 22 | 25 | 69 | 0 | 3 | 3 |
| sxhkdrc | treesitter | 201 | 500 | 310 | 127 | 208 | 21 | 24 | 66 | 0 | 78 | 14 |
| zathurarc | syntax | 115 | 500 | 128 | - | 105 | 27 | 16 | 67 | 0 | 2 | 2 |
| neomuttrc | syntax | 126 | 500 | 197 | - | 134 | 27 | 21 | 63 | 0 | 10 | 5 |
| muttrc | syntax | 120 | 500 | 190 | - | 127 | 20 | 21 | 68 | 0 | 5 | 5 |
| rasi | treesitter | 114 | 500 | 156 | 147 | 114 | 28 | 12 | 66 | 1 | 1 | 4 |
| readline | treesitter | 123 | 504 | 173 | 131 | 117 | 26 | 14 | 68 | 1 | 3 | 8 |
| udevrules | treesitter | 124 | 500 | 263 | 147 | 151 | 25 | 20 | 68 | 1 | 10 | 16 |
| xdefaults | syntax | 116 | 500 | 136 | - | 122 | 27 | 17 | 67 | 0 | 2 | 2 |
| xcompose | treesitter | 103 | 501 | 211 | 127 | 123 | 22 | 32 | 61 | 1 | 5 | 13 |
| systemd | syntax | 115 | 504 | 142 | - | 118 | 30 | 17 | 70 | 0 | 2 | 1 |
| just | treesitter | 208 | 504 | 292 | 189 | 208 | 38 | 15 | 66 | 2 | 79 | 14 |
| kdl | treesitter | 120 | 504 | 192 | 149 | 131 | 27 | 16 | 62 | 3 | 6 | 9 |
| json5 | treesitter | 112 | 504 | 172 | 148 | 120 | 24 | 15 | 63 | 0 | 3 | 8 |
| hjson | treesitter | 115 | 504 | 152 | 126 | 116 | 28 | 16 | 62 | 0 | 2 | 5 |
| gotmpl | treesitter | 134 | 500 | 264 | 144 | 147 | 22 | 19 | 66 | 2 | 6 | 17 |
| prisma | treesitter | 115 | 500 | 185 | 124 | 115 | 27 | 18 | 66 | 1 | 4 | 10 |
| astro | treesitter | 403 | 500 | 495 | 527 | 410 | 21 | 21 | 64 | 3 | 225 | 13 |
| mermaid | treesitter | 111 | 500 | 192 | 145 | 145 | 27 | 24 | 65 | 2 | 8 | 10 |
| meson | treesitter | 123 | 501 | 231 | 134 | 146 | 25 | 12 | 61 | 2 | 6 | 12 |
| nu | treesitter | 167 | 500 | 262 | 218 | 181 | 28 | 18 | 66 | 36 | 13 | 12 |
| gleam | treesitter | 125 | 504 | 196 | 134 | 129 | 26 | 12 | 65 | 8 | 4 | 10 |
| fennel | treesitter | 169 | 500 | 350 | 127 | 178 | 27 | 10 | 66 | 38 | 6 | 17 |
| cuda | treesitter | 504 | 500 | 611 | 196 | 500 | 27 | 8 | 78 | 371 | 5 | 13 |
| po | treesitter | 117 | 504 | 172 | 135 | 116 | 28 | 11 | 70 | 0 | 2 | 7 |
| pug | treesitter | 242 | 504 | 333 | 123 | 260 | 27 | 19 | 61 | 5 | 114 | 14 |
| ledger | treesitter | 110 | 500 | 202 | 126 | 123 | 24 | 25 | 68 | 1 | 4 | 10 |
| beancount | treesitter | 115 | 500 | 187 | 160 | 120 | 24 | 30 | 80 | 1 | 3 | 10 |
| dts | treesitter | 119 | 504 | 197 | 133 | 126 | 24 | 14 | 66 | 3 | 2 | 9 |
| ebnf | treesitter | 112 | 500 | 247 | 130 | 122 | 27 | 18 | 68 | 0 | 3 | 13 |
| cue | treesitter | 154 | 504 | 221 | 118 | 158 | 38 | 14 | 70 | 33 | 6 | 9 |
| dhall | treesitter | 119 | 501 | 207 | 123 | 150 | 28 | 17 | 68 | 3 | 18 | 10 |
| handlebars | treesitter | 141 | 504 | 226 | 216 | 159 | 25 | 9 | 75 | 2 | 3 | 12 |
| diff | treesitter | 117 | 500 | 145 | 156 | 118 | 28 | 11 | 65 | 1 | 1 | 4 |
| dockerfile | treesitter | 203 | 500 | 321 | 225 | 207 | 33 | 17 | 59 | 1 | 80 | 13 |
| yaml | treesitter | 217 | 504 | 309 | 142 | 225 | 40 | 20 | 59 | 22 | 76 | 14 |
| asciidoc | syntax | 128 | 500 | 199 | - | 128 | 34 | 33 | 72 | 0 | 11 | 3 |
| rst | treesitter | 188 | 500 | 219 | 367 | 198 | 35 | 4 | 68 | 14 | 3 | 3 |
| lua | treesitter | 122 | 500 | 258 | 174 | 137 | 43 | 20 | 67 | 0 | 6 | 16 |
| vim | treesitter | 156 | 501 | 183 | 246 | 157 | 32 | 2 | 81 | 21 | 2 | 5 |
| go | treesitter | 140 | 501 | 195 | 147 | 141 | 48 | -6 | 83 | 13 | 2 | 6 |
| rust | treesitter | 241 | 501 | 333 | 176 | 243 | 31 | 0 | 72 | 95 | 5 | 21 |
| python | treesitter | 179 | 500 | 310 | 165 | 189 | 62 | 18 | 65 | 53 | 5 | 12 |
| java | treesitter | 147 | 501 | 198 | 191 | 160 | 44 | 27 | 80 | 19 | 2 | 6 |
| kotlin | treesitter | 238 | 500 | 336 | 153 | 248 | 53 | 17 | 67 | 119 | 6 | 11 |
| nix | treesitter | 115 | 500 | 1652 | 190 | 1516 | 58 | 22 | 67 | 9 | 1437 | 10 |
| zig | treesitter | 157 | 500 | 217 | 134 | 158 | 44 | 18 | 63 | 38 | 3 | 8 |
| haskell | treesitter | 525 | 500 | 617 | 160 | 522 | 41 | 13 | 76 | 400 | 5 | 10 |
| vue | treesitter | 475 | 500 | 601 | 239 | 485 | 66 | 8 | 71 | 3 | 337 | 20 |
| sh | treesitter | 201 | 500 | 367 | 228 | 210 | 34 | 20 | 65 | 77 | 7 | 21 |
| zsh | treesitter | 328 | 500 | 373 | 153 | 330 | 41 | 4 | 72 | 190 | 4 | 10 |
| fish | treesitter | 118 | 500 | 180 | 137 | 123 | 46 | 4 | 64 | 6 | 4 | 10 |
| javascript | treesitter | 243 | 500 | 339 | 142 | 232 | 42 | 17 | 74 | 121 | 4 | 10 |
| typescript | treesitter | 354 | 500 | 436 | 182 | 373 | 77 | 5 | 62 | 225 | 3 | 9 |
| cpp | treesitter | 484 | 500 | 545 | 217 | 476 | 75 | 27 | 71 | 373 | 5 | 11 |
| c | treesitter | 169 | 500 | 246 | 203 | 165 | 60 | 3 | 73 | 42 | 6 | 10 |
| scss | treesitter | 130 | 500 | 189 | 279 | 174 | 130 | 15 | 66 | 2 | 2 | 7 |
| sql | treesitter | 272 | 500 | 339 | 188 | 260 | 47 | -1 | 71 | 124 | 8 | 13 |
| cmake | treesitter | 148 | 500 | 241 | 156 | 182 | 41 | 17 | 91 | 37 | 4 | 12 |
| graphql | treesitter | 120 | 500 | 170 | 144 | 140 | 32 | 24 | 77 | 1 | 3 | 7 |
| php | treesitter | 273 | 500 | 336 | 303 | 318 | 67 | 21 | 81 | 136 | 17 | 4 |
| ruby | treesitter | 286 | 500 | 403 | 350 | 343 | 43 | 19 | 103 | 203 | 69 | 15 |
| html | treesitter | 130 | 500 | 239 | 256 | 152 | 43 | 30 | 69 | 2 | 6 | 14 |
| conf | syntax | 130 | 501 | 151 | - | 133 | 17 | 13 | 83 | 0 | 2 | 2 |

<!-- filetypes:end -->

## Against the Markdown-only release

v0.1.0 (mdpreview, Markdown only) against 0.15.0, measured 2026-11-03 at a load of 1.3-1.7 with the same
Neovim, parsers, theme and render-markdown. 100 columns; milliseconds, 40 interleaved runs per command
(minimum and median); a viewport is `--lines 40`, complete output `--all`.

| Document | Mode | v0.1.0 min / median | 0.15.0 min / median |
|---|---|---:|---:|
| 3-line Markdown | viewport | 82 / 111 | 98 / 134 |
| 3-line Markdown | complete | 99 / 109 | 116 / 128 |
| benchmarks/small.md | viewport | 236 / 265 | 254 / 294 |
| benchmarks/small.md | complete | 264 / 326 | 269 / 319 |

On larger documents 0.15.0 is 2-4 times faster (hyperfine medians, 7 runs): medium.md complete 1370 against
662, large.md complete 4649 against 1072, large.md viewport 1427 against 412. Peak memory is the same within
2 MiB (Neovim 17 against 19 MiB on the 3-line file, 65 against 66 MiB on large.md).

Support for other filetypes costs Markdown 16-23 ms of fixed startup, all of it in Python: Neovim's own run
(spawn to exit, traced) is 76-79 ms in both. The parts: compiling the 1,010-line `nvcat` script, which Python
does on every start because a script gets no `.pyc` (7 ms against 2 ms for v0.1.0's 319 lines);
importing tomllib and reading the config (4 ms); json and the filetype tables (2-3 ms). The filetype
detection itself is under 2 ms. None of this is per-filetype work; the config file and the larger CLI would
cost the same in a Markdown-only nvcat.

## Tree-sitter highlighter index

For each drawn line, Neovim's Tree-sitter highlighter (`on_range_impl` in
`runtime/lua/vim/treesitter/highlighter.lua`, 0.12 and later) walks every highlight state in the window, one
per tree. Markdown injects a tree per inline span and per code block, so a 900-line table document has about
2,650 states, and counting the visits on `large.md` showed 0.4% of them touch the line being drawn. This walk
was most of the redraw time on large documents.

`index_highlighter` in `profile.lua` builds, per list of states, the rows each tree covers and the trees in
start order, and narrows the list each call sees to the trees on its rows plus the next tree to start. The
states keep their order, so extmark priorities and the output are unchanged; `tests/highlighter.bats`
compares the output with the index on and off. One behavior differs: the stock loop counts trees above the
line toward the skip-ahead position it returns, so that position is behind the line and Neovim calls again for
the next line. Narrowed, it is the next capture or tree start, so Neovim makes fewer calls.

Reported upstream as [neovim#42675](https://github.com/neovim/neovim/issues/42675). The fix,
[neovim#42735](https://github.com/neovim/neovim/pull/42735) (merged 2026-11-07), keeps the loop over every tree
but stores each root range in its state, so the check per tree allocates nothing, and trees above the line no
longer hold back the skip-ahead position. Applied onto c5641b2 (medians of 5, load 4.1-4.5), on_range time drops
from 2407 to 180 ms on the 600-row table and from 969 to 94 ms on `large.md`. The index still halves on_range on
the table (180 to 95 ms, a render of 853 against 727 ms), and on the other samples it was 9-15% slower overall.
So on a Neovim whose `prepare_highlight_states` sets `root_range`, the patch stays off and reports `not needed`;
`NVCAT_HIGHLIGHT_INDEX=1` forces it, which `benchmarks/highlighter` uses for its indexed mode.

Before the fix the patch depends on private internals: it checks each one, stays off when one is missing, and
reports the reason as `highlight_index` in `--timings`. Rerun `benchmarks/highlighter` after a Neovim upgrade.

<!-- highlighter:start -->

Recorded 2026-12-11T18:14Z by `benchmarks/highlighter` (nvcat 0.40.0, e955ac6-dirty), NVIM v0.14.0-dev-5+ga130e44f5a, load 6.97. Complete renders at 100 columns, medians of 3 runs per mode, the modes alternating. Milliseconds; on_range is the time inside Neovim's per-range highlighter callbacks.

| Document | Lines | Highlight states | on_range calls, stock / indexed | on_range, stock | on_range, indexed | Render, stock | Render, indexed | Change |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| benchmarks/medium.md | 353 | 309 | 624 / 624 | 69 | 70 | 851 | 880 | +3% |
| benchmarks/large.md | 888 | 707 | 1564 / 1564 | 134 | 121 | 1281 | 1274 | -1% |
| benchmarks/code.md | 546 | 125 | 1010 / 1010 | 84 | 79 | 702 | 705 | +0% |
| 600-row table (generated) | 604 | 2,406 | 1207 / 1207 | 225 | 183 | 1612 | 1608 | -0% |

<!-- highlighter:end -->
