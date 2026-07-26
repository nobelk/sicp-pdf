#!/usr/bin/env bash

 ######################################################
#                                                      #
#  Differential test of command-line handling for the  #
#  Texinfo to LaTeX converters. Checks that            #
#  texi-to-latex.rb parses options and derives the     #
#  output filename exactly as texi-to-latex.pl does.   #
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
# The Makefile invokes the converter with no options at all, so none of this
# is covered by the byte-diff on sicp.texi. The Perl script uses Getopt::Std's
# getopt('o'), whose character-cluster parsing is surprising: only 'o' takes a
# value, every other letter is a boolean flag that is consumed and discarded,
# and the remainder of a cluster is re-scanned. So '-xoout' sets the output to
# 'out', and even '--foo' parses as the cluster -, f, o and sets it to 'o'.
#
# Output-filename derivation has its own quirks: the suffix pattern's '.' is
# unescaped and matches any character, Perl's '$' means end-of-string or just
# before a final newline, and a filename of '0' is false in Perl and so counts
# as no filename at all.
#
# Each case runs both converters in a clean directory and compares which file
# each one produced.
#
# Usage:  ./clitest.sh           (run from anywhere; exits non-zero on failure)

set -u

SRC=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PL="$SRC/texi-to-latex.pl"
RB="$SRC/texi-to-latex.rb"

for f in "$PL" "$RB"; do
  [ -r "$f" ] || { echo "clitest: cannot read $f" >&2; exit 2; }
done
command -v ruby >/dev/null || { echo "clitest: ruby not found" >&2; exit 2; }
command -v perl >/dev/null || { echo "clitest: perl not found" >&2; exit 2; }

ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT"' EXIT

if [ -t 1 ]; then
  GREEN=$'\033[32m'; RED=$'\033[31m'; OFF=$'\033[0m'
else
  GREEN=''; RED=''; OFF=''
fi

# Files present before the converter runs; anything else is its output.
FIXTURES='^(preamble\.tex|postamble\.tex|in\.texi|0)$'

setup() {
  rm -rf "$1"; mkdir -p "$1"; cd "$1" || exit 2
  : > preamble.tex
  : > postamble.tex
  printf 'hi\n' > in.texi
  printf 'hi\n' > 0      # a filename Perl considers false
}

produced() { ls -A | grep -vE "$FIXTURES" | sort | tr '\n' ' '; }

pass=0; fail=0

# cli <description> [args...] -- both sides must write the same file.
cli() {
  local desc="$1"; shift
  setup "$ROOT/perl"
  perl "$PL" "$@" >/dev/null 2>&1
  local p; p=$(produced)
  setup "$ROOT/ruby"
  ruby "$RB" "$@" >/dev/null 2>&1
  local r; r=$(produced)
  if [ "$p" = "$r" ]; then
    printf '  %sPASS%s %-26s -> [%s]\n' "$GREEN" "$OFF" "$desc" "$p"
    pass=$((pass+1))
  else
    printf '  %sFAIL%s %-26s perl=[%s] ruby=[%s]\n' "$RED" "$OFF" "$desc" "$p" "$r"
    fail=$((fail+1))
  fi
}

echo "--- option parsing (Getopt::Std cluster semantics) ---"
cli "-o out in.texi"      -o out in.texi
cli "-oout in.texi"       -oout in.texi
cli "-xo out in.texi"     -xo out in.texi
cli "-xoout in.texi"      -xoout in.texi
cli "--foo in.texi"       --foo in.texi
cli "-o=out in.texi"      -o=out in.texi
cli "-x -o out in.texi"   -x -o out in.texi
cli "-x -- in.texi"       -x -- in.texi
cli "plain in.texi"       in.texi

echo "--- output-name derivation / truthiness ---"
cli "filename '0'"        0
cli "no args"

echo
echo "=== $pass passed, $fail failed ==="
[ $fail -eq 0 ]
