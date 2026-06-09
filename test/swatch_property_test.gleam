//// Property-based round-trip fuzzing (qcheck).
////
//// The load-bearing invariant is that tokenizing then concatenating reproduces
//// the input byte-for-byte:
////
////   to_source(to_tokens(s)) == s   for every string s
////
//// qcheck guards round-trip only; classification is guarded by the golden
//// corpus snapshots. Run on both targets; shrinking minimizes any failure.

import gleam/list
import gleam/string
import qcheck
import swatch
import swatch/internal/lexer

// Cases per property, run in full on both targets.
const case_count: Int = 10_000

fn config() -> qcheck.Config {
  qcheck.default_config() |> qcheck.with_test_count(case_count)
}

// --- Generators -------------------------------------------------------------

// Characters that drive the tokenizer's branchier paths: delimiters, escapes,
// brackets, and the sigils that flip lexer modes.
fn css_significant_codepoint() -> qcheck.Generator(UtfCodepoint) {
  qcheck.codepoint_from_strings("\"", [
    "'", "\\", "/", "*", "{", "}", "(", ")", "[", "]", ":", ";", ",", ".", "#",
    "@", "!", "+", "-", ">", "<", "~", "|", "=", "&", "%", "u", "U", "e", "E",
    "n",
  ])
}

// Skewed toward CSS-significant and control bytes while still reaching the full
// Unicode range — hammers the recovery paths (unterminated strings/comments,
// stray backslashes, unbalanced braces).
fn css_codepoint() -> qcheck.Generator(UtfCodepoint) {
  qcheck.from_weighted_generators(#(40, css_significant_codepoint()), [
    #(12, qcheck.ascii_whitespace_codepoint()),
    #(12, qcheck.lowercase_ascii_codepoint()),
    #(6, qcheck.ascii_digit_codepoint()),
    #(8, qcheck.codepoint()),
  ])
}

fn random_unicode_string() -> qcheck.Generator(String) {
  qcheck.string_from(css_codepoint())
}

// Realistic CSS fragments; a random sequence of them produces grammar-shaped
// input. Lone `{`/`}`/`;` exercise unbalanced nesting and mid-rule truncation.
const css_fragments: List(String) = [
  // selectors
  "div", "*", "&", ".btn", "#header", ":hover", "::before", "a > b", "a + b",
  "a ~ b", "svg|circle", "col || td", "[type=\"text\"]", "[data-x~=val i]",
  ":nth-child(2n+1)", ":not(.a)", ":is(a, b)", "li:nth-child(-2n-1)",
  // at-rules
  "@media (min-width: 600px)", "@media (400px <= width <= 600px)",
  "@supports (display: grid)", "@supports selector(.a)", "@font-face",
  "@import \"x.css\"", "@import \"y.css\" supports(display: grid)",
  "@layer reset, base.tokens;", "@scope (.a) to (.b)",
  "@container card (width > 30em)", "@page :first", "@-webkit-keyframes spin",
  "@property --brand",
  // declarations / values
  "color", "--brand", "background-color", "red", "10px", "1.5em", "100%", "1e3",
  "-2px", "+1.5e-3rem", ".5", "#fff", "#ff0000aa", "rgb(255 0 0 / 0.5)",
  "calc(100% - 20px)", "var(--brand)", "url(x.png)", "url(\"y.png\")",
  "url(file\\ name)", "linear-gradient(to right, red, blue)", "!important",
  "U+0025-00FF", "U+4??", "\\41 ", ".escaped\\:foo",
  // strings and comments
  "\"a string\"", "'single'", "\"with \\\"escape\\\"\"", "/* a comment */",
  "<!--", "-->",
  // structure / whitespace
  "{", "}", "(", ")", "[", "]", ";", ":", ",", " ", "\n", "\t", "\r\n", "  ",
]

fn css_fragment() -> qcheck.Generator(String) {
  let assert [first, ..rest] = list.map(css_fragments, qcheck.constant)
  qcheck.from_generators(first, rest)
}

fn grammar_css() -> qcheck.Generator(String) {
  qcheck.list_from(css_fragment())
  |> qcheck.map(string.concat)
}

// --- Properties -------------------------------------------------------------

pub fn round_trip_random_unicode_property_test() {
  use s <- qcheck.run(config(), random_unicode_string())
  assert swatch.to_source(swatch.to_tokens(s)) == s
}

pub fn round_trip_grammar_css_property_test() {
  use s <- qcheck.run(config(), grammar_css())
  assert swatch.to_source(swatch.to_tokens(s)) == s
}

// The lexer round-trip in isolation, and totality — `lex` must not crash on any
// input.

pub fn lexer_round_trip_random_unicode_property_test() {
  use s <- qcheck.run(config(), random_unicode_string())
  assert lexer.lex_to_source(lexer.lex(s)) == s
}

pub fn lexer_round_trip_grammar_css_property_test() {
  use s <- qcheck.run(config(), grammar_css())
  assert lexer.lex_to_source(lexer.lex(s)) == s
}

// --- Nesting predicate equivalence ------------------------------------------
//
// `nested_scan` is the straightforward forward scan that `annotate_nested`
// replaces — the executable spec it's fuzzed against. They must agree at every
// position.

// Reference scanner: True when the first top-level (`()`/`[]`-balanced)
// brace-or-terminator from here is an opening `{`.
fn nested_scan(tokens: List(lexer.LexToken), depth: Int) -> Bool {
  case tokens {
    [] -> False
    [lexer.LexOpenParen, ..rest] | [lexer.LexOpenBracket, ..rest] ->
      nested_scan(rest, depth + 1)
    [lexer.LexCloseParen, ..rest] | [lexer.LexCloseBracket, ..rest] ->
      case depth > 0 {
        True -> nested_scan(rest, depth - 1)
        False -> False
      }
    [lexer.LexOpenBrace, ..rest] ->
      case depth > 0 {
        True -> nested_scan(rest, depth)
        False -> True
      }
    [lexer.LexCloseBrace, ..rest] | [lexer.LexSemicolon, ..rest] ->
      case depth > 0 {
        True -> nested_scan(rest, depth)
        False -> False
      }
    [_, ..rest] -> nested_scan(rest, depth)
  }
}

fn nested_scan_per_position(tokens: List(lexer.LexToken)) -> List(Bool) {
  list.index_map(tokens, fn(_token, i) { nested_scan(list.drop(tokens, i), 0) })
}

pub fn annotate_nested_matches_scan_random_property_test() {
  use s <- qcheck.run(config(), random_unicode_string())
  let tokens = lexer.lex(s)
  assert lexer.annotate_nested(tokens) == nested_scan_per_position(tokens)
}

pub fn annotate_nested_matches_scan_grammar_property_test() {
  use s <- qcheck.run(config(), grammar_css())
  let tokens = lexer.lex(s)
  assert lexer.annotate_nested(tokens) == nested_scan_per_position(tokens)
}
