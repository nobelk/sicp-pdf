#!/usr/bin/env ruby

 ######################################################
#                                                      #
#  Texinfo to LaTeX conversion script tailored to      #
#  handle the sicp.texi source. Does not work with     #
#  other Texinfo files, needs to be extended for       #
#  general utility.                                    #
#                                                      #
#  Copyleft 2013, 2015 Andres Raba,                    #
#  Ruby port 2026.                                     #
#  GNU General Public License, version 3.              #
#                                                      #
#  Disclaimer: No warranty. Author is not responsible  #
#  for accidental or deliberate data loss.             #
#  Please make backups before using this software.     #
#  See LICENSE for detailed terms.                     #
#                                                      #
 ######################################################

# Port of texi-to-latex.pl. Deliberately bug-for-bug compatible with it: the
# acceptance test is that both produce byte-identical output for sicp.texi.
# Where the Perl original is quirky, the quirk is reproduced and commented
# rather than fixed. Pure stdlib, no gems.
#
# All I/O is binary (File.binread / File.binwrite). The Perl script has no
# 'use utf8' and no I/O layers, so it works on raw bytes and its substr offsets
# are byte offsets. Reading as ASCII-8BIT gives Ruby the same byte semantics
# and keeps MatchData offsets in the same coordinate space, independent of the
# ambient locale. Every regexp literal below is ASCII-only so that it stays
# compatible with ASCII-8BIT subject strings.

# Sentinel to trigger Latex mode in code listings:
TEXTRIGGER = '~'.freeze

# Hashmap for variables assigned with @set
VALUES = {}

# Perl scalar truth: undef, the empty string and the string '0' are all false.
# Ruby would treat '' and '0' as truthy, so the distinction has to be explicit.
def truthy?(value)
  !(value.nil? || value.empty? || value == '0')
end

# Regular expressions for parsing Texinfo source
# ===============================================
#
# Anchoring note. The driver needs two different matching semantics:
#
#   * Finding the next tag scans forward from the cursor.  Ruby's
#     Regexp#match(str, pos) already searches ahead, so TEXI_TAG carries no
#     anchor -- matching Perl's `substr($in, $ptr) =~ $texi_tag`.
#
#   * Matching a tag's argument must begin at the cursor.  Ruby's match(str,
#     pos) searches ahead and neither ^ nor \A matches at pos, so every
#     argument matcher below begins with \G, which pins the match to pos.
#     Perl got this for free because it matched against a fresh substring.
#
# Getting that backwards fails silently: the converter would capture the *next*
# construct's braces whenever a tag legitimately has no argument.
#
# Flag note. Perl's /s (dot matches newline) is Ruby's /m; Perl's /m (^ and $
# as line anchors) is Ruby's default. So Perl /xms becomes Ruby /m here.

# Match tag like @var or @*. Or match $ or %.
TEXI_TAG = /
    (?<tag>         # start of named capture
      @             #   literal @-sign
      (?:           #   followed by one of:
        \w+         #     at least one word character
        |           #     ... or ...
        \W          #     one non-word-char
      )             #   end of non-capturing group
      |             #   ... or ...
      [$%]          #   dollar or percent sign
    )               # end of named capture
/x

# Zero width match.
VOID = /\G/

# Swallow space.
SPACE = /\G[ \t]+/

# Swallow space and newline.
EMPTY = /\G\s*\n/

# Consume everything until end of line.
LINE = /\G[ \t]*(?<arg>.*?)[ \t]*$/

# Match nested braces. Adapted from 'perldoc perl5100delta'.
#
# The Perl original is qr/^ ( \{ (?<arg> (?: [^{}]+ | (?1) )* ) \} ) /mx.  Its
# /m flag means the leading ^ matches at the start of *any* line, not only at
# the cursor -- so when a braces-taking tag is not actually followed by '{',
# Perl scans ahead and can latch onto a '{' that opens a later line.  That is
# almost certainly unintended, but it is the behaviour being ported, so the
# alternation below reproduces it exactly: \G covers the cursor, the lookbehind
# covers every subsequent start-of-line.  Perl's recursive (?1) becomes Ruby's
# named subexpression call \g<all>.
BRACES = /
    (?:\G|(?<=\n))  # at the cursor, or at the start of a later line
    (?<all>         # start of capture group 'all'  <----------.
      \{            #   opening brace                          |
        (?<arg>     #     start of named capture               |
          (?:       #       match one of:                      |
            [^{}]+  #         one or more non-braces           |
            |       #         ... or ...                       |
            \g<all> #         the whole structure again -------'
          )*        #       zero or more times
        )           #     end of named capture
      \}            #   closing brace
    )               # end of capture group 'all'
