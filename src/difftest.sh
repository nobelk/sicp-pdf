#!/usr/bin/env bash

 ######################################################
#                                                      #
#  Differential test harness for the Texinfo to LaTeX  #
#  converters. Runs texi-to-latex.pl (the reference    #
#  oracle) and texi-to-latex.rb on synthetic inputs    #
#  and compares their output byte for byte.            #
#                                                      #
#  Copyleft 2026,                                      #
#  GNU General Public License, version 3.              #
#                                                      #
#  Disclaimer: No warranty. Author is not responsible  #
#  for accidental or deliberate data loss.             #
#  See LICENSE for detailed terms.                     #
#                                                      #
 ######################################################

# Why this exists
# ===============
# The port's primary acceptance test is byte-equality with the Perl converter
# on sicp.texi. That check is strong but structurally blind: it can only
# exercise code paths the book actually reaches. All 87 @image calls in
# sicp.texi carry exactly five comma-separated fields, for instance, so the
# short-field branch of image() never executes and the byte-diff can say
# nothing about it.
#
# This harness covers the gap. Each case below drives both converters with an
# input sicp.texi never produces, and compares the results.
#
# Usage:  ./difftest.sh          (run from anywhere; exits non-zero on failure)
#
# Requires perl, ruby, and texi-to-latex.pl. Deleting the Perl oracle disables
# this harness -- that is the main argument for keeping it in the tree.

set -u

SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PL="$SRC/texi-to-latex.pl"
RB="$SRC/texi-to-latex.rb"

for f in "$PL" "$RB"; do
  [ -r "$f" ] || { echo "difftest: cannot read $f" >&2; exit 2; }
