# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Not a software project — a **document build pipeline** that typesets *Structure and Interpretation of
Computer Programs* into `sicp.pdf`. The "code" is a Texinfo→LaTeX converter plus supporting scripts;
the payload is `src/sicp.texi` (~1.5 MB, the entire book).

Repo root `sicp.pdf` is committed as a **git-lfs pointer file**, but this clone has **no
`.gitattributes`**, so nothing is actually LFS-tracked here: `git check-attr filter -- sicp.pdf`
reports `unspecified` and `git lfs pull` is a no-op. `make` overwrites the pointer with the freshly
built ~4-7 MB binary, and without a filter configured a commit would store that blob **directly in
git history**. Check before staging it. To fetch the published PDF for comparison, query the LFS
batch API for the pointer's `oid` (the object is served from both this fork and `sarabander/sicp-pdf`).

## Build

All commands run from `src/`, not the repo root:

```bash
cd src
make            # full build: sicp.texi -> sicp.tex -> sicp.pdf, then moves sicp.pdf to repo root
make clean      # latexmk -CA: removes aux files AND src/sicp.pdf (root copy survives)
make clean-all  # also removes generated .tex files and every SVG-derived PDF
./survey.rb sicp.texi   # report frequency of each Texinfo command in the source
./difftest.sh           # converter output: Ruby port vs Perl oracle, synthetic inputs
./clitest.sh            # option parsing and output-filename derivation

# the reusable-style demo, deliberately NOT a make target:
xelatex example && makeindex example && xelatex example
```

No linters or CI. The two `*test.sh` harnesses are the only automated checks; beyond them,
verification means: does it compile, and does the PDF look right.

External prerequisites (build fails without them):
- **XeLaTeX + latexmk** from a reasonably complete TeX Live.
- **Inkscape** to rasterize `fig/*/*.svg` → PDF.
- **OpenType fonts installed system-wide**: Inconsolata LGC, Linux Libertine O, Linux Biolinum O.
  Not bundled with MacTeX — see README for download links; drop the `.otf` files in `/Library/Fonts`.

Known build failures:
- `LaTeX Error: Too many unprocessed floats` — newer font metrics changed figure sizes. Fix by
  bumping `textwidth`/`textheight` in the `geometry` block of `preamble.tex` (~line 70) by a mm or so.
  Not currently triggered: a full build on TeX Live 2025 succeeds untouched.

Two long-standing Makefile defects were fixed in the `ruby-port` branch; both will reappear in any
older checkout:
- The Inkscape rule used **0.x** flags (`-f` input, `-C` = `--export-area-page`, `-A` = output path)
  and died on 1.x with `Unknown option -f`, producing no output for all 87 conversions.
- The recipes joined commands with `;`, so `mv sicp.pdf ..` ran even when `latexmk` failed and, being
  last, supplied the recipe's exit status — a broken build reported success whenever a stale
  `sicp.pdf` was present. Now `&&`. Verified: a deliberate `\undefinedcontrolsequence` makes `make`
  exit 0 under `;` and 2 under `&&`.

Even so, prefer checking `sicp.log` (`Missing character`, `undefined references`, `Rerun to get`)
over trusting `make`'s exit status alone.

## Testing the converter

Three layers, in decreasing strength:

1. **Byte-equality on the real book** — the primary acceptance test:
   ```bash
   ./texi-to-latex.pl -o /tmp/a.tex sicp.texi && ruby ./texi-to-latex.rb -o /tmp/b.tex sicp.texi
   cmp /tmp/a.tex /tmp/b.tex
   ```
   Run it under both `LC_ALL=C` and a UTF-8 locale, and ideally under two Ruby versions — locale and
   regex-engine differences are exactly the kind of bug this catches.
2. **`./difftest.sh`** — covers what layer 1 structurally cannot. Byte-equality on `sicp.texi` only
   exercises paths the book reaches; e.g. all 87 `@image` calls carry five fields, so the
   short-field branch never runs. Currently 63 pass, 0 fail, 3 expected divergences.
3. **`./clitest.sh`** — option parsing and output-filename derivation, which the Makefile never
   exercises because it passes no options.

The three `XFAIL`s in `difftest.sh` are deliberate and documented in both scripts: on a malformed
`@float` (no `[placement]` *and* no `@anchor`), Perl's dynamically-scoped capture variables still
hold the caller's match, so it splices leaked, unrelated state into the label. The port emits empty
components instead. The requirement there is only that Ruby not crash. Unreachable from `sicp.texi`.