/x

# Match everything until '@end <tag>'
#
# The Perl original also carries /m, but here it makes no difference: the
# pos-0 attempt succeeds whenever '@end <tag>' occurs anywhere ahead (.*? under
# /s can cross anything), and fails only when it occurs nowhere -- in which
# case no later ^ position could succeed either.  So \G is exactly equivalent.
def end_block(tag)
  /
     \G             # at the cursor
     (?<arg>        # start of named capture
       .*?          #   anything zero or more times
     )              # end of named capture
     @end\s+#{tag}  # '@end', some space, and given <tag>
  /xm
end

# Functions for generating LaTeX markup fragments
# ================================================

def bounce(str) # just bounce back the given string
  lambda do |_arg = nil, _env = ''|
    str
  end
end

def setvalue # write value to VALUES
  lambda do |arg, _env = ''|
    match = /(\w+)[ \t]+(\w.*)/.match(arg.to_s)
    variable, value = match ? [match[1], match[2]] : [nil, nil]
    if truthy?(variable) && truthy?(value)
      VALUES[variable] = value
    else
      print "Warning: incomplete '@set' command. "
      print "Expected: '@set <variable> <value>'.\n"
    end
    ''
  end
end

def value # retrieve value from VALUES
  lambda do |arg, _env = ''|
    # Perl returns undef for an unset variable and interpolates it as ''.
    VALUES[arg].to_s
  end
end

def caption # just expose the argument inside @caption{}
  lambda do |arg, _env = ''|
    transform(arg, 'caption')
  end
end

def glue(tag, unit = '') # glue the tag on embraced arg
  lambda do |arg, env = ''|
    env = '' if env.nil?
    color = ''
    if tag == 'var' && env == 'scheme'
      color = "\\dark " # an alias defined in the preamble
    end
    inner = transform(arg, tag)
    linktype = '' # prefix numerical links with 'Section':
    if tag == 'link' && inner =~ /\A\d/
      linktype = 'Section '
    end
    phantom = '' # fix labels inside figure environment:
    if (env == 'figure' || env == 'heading') && tag == 'label'
      phantom = '\\phantomsection'
    end
    "#{phantom}\\#{tag}{#{color}#{linktype}#{inner}#{unit}}"
  end
end

def unnumbered(tag) # chapters and sections without a number
  lambda do |arg, _env = ''|
    heading = glue(tag).call(arg)
    sectype = tag.sub('*', '') # section type (chapter, section, etc.)
    inner = transform(arg)
    "#{heading}\n\\addcontentsline{toc}{#{sectype}}{#{inner}}"
  end
end

def enclose(tag, option = '') # enclose the arg in 'begin .. end' environment
  lambda do |arg, env = ''|
    env = '' if env.nil?
    inner = transform(arg, tag)
    prefix = ''
    if env == 'footnote' && tag == 'scheme'
      prefix = 'small'
    end
    "\\begin{#{prefix}#{tag}}#{option}#{inner}\\end{#{prefix}#{tag}}"
  end
end

def inlinemath
  lambda do |arg, env = ''|
    env = '' if env.nil?
    color = ''
    if env == 'scheme'
      color = "\\dark " # an alias defined in the preamble
    end
    "\\( #{color}#{arg} \\)"
  end
end

def displaymath
  lambda do |arg, _env = ''|
    arg
  end
end

def url
  lambda do |arg, _env = ''|
    inner = transform(arg, 'url')
    link, name = inner.split(/\s*,\s*/)
    name = link if name.nil?
    "\\href{#{link}}{#{name}}"
  end
end