done
command -v ruby >/dev/null || { echo "difftest: ruby not found" >&2; exit 2; }
command -v perl >/dev/null || { echo "difftest: perl not found" >&2; exit 2; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK" || exit 2

# Both converters prepend preamble.tex and append postamble.tex from the
# working directory. Empty stubs keep the comparison to converter output only.
: > preamble.tex
: > postamble.tex

if [ -t 1 ]; then
  GREEN=$'\033[32m'; RED=$'\033[31m'; YELLOW=$'\033[33m'; OFF=$'\033[0m'
else
  GREEN=''; RED=''; YELLOW=''; OFF=''
fi

pass=0; fail=0; xfail=0

# run_case <description> <texinfo input> -- outputs must be identical.
run_case() {
  local name="$1"
  printf '%s' "$2" > in.texi
  perl "$PL" -o perl.out in.texi >/dev/null 2>perl.err
  ruby "$RB" -o ruby.out in.texi >/dev/null 2>ruby.err
  local rstat=$?
  if [ $rstat -ne 0 ]; then
    printf '  %sFAIL%s %s (ruby exited %d)\n' "$RED" "$OFF" "$name" $rstat
    sed 's/^/        /' ruby.err | head -3
    fail=$((fail+1))
  elif cmp -s perl.out ruby.out; then
    printf '  %sPASS%s %s\n' "$GREEN" "$OFF" "$name"
    pass=$((pass+1))
  else
    printf '  %sFAIL%s %s\n' "$RED" "$OFF" "$name"
    printf '        perl: %s\n' "$(head -c 220 perl.out | tr '\n' '~')"
    printf '        ruby: %s\n' "$(head -c 220 ruby.out | tr '\n' '~')"
    fail=$((fail+1))
  fi
}

# xrun_case <description> <texinfo input> -- a known, deliberate divergence.
#
# Perl's capture variables are dynamically scoped, so before any match inside
# figure() succeeds they still hold the caller's -- transform()'s @end-block
# match, whose group 1 is the whole @float body. A malformed @float therefore
# makes Perl splice leaked, unrelated capture state into the label and
# ascii-art slots. That is uninitialized-variable garbage rather than
# behaviour worth reproducing, so the port emits empty components instead.
# What is required here is only that Ruby does not crash; differing output is
# the expected result. Every @float in sicp.texi carries both an @anchor and
# an @ifinfo, so none of this is reachable from the real input.
xrun_case() {
  local name="$1"
  printf '%s' "$2" > in.texi
  perl "$PL" -o perl.out in.texi >/dev/null 2>perl.err
  ruby "$RB" -o ruby.out in.texi >/dev/null 2>ruby.err
  local rstat=$?
  if [ $rstat -ne 0 ]; then
    printf '  %sFAIL%s %s (ruby crashed; it must degrade, not raise)\n' "$RED" "$OFF" "$name"
    fail=$((fail+1))
  elif cmp -s perl.out ruby.out; then
    printf '  %sPASS%s %s (unexpectedly identical)\n' "$GREEN" "$OFF" "$name"
    pass=$((pass+1))
  else
    printf '  %sXFAIL%s %s (documented divergence, no crash)\n' "$YELLOW" "$OFF" "$name"
    xfail=$((xfail+1))
  fi
}

echo "--- image(): field-count and truthiness paths ---"
# sicp.texi only ever supplies five fields, so everything below is uncovered
# by the byte-diff. Perl's split drops trailing empty fields, leaving $ext
# undef; Perl also treats '' and '0' as false when picking width over height.
run_case "image, 5 fields (the only shape in sicp.texi)" '@image{fig/a,44mm,,,.pdf}'
run_case "image, 4 fields -> ext undef"                  '@image{fig/a,44mm,,alt}'
run_case "image, 3 fields"                               '@image{fig/a,44mm,}'
run_case "image, 2 fields"                               '@image{fig/a,44mm}'
run_case "image, 1 field -> width AND ext undef"         '@image{fig/a}'
run_case "image, empty width, height set"                '@image{fig/a,,30mm,,.pdf}'
run_case "image, width literally 0 (Perl false!)"        '@image{fig/a,0,30mm,,.pdf}'
run_case "image, trailing empty fields"                  '@image{fig/a,,,,}'

echo "--- value() / setvalue() ---"
run_case "value of unset variable"                       '@value{nosuchvar}'
run_case "set then value"                                '@set foo Bar Baz
@value{foo}'
run_case "malformed set (no value)"                      '@set lonely
'
run_case "set value starting with non-word"              '@set k -dash
@value{k}'
run_case "set variable named 0"                          '@set 0 zero
'

echo "--- url() / node() ---"
run_case "url with no comma -> name=link"                '@url{http://x.y}'
run_case "url with name"                                 '@url{http://x.y, Label}'
run_case "url with three fields"                         '@url{http://x.y, A, B}'
run_case "url empty"                                     '@url{}'
run_case "node with no comma"                            '@node Top
'
run_case "node starting with digit"                      '@node 1.2 Thing, Next
'
run_case "node empty line"                               '@node
'

echo "--- itemize() / enumerate(): unguarded-match paths ---"
# Both generators match without checking the result, so a body with no newline
# leaves the captures undef in Perl and nil in Ruby.
run_case "itemize normal"                                '@itemize @bullet
@item one
@end itemize'
run_case "itemize custom label"                          '@itemize @minus
@item one
@end itemize'
run_case "itemize NO newline in body (match fails)"      '@itemize @bullet@end itemize'
run_case "itemize empty body"                            '@itemize
@end itemize'
run_case "enumerate default"                             '@enumerate
@item a
@end enumerate'
run_case "enumerate label 1"                             '@enumerate 1
@item a
@end enumerate'
run_case "enumerate label a"                             '@enumerate a
@item a
@end enumerate'
run_case "enumerate label 0 (Perl false!)"               '@enumerate 0
@item a
@end enumerate'
run_case "enumerate NO newline (match fails)"            '@enumerate a@end enumerate'

echo "--- figure(): implicit match-state aliasing ---"
# figure() reads Perl's implicit $+[0] across statements, and the offset it
# picks up may belong to a different string than the one it indexes into.
run_case "float full: anchor+ifinfo+image+caption"       '@float
@anchor{Figure 1.1}
@ifinfo
art
@end ifinfo
@image{fig/a,44mm,,,.pdf}
@caption{Short cap.}
@end float'
run_case "float with @example (alt coord space!)"        '@float
@anchor{Figure 1.2}
@ifinfo
@example
ex art
@end example
@end ifinfo
@caption{Short cap.}
@end float'
run_case "float, no @image"                              '@float
@anchor{Figure 1.3}
@ifinfo
art
@end ifinfo
@caption{Short cap.}
@end float'
run_case "float with explicit placement"                 '@float[tbp]
@anchor{Figure 1.4}
@ifinfo
art
@end ifinfo
@caption{Short cap.}
@end float'
run_case "float long caption (>=69 -> quote env)"        '@float
@anchor{Figure 1.5}
@ifinfo
art
@end ifinfo
@caption{This caption is deliberately longer than sixty-nine characters in total length.}
@end float'
run_case "float caption with @short suffix"              '@float
@anchor{Figure 1.6}
@ifinfo
art
@end ifinfo
@caption{This caption is deliberately longer than sixty-nine characters overall.@short}
@end float'

echo "--- braces matcher: Perl /m start-of-line fallback ---"
# $braces carries /m, so its leading ^ can match at the start of any later
# line, not just at the cursor. Never fires on sicp.texi, but it is reproduced.
run_case "@dots with braces"                             '@dots{} tail'
run_case "@dots NO braces, later line opens with brace"  '@dots no brace here
{later}
tail'
run_case "@code NO braces, later line opens with brace"  '@code
{later}
tail'
run_case "nested braces"                                 '@code{a@code{b}c}'
run_case "deeply nested braces"                          '@emph{a@emph{b@emph{c}d}e}'

echo "--- code env dash rewriting + scheme toggle ---"
run_case "code with inner dash"                          '@code{car-cdr}'
run_case "code with leading/trailing dash"               '@code{-x- y}'
run_case "lisp with markup inside (toggle)"              '@lisp
(define @var{x} 1)
@end lisp'
run_case "smalllisp toggle"                              '@smalllisp
(f @var{y})
@end smalllisp'
run_case "footnote containing lisp"                      '@footnote{@lisp
(f)
@end lisp}'