Both harnesses need `texi-to-latex.pl`. **Deleting the Perl script disables them** — that is the
main reason it is still in the tree.

## Build graph

```
sicp.texi ─┐
preamble.tex ├─ texi-to-latex.rb ─→ sicp.tex ─┐
postamble.tex ┘                               │
ex-fig-ref.pl ─→ exercises.tex, figures.tex ──┼─ latexmk/xelatex ─→ sicp.pdf ─→ ../sicp.pdf
fig/*/*.svg, coverpage.svg ─ inkscape ─→ *.pdf┘
```

`sicp.tex`, `exercises.tex`, `figures.tex`, `coverpage.pdf`, `example.pdf`, and all `fig/**/Fig*.pdf`
are **generated and gitignored**. Never hand-edit them — every `make` overwrites `sicp.tex`
wholesale. Edit `sicp.texi` (content) or `preamble.tex` (style) instead.

`sicp-style.tex` and `example.tex` sit outside this graph entirely: nothing in `make` reads or
produces them, and the book does not depend on them. They are a standalone path for reusing the
design in some other document.

## `sicp.texi` is a Texinfo/LaTeX hybrid

The converter is a *filter*: it rewrites only the `@tags` it knows about and passes everything else
through verbatim. That's why raw LaTeX appears inline in the `.texi` and survives to the output:

```texinfo
\lettrine[lhang=0.17]{``T}{he Structure and Interpretation...} is the entry-level
```

Consequences when editing:
- Adding LaTeX directly to `sicp.texi` works and is the intended workflow for anything Texinfo can't
  express. This keeps `sicp.texi` and `sicp.tex` in sync with one source of truth.
- Figures are wrapped in `@float` and carry **two renderings**: an `@ifinfo` ASCII-art block (turned
  into a LaTeX `comment` environment, i.e. dropped from the PDF) and an `@iftex` block with the real
  `@image`. Both must stay consistent if a figure changes.
- `@image{fig/chap1/Fig1.2,44mm,,,.pdf}` args are `file, width, height, alt, extension` — the
  extension is a *separate* trailing field, and the referenced `.pdf` is generated from the sibling
  `.svg`. To change a figure, edit the SVG.
- A `@caption` shorter than 69 chars (or explicitly suffixed `@short`) is set as a centered paragraph;
  longer ones go into a `quote` environment. Appending `@short` forces the compact form.

## `texi-to-latex.rb` — how to extend it

Purpose-built for `sicp.texi`; it is not a general Texinfo converter. Architecture:

- `SYNTAX` (around line 300) is the whole language definition: `'@tag' => [ <arg-matcher regex>,
  <generator lambda> ]`. Tags are grouped by the five argument shapes — no-arg (`VOID`), braced
  (`BRACES`, recursive so nesting works), rest-of-line (`LINE`), whitespace (`SPACE`/`EMPTY`), and
  block (`end_block('tagname')`, matching up to `@end tagname`).
- `transform(string, env)` walks the input, and generator lambdas call `transform` recursively on
  their arguments — so `env` carries the enclosing context down. Several generators branch on it:
  `@var` inside `scheme` gets `\dark`, `@scheme` inside `footnote` becomes `smallscheme`, `@label`
  inside `figure`/`heading` gains a `\phantomsection`.
- **Adding support for a new Texinfo tag = adding one `SYNTAX` row.** Reuse the existing generator
  helpers (`bounce`, `glue`, `enclose`, `unnumbered`) before writing a new closure.
- Unrecognized tags are emitted unchanged rather than erroring — so a missing table entry shows up as
  literal `@foo` in the PDF, not a build failure. Run `./survey.rb sicp.texi` and diff against
  `SYNTAX` to find gaps. To check the *output* instead: the converter currently leaves exactly three
  `@word` tokens in the generated `sicp.tex` — `@set`, `@direntry`, `@dircategory` — and all three are
  benign, sitting inside `\code{}` in prose that discusses Texinfo tags. A fourth survivor means a
  `SYNTAX` entry was dropped:
  ```bash
  grep -oE '@[a-zA-Z]+' sicp.tex | sort | uniq -c
  ```
- **Every argument matcher is `\G`-anchored.** Ruby's `match(str, pos)` searches *forward*, and
  neither `^` nor `\A` pins to `pos`; the Perl original got cursor-anchoring for free by matching
  against `substr($in, $ptr)`. Drop a `\G` and nothing crashes — the converter silently swallows text
  by capturing the next construct's braces. `TEXI_TAG` is unanchored on purpose.