def node # extract first part of arg and make label out of it
  lambda do |arg, _env = ''|
    label = arg.to_s.split(',')[0].to_s
    label = label.sub(/\A(\d)/) { "Section #{Regexp.last_match(1)}" } # prefix 'Section'
    "\\label{#{label}}"
  end
end

def itemize
  lambda do |arg, _env = ''|
    inner = transform(arg, 'itemize')
    match = /\A(?<label>.*?)\n(?<items>.*$)/m.match(inner)
    label, items = match ? [match[:label], match[:items]] : [nil, nil]
    label = label.to_s.gsub(/\s/, '') # delete whitespace
    if truthy?(label) && label != '\\bullet'
      items = items.gsub(/\\item/) { "\\item[#{label}]" }
    end
    "\\begin{itemize}\n#{items}\\end{itemize}"
  end
end

def enumerate
  lambda do |arg, _env = ''|
    inner = transform(arg, 'enumerate')
    match = /\A(?<label>.*?)\n(?<items>.*$)/m.match(inner)
    label, items = match ? [match[:label], match[:items]] : [nil, nil]
    # Perl: s/^\s*(.*)\s*$/$1/g -- no /m, so ^ is \A and $ is end-of-string or
    # just before a final newline; the /g can only fire once because ^ cannot
    # rematch away from position 0.
    label = label.to_s.sub(/\A\s*(.*)\s*(?=\n?\z)/) { Regexp.last_match(1) }
    if truthy?(label) && label != '1'
      label = '[' + label + ']'
    else
      label = ''
    end
    "\\begin{enumerate}#{label}\n#{items}\\end{enumerate}"
  end
end

def figure # scrape the arg for figure components
  lambda do |arg, _env = ''|
    # Perl's $1 and $+[0] are implicit state carried across statements: a
    # *failed* match leaves the previous successful match's captures in place.
    # `last_match` models that explicitly -- it is only reassigned on success.
    #
    # KNOWN, DELIBERATE DIVERGENCE.  Perl's capture variables are dynamically
    # scoped, so before *any* match here succeeds they still hold the caller's
    # -- that is, transform()'s @end-block match, whose group 1 is the entire
    # @float body.  A malformed float (no [placement] and no @anchor) therefore
    # makes Perl splice leaked, unrelated capture state into the label and
    # ascii-art slots.  That is uninitialized-variable garbage, not behaviour
    # worth reproducing: emulating it would mean threading a mutable global
    # match state through the whole recursion.  Instead the accessors below are
    # nil-safe, so such a float yields empty components rather than either a
    # crash or garbage.  Every @float in sicp.texi carries both an @anchor and
    # an @ifinfo, so this path is unreachable from the real input and the
    # byte-diff is unaffected.
    last_match = nil
    group1 = lambda { last_match && last_match[1] }
    after  = lambda { last_match ? last_match.end(0) : 0 }

    where = 'tb' # default placement options (top or bottom)
    match = /\A\[([^\]]+?)\]/.match(arg)
    if match
      last_match = match
      where = match[1] # other placement can be given, e.g. @float[tbp]
    end

    match = /(@anchor.+)/.match(arg)
    last_match = match if match
    label = transform(group1.call, 'figure')

    match = /(@ifinfo.*?@end\s+ifinfo)/m.match(arg)
    last_match = match if match
    asciiart = transform(group1.call)

    # Perl: substr($arg, $+[0]) -- the offset comes from whichever match last
    # succeeded, normally the @ifinfo one.
    rest = arg[after.call..-1].to_s
    match = /(@example.*?@end\s+example)/m.match(rest)
    if match
      last_match = match
      asciiart += "\n" + transform(match[1])
    end

    image = ''
    match = /(@image.+)/.match(arg)
    if match
      last_match = match
      image = transform(match[1])
    end

    # Perl: substr($arg, $+[0]) again, and here the aliasing bites.  The offset
    # is taken from the @image match if there was one (arg coordinates), else
    # from the @example match if there was one (coordinates of `rest`, a
    # *different* string), else from the @ifinfo match (arg coordinates).
    # Mixing those coordinate spaces is a latent bug in the original; it is
    # preserved here on purpose so the byte-diff stays meaningful.
    rest = arg[after.call..-1].to_s
    match = /(@caption.+)/.match(rest)
    last_match = match if match
    caption = transform(group1.call)

    # Handle short captions differently:
    if caption.length < 69 || caption[-6..-1] == '@short'
      caption = caption.sub(/@short(?=\n?\z)/, '')
      caption = "\\par\\bigskip\n\\noindent\n" + caption
    else
      caption = "\\begin{quote}\n" + caption + "\n\\end{quote}"
    end
    "\\begin{figure}[#{where}]\n#{label}\n\\centering\n" \
      "#{asciiart}\n#{image}\n#{caption}\n\\end{figure}"
  end