echo "--- encoding / high bytes ---"
# The Perl script has no 'use utf8' and works on bytes; the port uses
# binread/binwrite so that Ruby agrees regardless of the ambient locale.
run_case "utf8 greek passthrough"                        'alpha: λ and arrow ->'
run_case "at-sign before high byte (\\w semantics)"      '@é tail'
run_case "high byte inside braces"                       '@emph{café}'
run_case "high byte in code env dash rule"               '@code{café-x}'

echo "--- misc tag shapes ---"
run_case "percent and dollar"                            '100% of $5'
run_case "unknown tag passes through"                    '@nosuchtag{x}'
run_case "at-escapes"                                    '@@ @{ @} @* @- @/ @| @, @^ @" @`'
run_case "sp with unit"                                  '@sp 3
'
run_case "unnumbered"                                    '@unnumbered Preface
'
run_case "ref numeric -> Section prefix"                 '@ref{1.2}'
run_case "ref non-numeric"                               '@ref{Figure 1.1}'
run_case "empty input"                                   ''
run_case "no tags at all"                                'plain text only'
run_case "trailing tag at EOF"                           'text @'
run_case "chapter line trailing spaces"                  '@chapter  Title Here
'

echo "--- figure(): missing-component paths ---"
xrun_case "float, no @anchor"                            '@float
@ifinfo
art
@end ifinfo
@caption{Cap.}
@end float'
# With a [placement] present, Perl's $1 holds 'tbp' when the @anchor match
# fails, so the placement string becomes the label. Faithfully reproduced.
run_case "float[tbp], no @anchor (label becomes tbp!)"   '@float[tbp]
@ifinfo
art
@end ifinfo
@caption{Cap.}
@end float'
run_case "float, no @ifinfo"                             '@float
@anchor{Figure 9.1}
@caption{Cap.}
@end float'
run_case "float, no @caption"                            '@float
@anchor{Figure 9.2}
@ifinfo
art
@end ifinfo
@end float'
xrun_case "float, totally empty"                         '@float
@end float'
xrun_case "float, only @image"                           '@float
@image{f,1mm,,,.pdf}
@end float'

echo
echo "=== $pass passed, $fail failed, $xfail expected-divergence ==="
[ $fail -eq 0 ]
