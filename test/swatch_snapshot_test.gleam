import birdie
import gleam/list
import gleam/string
import simplifile
import swatch

// A comprehensive CSS fixture exercising every Token variant.
const fixture: String = "/* Comprehensive test fixture */
@import \"reset.css\";

@property --brand-color {
  syntax: \"<color>\";
  inherits: false;
  initial-value: red;
}

@media (max-width: 600px) {
  .btn, #header > a[type=\"text\"] {
    color: #f00;
    --brand: rgb(255, 0, 0);
    padding: 10px 1.5em;
    background: url(\"bg.png\");
    z-index: 1e3 !important;
  }
}

a:hover::before {
  content: \"→\";
  width: calc(100% - 20px);
}

@supports (display: grid) and (color: red) {
  .grid { display: grid; }
}

/* === Edge cases beyond the basic fixture === */

<!--
-->
@import 'theme.css';
@namespace svg url(http://example.com/svg);
@layer base.tokens, components;

@property ---triple {
  syntax: \"*\";
  inherits: false;
}

@font-face {
  src: url(/fonts/foo.woff2);
  unicode-range: U+0025-00FF, U+1F6??;
}

@page :first {
  margin: 1cm;
}

@media (400px <= width <= 600px) {
  * { box-sizing: border-box; }
}

.numbers {
  margin: .5em -2px +1.5e-3rem;
}

li:nth-child(2n+1) { color: red; }
li:nth-child(n+1) { color: red; }
li:nth-child(odd) { color: red; }
li:nth-child(-2n-1) { color: red; }

svg|circle { fill: red; }
col || td { background: blue; }

.parent {
  color: red;
  & .child { color: blue; }
  :hover { color: green; }
  span { color: purple; }
  [data-foo=bar i] { color: orange; }
  #id-child { color: pink; }
}

.grid-container {
  grid-template-columns: [start] 1fr [end];
}

@supports selector(:has(> img)) {
  .has-img { color: red; }
}

@container style(--brand: red) {
  .branded { color: var(--brand); }
}

@container scroll-state(stuck: top) {
  .sticky { color: red; }
}

@scope (.card) to (.card-footer) {
  p { color: red; }
}

.escaped\\:foo { color: \\41 ; }

.filler { color: red ! /* hi */ important; }

.bad-hex { color: #xyzzy; }
"

pub fn comprehensive_tokens_snapshot_test() {
  fixture
  |> swatch.to_tokens
  |> list.map(token_label)
  |> string.join("\n")
  |> birdie.snap(title: "tokens for the comprehensive fixture")
}

pub fn comprehensive_html_snapshot_test() {
  fixture
  |> swatch.to_html
  |> birdie.snap(title: "html for the comprehensive fixture")
}

pub fn comprehensive_ansi_snapshot_test() {
  fixture
  |> swatch.to_ansi
  |> birdie.snap(title: "ansi for the comprehensive fixture")
}

// --- Golden classification corpus -------------------------------------------
//
// Real-world fixtures as token-label snapshots. qcheck guards round-trip
// (bytes); these guard classification (coloring), which qcheck cannot.

pub fn real_world_tokens_snapshot_test() {
  snap_golden(
    "test/fixtures/real_world.css",
    "tokens for the real-world fixture",
  )
}

pub fn utilities_tokens_snapshot_test() {
  snap_golden("test/fixtures/utilities.css", "tokens for the utilities fixture")
}

fn snap_golden(path: String, title: String) -> Nil {
  let assert Ok(css) = simplifile.read(path)
  let tokens = swatch.to_tokens(css)
  // The fixture must round-trip before we trust its classification snapshot.
  assert swatch.to_source(tokens) == css
  tokens
  |> list.map(token_label)
  |> string.join("\n")
  |> birdie.snap(title:)
}

fn token_label(token: swatch.Token) -> String {
  case token {
    swatch.Whitespace(s) -> "Whitespace " <> escape_whitespace(s)
    swatch.Comment(s) -> "Comment " <> show(s)
    swatch.Selector(s) -> "Selector " <> show(s)
    swatch.ClassSelector(s) -> "ClassSelector " <> show(s)
    swatch.IdSelector(s) -> "IdSelector " <> show(s)
    swatch.PseudoSelector(s) -> "PseudoSelector " <> show(s)
    swatch.AttributeName(s) -> "AttributeName " <> show(s)
    swatch.AttributeValue(s) -> "AttributeValue " <> show(s)
    swatch.AttributeFlag(s) -> "AttributeFlag " <> show(s)
    swatch.AtRule(s) -> "AtRule " <> show(s)
    swatch.Property(s) -> "Property " <> show(s)
    swatch.Variable(s) -> "Variable " <> show(s)
    swatch.String(s) -> "String " <> show(s)
    swatch.Number(s) -> "Number " <> show(s)
    swatch.Unit(s) -> "Unit " <> show(s)
    swatch.HexColor(s) -> "HexColor " <> show(s)
    swatch.Function(s) -> "Function " <> show(s)
    swatch.Keyword(s) -> "Keyword " <> show(s)
    swatch.Important(s) -> "Important " <> show(s)
    swatch.Operator(s) -> "Operator " <> show(s)
    swatch.Punctuation(s) -> "Punctuation " <> show(s)
    swatch.Other(s) -> "Other " <> show(s)
  }
}

fn show(s: String) -> String {
  "\"" <> string.replace(s, "\"", "\\\"") <> "\""
}

fn escape_whitespace(s: String) -> String {
  s
  |> string.replace("\n", "\\n")
  |> string.replace("\t", "\\t")
  |> string.replace("\r", "\\r")
  |> show
}