end

def image
  lambda do |arg, _env = ''|
    # Perl's split drops trailing empty fields, so $ext can be undef and is
    # then interpolated as ''.  Ruby's split behaves the same way, so the
    # pieces are interpolated (never +'d) to keep nil harmless.
    file, width, height, _alt, ext = arg.to_s.split(/\s*,\s*/)
    filename = "#{file}#{ext}"
    dimension = ''
    if truthy?(width)
      dimension = "width=#{width}"
    elsif truthy?(height)
      dimension = "height=#{height}"
    end
    "\\includegraphics[#{dimension}]{#{filename}}"
  end
end

# Texinfo -> LaTeX mapping
# =========================
SYNTAX = {

  # Type 1: non-alphabetic tags, like @*
  # -------------------------------------
  '@-'  => [VOID, bounce('')], # \-
  '@/'  => [VOID, bounce('')],
  '@`'  => [VOID, bounce("\\`")],
  '@^'  => [VOID, bounce('\\^')],
  '@"'  => [VOID, bounce('\\"')],
  '@{'  => [VOID, bounce('{')],
  '@}'  => [VOID, bounce('}')],
  '@@'  => [VOID, bounce('@')],
  '@*'  => [VOID, bounce('\\\\')],
  "@'"  => [VOID, bounce("\\'")],
  '@|'  => [VOID, bounce('')],
  '@,'  => [VOID, bounce('\\c')],

  # Type 2: alphabetic tags without arguments, like @dots{}
  # --------------------------------------------------------
  '@copyright' => [BRACES, bounce('{\\copyright}')],
  '@dots'      => [BRACES, bounce('\\( \\dots \\)')],
  '@TeX'       => [BRACES, bounce('{\\TeX}')],
  '@XeTeX'     => [BRACES, bounce('{\\XeTeX}')],
  '@LaTeX'     => [BRACES, bounce('{\\LaTeX}')],
  '@XeLaTeX'   => [BRACES, bounce('{\\XeLaTeX}')],

  # Type 3: tags that require arguments, like @acronym{GCD}
  # --------------------------------------------------------
  '@acronym'   => [BRACES, glue('acronym')],
  '@anchor'    => [BRACES, glue('label')],
  '@b'         => [BRACES, glue('textbf')],
  '@caption'   => [BRACES, caption],
  '@cite'      => [BRACES, glue('textit')],
  '@code'      => [BRACES, glue('code')],
  '@dfn'       => [VOID,   bounce('% ')],
  '@emph'      => [BRACES, glue('emph')],
  '@file'      => [BRACES, glue('texttt')],
  '@footnote'  => [BRACES, glue('footnote')],
  '@i'         => [BRACES, glue('textit')],
  '@image'     => [BRACES, image],
  '@math'      => [BRACES, inlinemath],
  '@newterm'   => [BRACES, glue('newterm')],
  '@r'         => [BRACES, glue('textrm')],
  '@ref'       => [BRACES, glue('link')],
  '@strong'    => [BRACES, glue('heading')],
  '@t'         => [BRACES, glue('texttt')],
  '@titlefont' => [VOID,   bounce('% ')],
  '@url'       => [BRACES, url],
  '@value'     => [BRACES, value],
  '@var'       => [BRACES, glue('var')],
  '@w'         => [BRACES, glue('mbox')],

  # Type 4: tags that take an entire line, like @chapter
  # -----------------------------------------------------
  '@author'         => [VOID,  bounce('%')],
  '@bullet'         => [VOID,  bounce('\\bullet')],
  '@bye'            => [EMPTY, bounce('')],
  '@center'         => [SPACE, bounce('')],
  '@chapter'        => [LINE,  glue('chapter')],
  '@cindex'         => [SPACE, bounce('% ')],
  '@comment'        => [VOID,  bounce('%')],
  '@c'              => [VOID,  bounce('%')],
  '@dircategory'    => [VOID,  bounce('%')],
  '@endpage'        => [EMPTY, bounce('')],
  '@everyheading'   => [LINE,  bounce('')],
  '@finalout'       => [EMPTY, bounce('')],
  '@headings'       => [LINE,  bounce('%')],
  '@heading'        => [VOID,  bounce('%')],
  '@include'        => [LINE,  bounce('')],
  '@input'          => [LINE,  bounce('')],
  '@item'           => [VOID,  bounce('\\item')],
  '@node'           => [LINE,  node],
  '@noindent'       => [VOID,  bounce('\\noindent')],
  '@page'           => [EMPTY, bounce('')],
  '@pocket'         => [EMPTY, bounce('')],
  '@printindex'     => [LINE,  bounce('\\printindex')],
  '@section'        => [LINE,  glue('section')],
  '@setfilename'    => [VOID,  bounce('%')],
  '@setshortcontentsaftertitlepage' => [EMPTY, bounce('')],
  '@settitle'       => [VOID,  bounce('%')],
  '@set'            => [LINE,  setvalue],
  '@sp'             => [LINE,  glue('vspace', 'em')],
  '@subsection'     => [LINE,  glue('subsection')],
  '@subsubheading'  => [LINE,  glue('subsubsection*')],
  '@subsubsection'  => [LINE,  glue('subsubsection')],
  '@subtitle'       => [VOID,  bounce('%')],
  '@title'          => [VOID,  bounce('%')],
  '@unnumbered'     => [LINE,  unnumbered('chapter*')],
  '@vskip'          => [VOID,  bounce('%')],

  # Type 5: tags that create an environment (e.g. @tex .. @end tex)
  # ----------------------------------------------------------------
  '@direntry'     => [end_block('direntry'),     enclose('comment')],
  '@enumerate'    => [end_block('enumerate'),    enumerate],
  '@example'      => [end_block('example'),      enclose('example')],
  '@float'        => [end_block('float'),        figure],
  '@ifinfo'       => [end_block('ifinfo'),       enclose('comment')],
  '@itemize'      => [end_block('itemize'),      itemize],
  '@lisp'         => [end_block('lisp'),         enclose('scheme')],
  '@macro'        => [end_block('macro'),        enclose('comment')],
  '@menu'         => [end_block('menu'),         bounce('')],
  '@quotation'    => [end_block('quotation'),    enclose('quote')],
  '@smallexample' => [end_block('smallexample'), enclose('smallexample')],
  '@smalllisp'    => [end_block('smalllisp'),    enclose('smallscheme')],
  '@tex'          => [end_block('tex'),          displaymath],
  '@titlepage'    => [end_block('titlepage'),    enclose('comment')],

  # Other tags
  # -----------
  '%' => [VOID, bounce('\\%')],
  '$' => [VOID, bounce('\\$')]

}.freeze