- **I/O is `binread`/`binwrite`.** The Perl script has no `use utf8`, so it works on bytes; ASCII-8BIT
  gives Ruby identical semantics and keeps `MatchData` offsets in the same coordinate space
  regardless of locale. Keep every regexp literal ASCII-only.
- **`texi-to-latex.pl` is retained as a reference oracle.** The port's acceptance test is
  byte-equality with it: `./texi-to-latex.pl -o /tmp/a.tex sicp.texi && ruby ./texi-to-latex.rb -o
  /tmp/b.tex sicp.texi && cmp /tmp/a.tex /tmp/b.tex`. Re-run that after any change to the converter,
  under both `LC_ALL=C` and a UTF-8 locale. The port is deliberately bug-for-bug compatible — do not
  "fix" its quirks, or the diff stops distinguishing a fix from a regression.
- **The `~` sentinel**: `TEXTRIGGER = '~'` wraps generated LaTeX inside Scheme listings, pairing with
  `escapechar=~` in `preamble.tex`'s `\lstset`. It is how markup escapes `lstlisting` verbatim mode.
  Changing one without the other silently corrupts every code block. Note the asymmetry with
  `sicp-style.tex`, which drops `escapechar` on purpose: it is required in `preamble.tex` because the
  converter emits the sentinel, and harmful in a general-purpose style because it makes a literal `~`
  in someone's prose switch into LaTeX mode. Do not "reconcile" the two.

## `ex-fig-ref.pl` — hardcoded counts

Generates the exercise and figure cross-reference index tables. The per-chapter counts
(`%ex_per_chap`, `%fig_per_chap`) are **hardcoded literals at the top of the script**. Adding or
removing an exercise or figure in `sicp.texi` requires updating these by hand, or the index will link
to nonexistent labels (`\hyperref[Exercise 2.98]`).

## Styling

`preamble.tex` holds all configuration and is prepended to the generated `sicp.tex`. Notable:

- **Declaration order in the font block is load-bearing** — the `\defaultfontfeatures` /
  `\setmonofont` sequence is what keeps quotes straight (not curly) in verbatim Scheme, so the code
  stays copy-pasteable into a REPL. Don't reorder it.
- Page geometry targets small tablets (148×197 mm), not letter/A4.
- Scheme syntax highlighting is a `listings` config with explicit keyword/builtin lists; the quoted
  variants (`'lambda`, `'define`, …) are listed separately so quoted symbols aren't highlighted as
  keywords.
- `sicp-style.tex` is `preamble.tex` repackaged for reuse in a non-SICP book, and is **generated** —
  the font block, colours, math-delimiter fix, drop-cap settings, heading formats and Scheme keyword
  list are copied verbatim so the two cannot drift. Change those in `preamble.tex` and regenerate;
  do not hand-edit. It differs deliberately: no `\documentclass`/`\begin{document}`, the global
  `\lstset` becomes `\lstdefinestyle{scheme}` so Scheme highlighting no longer leaks into every
  listing, `escapechar=~` is dropped, and title/author/geometry/language are parameterised with
  `\providecommand`. `example.tex` demonstrates it; build with
  `xelatex example && makeindex example && xelatex example`.
- `sicp.mst` is a makeindex style file (index heading format, `\dotfill` leaders) that is **not
  wired up** — nothing references it. `preamble.tex:237` calls plain `\makeindex` with no `imakeidx`
  options, and latexmk's default `makeindex %O -o %D %S` passes no `-s`. The index is therefore built
  with default styling, and editing `sicp.mst` has no effect. Enabling it
  (`\makeindex[options=-s sicp.mst]`) would change the rendered index — treat as a content change.

## Licensing split

Content (`sicp.texi`, `sicp.pdf`, `src/fig` diagrams) is CC BY-SA 4.0. The scripts
(`texi-to-latex.rb`, `texi-to-latex.pl`, `ex-fig-ref.pl`, `survey.rb`, `difftest.sh`,
`clitest.sh`) are GPL v3. Keep the headers intact when editing.

**Unresolved:** the README lists neither `preamble.tex` nor `postamble.tex` under either licence,
and `sicp-style.tex` derives from `preamble.tex`. Its header therefore records provenance but claims
no licence. Do not assign one to it unilaterally — the upstream question has to be settled first.