# Transformer that converts the given string
# from Texinfo to LaTeX
# ===========================================

# It functions as a filter, passing through all
# the text it doesn't recongnize as a Texinfo tag.
# When it finds a tag given in 'Texinfo -> LaTeX mapping',
# it becomes alert and looks for an argument after the tag.
# The argument syntax depends on the tag type and is described
# in the SYNTAX hashmap as the first element of the array.
# The second element of the array gives a function that creates
# a corresponding LaTeX command using the extracted argument.
# The result is appended to the filtered stream.

def transform(input, env = '') # expects a string and an environment
  # Perl's transform receives undef wherever a generator passes on a failed
  # match; substr() then coerces it to '' and the sub returns ''.  Mirror that
  # rather than raising.
  input = input.to_s
  env = '' if env.nil?
  out = ''.b
  pointer = 0
  toggle = ''
  if env == 'code'
    # Block form: a replacement *string* would reinterpret the backslash.
    input = input.gsub(/(?<=\S)-(?=\S)/) { '\-/' } # assist line break after dash
  elsif env =~ /scheme/
    toggle = TEXTRIGGER
  end
  while (found = TEXI_TAG.match(input, pointer))
    tag = found[:tag]
    # MatchData offsets are absolute here, whereas Perl's were relative to
    # substr($in, $pointer) -- hence assignment rather than +=.
    out << input[pointer, found.begin(0) - pointer]
    pointer = found.end(0)
    entry = SYNTAX[tag]
    matched = entry && entry[0].match(input, pointer)
    if matched
      # VOID, SPACE and EMPTY have no 'arg' group; Perl yields undef there,
      # Ruby raises IndexError, so the lookup has to be guarded.
      arg = matched.names.include?('arg') ? matched[:arg] : nil
      pointer = matched.end(0)
      out << toggle << entry[1].call(arg, env) << toggle
    else
      out << tag
    end
  end
  out << input[pointer..-1].to_s
  out
end

# Input/Output
# =============

# Return contents of file as string
def swallow(filename)
  File.binread(filename)
end

# Write contents of string to file
def pour(string, filename)
  File.binwrite(filename, string)
end

# Get optional output filename.  Faithful reimplementation of Perl's
# Getopt::Std getopt('o'), including its character-cluster handling: only 'o'
# takes a value, every other letter is a boolean flag that is consumed and
# discarded, and the remainder of a cluster is re-scanned.  So '-o out' and
# '-oout' both set it, but so does '-xoout' (x flag, then o takes 'out') and
# even '--foo' (parsed as the cluster -, f, o -> 'o').  A bare '-' ends the
# scan without being consumed; '--' ends it and is consumed.
opt_o = nil
argv = ARGV.dup
while argv[0] && (switch = /\A-(.)(.*)\z/m.match(argv[0]))
  if argv[0] == '--'
    argv.shift
    break
  end
  first = switch[1]
  rest = switch[2]
  if first == 'o'
    argv.shift
    opt_o = rest.empty? ? argv.shift : rest
  elsif rest.empty?
    argv.shift
  else
    argv[0] = "-#{rest}" # re-scan the rest of the cluster
  end
end

# Latex preamble containing declarations
# and ending with \begin{document}
preamble = swallow('preamble.tex')

# Postamble containing \end{document} etc.
postamble = swallow('postamble.tex')

# Attempt to open Texinfo file.  Perl tests `if ($texifile = $ARGV[0])`, so a
# filename of '0' counts as absent -- hence truthy? rather than a nil check.
texifile = argv[0]
unless truthy?(texifile)
  puts 'No input filename given.'
  puts 'Usage: texi-to-latex [-o <output>] <input>.'
  exit
end
texistring = swallow(texifile)

# Make the conversion
# ====================
puts 'Processing... (may take several minutes)'
latex_out = transform(texistring, '')
puts 'Done.'

# Write the converted file out
# =============================
# Perl works on filename *bytes*.  ARGV strings arrive tagged with the locale
# encoding, so matching against a filename holding invalid UTF-8 would raise
# ArgumentError under a UTF-8 locale; re-tagging as binary restores Perl's
# behaviour.  The unescaped '.' in the patterns is the original's -- it matches
# any character, not just a literal dot -- and is preserved deliberately.
# Perl's '$' means end-of-string *or* just before a final newline, hence the
# (?=\n?\z) lookahead rather than a plain \z.
outfile = texifile.dup.force_encoding(Encoding::BINARY)

if truthy?(opt_o) # output filename given using '-o' switch
  outfile = opt_o
elsif outfile =~ /.texi(?=\n?\z)/ # we have a file with extension '.texi'
  outfile = outfile.sub(/.texi(?=\n?\z)/, '.tex') # replace '.texi' with '.tex'
else
  outfile = outfile.sub(/(?=\n?\z)/, '.tex') # otherwise just append '.tex'
end

pour(preamble + latex_out + postamble, outfile)
