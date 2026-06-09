import gleam/list
import gleam/string
import gleam_community/ansi
import gleeunit
import swatch
import swatch/internal/lexer

pub fn main() -> Nil {
  gleeunit.main()
}

// --- Round-trip: concatenating token strings must reproduce the input -------

pub fn round_trip_simple_test() {
  let src = ".btn { color: red; }"
  assert reassemble(swatch.to_tokens(src)) == src
}

pub fn round_trip_empty_test() {
  assert swatch.to_tokens("") == []
}

// Must stay tail-recursive: on JS a non-TCO loop overflows on large input. 20k
// rules ≈ 140k tokens, completing only if the loop is TCO'd.
pub fn annotate_nested_js_stack_safe_test() {
  let tokens = lexer.lex(string.repeat(".a{color:red}", 20_000))
  assert list.length(lexer.annotate_nested(tokens)) == list.length(tokens)
}

// The attribute-body walk must likewise be TCO'd; ~100k body tokens complete
// only if it is.
pub fn attribute_selector_body_js_stack_safe_test() {
  let src = "[" <> string.repeat("a ", 50_000) <> "]"
  assert reassemble(swatch.to_tokens(src)) == src
}

// Inside a block, `[a]` before `{` is a nested-rule prelude, so `[` promotes to
// selector context and tokenizes an attribute selector.
pub fn nested_attribute_prelude_in_block_test() {
  let tokens = swatch.to_tokens(".x { [a] { b: c } }")
  assert list.contains(tokens, swatch.AttributeName("a"))
}

pub fn round_trip_corpus_test() {
  // Broad sweep over real-world CSS shapes — each must round-trip.
  let corpus = [
    "html { font-family: sans-serif, \"Segoe UI\"; }",
    ":root { --brand: #f00; --space: clamp(0.5rem, 2vw + 1rem, 2rem); }",
    "@media (any-pointer: coarse) and (min-width: 480px) { .btn { padding: 1em; } }",
    "@container card (width > 30em) { .a { color: blue; } }",
    "@layer reset, base.tokens.colors, theme;",
    "@font-face { font-family: \"X\"; src: url(x.woff2) format(\"woff2\"); unicode-range: U+0025-00FF, U+4??; }",
    "@supports (display: grid) and ((color: red) or selector(.a)) { .grid { display: grid; } }",
    "@keyframes spin { from { transform: rotate(0deg); } to { transform: rotate(360deg); } }",
    "a[data-x=\"a b\"][href^=\"https\"] { color: red; }",
    ".a > .b ~ .c + .d:nth-child(2n+1 of .a:not(:hover)) { color: red; }",
    "p::before, p::after { content: \"-\"; }",
    ".a { transform: scale(1.5) rotate(-45deg) translate3d(0, 0, 0); }",
    "a { color: rgb(255 0 0 / 0.5); background: linear-gradient(to right, red, blue); }",
    "svg|circle, svg|* { fill: red; }",
    "col || td { border: 1px solid; }",
    "@scope (.a) to (.b > .c) { color: red; }",
    "a { content: \"line1\\Aline2\"; }",
    "a { /* comment with \"quotes\" and (parens) */ color: red; }",
    "a, b, c, d { color: red !important; }",
    "@page :left { @top-left { content: \"x\"; } margin-left: 2cm; }",
  ]
  list.each(corpus, fn(src) {
    assert reassemble(swatch.to_tokens(src)) == src
  })
}

// Round-trip anchors for escape, micro-syntax, and recovery paths. qcheck
// fuzzes all of these (its grammar includes escapes, An+B, and unterminated
// constructs), but pinning the exact inputs gives deterministic, named guards a
// random run only reaches by chance. Classification of these shapes is covered
// by their dedicated tests below and the snapshots.
pub fn round_trip_edge_cases_test() {
  let cases = [
    // url() bodies: internal whitespace, then an invalid `\<newline>` escape
    // that terminates the body
    "a { background: url(  x.png  ); }",
    "a { background: url(foo\\\nbar); }",
    // :nth-child(An+B) micro-syntax
    "li:nth-child(2n+1) { color: red; }",
    // CSS escapes in identifiers (hex escape, then literal escape)
    ".\\31 23 { color: red; }",
    ".foo\\!bar { color: red; }",
    // unterminated constructs consumed gracefully to EOF
    "a { /* never closed",
    "a { content: \"never closed",
    "a[type=text",
  ]
  list.each(cases, fn(src) {
    assert reassemble(swatch.to_tokens(src)) == src
  })
}

// --- Selector context -------------------------------------------------------

pub fn class_selector_test() {
  assert swatch.to_tokens(".btn") == [swatch.ClassSelector(".btn")]
}

pub fn id_selector_test() {
  assert swatch.to_tokens("#header") == [swatch.IdSelector("#header")]
}

pub fn element_selector_test() {
  assert swatch.to_tokens("div") == [swatch.Selector("div")]
}

pub fn pseudo_class_test() {
  assert swatch.to_tokens(":hover") == [swatch.PseudoSelector(":hover")]
}

pub fn pseudo_element_test() {
  assert swatch.to_tokens("::before") == [swatch.PseudoSelector("::before")]
}

pub fn empty_pseudo_element_is_other_test() {
  // `::` not followed by an identifier classifies as Other, not a degenerate
  // `PseudoSelector("::")`.
  let src = ":: foo"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Other("::"))
  assert !list.contains(tokens, swatch.PseudoSelector("::"))
  assert reassemble(tokens) == src
}

pub fn empty_pseudo_element_at_eof_test() {
  let src = "::"
  let tokens = swatch.to_tokens(src)
  assert tokens == [swatch.Other("::")]
  assert reassemble(tokens) == src
}

pub fn bare_colon_in_selector_is_punctuation_test() {
  // A `:` not followed by an identifier is structural punctuation, not a
  // degenerate `PseudoSelector(":")`.
  let src = "a : b"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Punctuation(":"))
  assert !list.contains(tokens, swatch.PseudoSelector(":"))
  assert reassemble(tokens) == src
}

pub fn bare_colon_in_at_rule_prelude_is_punctuation_test() {
  let src = "@page : first { margin: 0; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Punctuation(":"))
  assert !list.contains(tokens, swatch.PseudoSelector(":"))
  assert reassemble(tokens) == src
}

pub fn attribute_selector_quoted_value_test() {
  assert swatch.to_tokens("[type=\"text\"]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("type"),
      swatch.Operator("="),
      swatch.String("\"text\""),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_substring_matchers_test() {
  list.each(
    [
      #("[a~=\"x\"]", swatch.Operator("~=")),
      #("[a|=\"x\"]", swatch.Operator("|=")),
      #("[a^=\"x\"]", swatch.Operator("^=")),
      #("[a$=\"x\"]", swatch.Operator("$=")),
      #("[a*=\"x\"]", swatch.Operator("*=")),
    ],
    fn(pair) {
      let #(src, op) = pair
      let tokens = swatch.to_tokens(src)
      assert list.contains(tokens, op)
      assert reassemble(tokens) == src
    },
  )
}

pub fn attribute_selector_case_insensitive_flag_test() {
  assert swatch.to_tokens("[type=\"text\" i]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("type"),
      swatch.Operator("="),
      swatch.String("\"text\""),
      swatch.Whitespace(" "),
      swatch.AttributeFlag("i"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_case_sensitive_flag_test() {
  // Selectors L4 `s` flag tokenizes identically to `i`.
  let src = "[type=\"text\" s]"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AttributeFlag("s"))
  assert reassemble(tokens) == src
}

pub fn attribute_selector_unquoted_value_test() {
  // A bare identifier is a valid attribute value (§6.3.3) → `AttributeValue`.
  assert swatch.to_tokens("[type=text]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("type"),
      swatch.Operator("="),
      swatch.AttributeValue("text"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_internal_whitespace_test() {
  // Four runs: each side of `[`/`]` and either side of `=`.
  let src = "[ type = \"text\" ]"
  let tokens = swatch.to_tokens(src)
  assert list.count(tokens, fn(token) { token == swatch.Whitespace(" ") }) == 4
  assert reassemble(tokens) == src
}

pub fn attribute_selector_internal_comment_test() {
  // `/* … */` is allowed between the name and the matcher.
  let src = "[type/* x */=\"text\"]"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Comment("/* x */"))
  assert reassemble(tokens) == src
}

pub fn attribute_selector_namespace_separator_test() {
  // `[ns|attr]` — `|` is the namespace separator; prefix and name both
  // `AttributeName`.
  assert swatch.to_tokens("[ns|attr]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("ns"),
      swatch.Operator("|"),
      swatch.AttributeName("attr"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_namespaced_with_matcher_test() {
  // The `|` arm keeps `pos` at `BeforeMatcher`, so the name after it stays a
  // name and the value past `=` stays `AttributeValue`.
  assert swatch.to_tokens("[ns|attr=val]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("ns"),
      swatch.Operator("|"),
      swatch.AttributeName("attr"),
      swatch.Operator("="),
      swatch.AttributeValue("val"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_universal_namespace_test() {
  // `[*|attr]` — `*` is the universal namespace prefix, like SelectorMode `*`.
  assert swatch.to_tokens("[*|attr]")
    == [
      swatch.Punctuation("["),
      swatch.Selector("*"),
      swatch.Operator("|"),
      swatch.AttributeName("attr"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_star_pipe_only_before_matcher_test() {
  // `*|` is the universal namespace prefix only before a matcher; in a value
  // slot the `*` falls through to `Other`.
  assert swatch.to_tokens("[a=*|foo]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("a"),
      swatch.Operator("="),
      swatch.Other("*"),
      swatch.Operator("|"),
      swatch.AttributeValue("foo"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_stray_asterisk_is_other_test() {
  // `*` is a `Selector` only before `|`; a stray `*` falls through to `Other`.
  assert swatch.to_tokens("[*foo]")
    == [
      swatch.Punctuation("["),
      swatch.Other("*"),
      swatch.AttributeName("foo"),
      swatch.Punctuation("]"),
    ]
}

// One invalid lexeme in a value slot — number, hash, dimension, exponent —
// coalesces into a single `Other`, not one token per grapheme. (`123`/`1e3`
// both lex as `LexNumber`, `#-foo` as `LexHash`, `12px` as `LexDimension`.)
pub fn attribute_selector_invalid_value_coalesces_to_other_test() {
  list.each(["123", "1e3", "#-foo", "12px"], fn(value) {
    assert swatch.to_tokens("[a=" <> value <> "]")
      == [
        swatch.Punctuation("["),
        swatch.AttributeName("a"),
        swatch.Operator("="),
        swatch.Other(value),
        swatch.Punctuation("]"),
      ]
  })
}

pub fn attribute_selector_dash_prefixed_unquoted_value_test() {
  // §4.3.9: `-` + ident-start opens an ident; §6.3.3 admits it as a value.
  assert swatch.to_tokens("[a=-foo]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("a"),
      swatch.Operator("="),
      swatch.AttributeValue("-foo"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_double_dash_unquoted_value_test() {
  // §4.3.9 admits `--` + ident-continue, like a `--brand` custom property.
  assert swatch.to_tokens("[a=--var]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("a"),
      swatch.Operator("="),
      swatch.AttributeValue("--var"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_other_run_coalesces_across_star_test() {
  // Past a matcher, `*|` isn't the namespace prefix, so `$*` is invalid and
  // coalesces into one `Other` rather than fragmenting. Regression guard for
  // the shared `attribute_head` verdict.
  assert swatch.to_tokens("[a=$*|x]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("a"),
      swatch.Operator("="),
      swatch.Other("$*"),
      swatch.Operator("|"),
      swatch.AttributeValue("x"),
      swatch.Punctuation("]"),
    ]
}

pub fn attribute_selector_extra_identifier_after_flag_is_other_test() {
  // Only the first trailing identifier is the `AttributeFlag`; further ones are
  // `Other`.
  assert swatch.to_tokens("[a=\"x\" i j]")
    == [
      swatch.Punctuation("["),
      swatch.AttributeName("a"),
      swatch.Operator("="),
      swatch.String("\"x\""),
      swatch.Whitespace(" "),
      swatch.AttributeFlag("i"),
      swatch.Whitespace(" "),
      swatch.Other("j"),
      swatch.Punctuation("]"),
    ]
}

pub fn selector_list_test() {
  assert swatch.to_tokens(".a, .b")
    == [
      swatch.ClassSelector(".a"),
      swatch.Punctuation(","),
      swatch.Whitespace(" "),
      swatch.ClassSelector(".b"),
    ]
}

// --- Declarations -----------------------------------------------------------

pub fn simple_declaration_test() {
  assert swatch.to_tokens(".x { color: red; }")
    == [
      swatch.ClassSelector(".x"),
      swatch.Whitespace(" "),
      swatch.Punctuation("{"),
      swatch.Whitespace(" "),
      swatch.Property("color"),
      swatch.Punctuation(":"),
      swatch.Whitespace(" "),
      swatch.Keyword("red"),
      swatch.Punctuation(";"),
      swatch.Whitespace(" "),
      swatch.Punctuation("}"),
    ]
}

pub fn number_with_unit_test() {
  let tokens = swatch.to_tokens("a { padding: 10px; }")
  assert list.contains(tokens, swatch.Number("10"))
  assert list.contains(tokens, swatch.Unit("px"))
}

pub fn percentage_test() {
  let tokens = swatch.to_tokens("a { width: 100%; }")
  assert list.contains(tokens, swatch.Number("100"))
  assert list.contains(tokens, swatch.Unit("%"))
}

pub fn decimal_number_test() {
  let tokens = swatch.to_tokens("a { line-height: 1.5; }")
  assert list.contains(tokens, swatch.Number("1.5"))
}

pub fn custom_property_declaration_test() {
  let tokens = swatch.to_tokens(".x { --brand: blue; }")
  assert list.contains(tokens, swatch.Variable("--brand"))
}

pub fn custom_property_triple_dash_test() {
  // §4.3.9 lets `---foo` be a valid custom-property identifier.
  let tokens = swatch.to_tokens(".x { ---foo: blue; }")
  assert list.contains(tokens, swatch.Variable("---foo"))
}

pub fn var_function_test() {
  let tokens = swatch.to_tokens("a { color: var(--brand); }")
  assert list.contains(tokens, swatch.Function("var"))
  assert list.contains(tokens, swatch.Variable("--brand"))
}

pub fn important_test() {
  let tokens = swatch.to_tokens("a { color: red !important; }")
  assert list.contains(tokens, swatch.Important("!important"))
}

// --- At-rules ---------------------------------------------------------------

pub fn at_media_test() {
  // The feature name inside the prelude parens classifies as Property.
  let tokens = swatch.to_tokens("@media (max-width: 600px) { a {} }")
  assert list.contains(tokens, swatch.AtRule("@media"))
  assert list.contains(tokens, swatch.Property("max-width"))
}

pub fn at_import_test() {
  let tokens = swatch.to_tokens("@import \"foo.css\";")
  assert list.contains(tokens, swatch.AtRule("@import"))
  assert list.contains(tokens, swatch.String("\"foo.css\""))
}

pub fn import_supports_feature_is_property_test() {
  // Cascade L5: `@import … supports(<declaration>)` holds a declaration, so the
  // feature LHS classifies as Property, not Keyword.
  let src = "@import \"theme.css\" supports(display: grid);"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@import"))
  assert list.contains(tokens, swatch.Function("supports"))
  assert list.contains(tokens, swatch.Property("display"))
  assert list.contains(tokens, swatch.Keyword("grid"))
  assert !list.contains(tokens, swatch.Keyword("display"))
  assert reassemble(tokens) == src
}

pub fn supports_function_outside_import_stays_keyword_test() {
  // The PropertyMode flip is gated on `@import`; in a value `supports(...)`
  // isn't a feature query, so the LHS stays a Keyword.
  let tokens = swatch.to_tokens("a { background: supports(display: grid); }")
  assert list.contains(tokens, swatch.Function("supports"))
  assert list.contains(tokens, swatch.Keyword("display"))
  assert !list.contains(tokens, swatch.Property("display"))
}

// --- Comments ---------------------------------------------------------------

pub fn comment_test() {
  assert swatch.to_tokens("/* hello */") == [swatch.Comment("/* hello */")]
}

pub fn comment_inside_rule_test() {
  let tokens = swatch.to_tokens(".x { /* note */ color: red; }")
  assert list.contains(tokens, swatch.Comment("/* note */"))
  assert list.contains(tokens, swatch.Property("color"))
}

// --- HTML rendering ---------------------------------------------------------

pub fn html_basic_test() {
  let html = swatch.to_html(".btn { color: red; }")
  assert string.contains(html, "<span class=\"hl-class\">.btn</span>")
  assert string.contains(html, "<span class=\"hl-property\">color</span>")
  assert string.contains(html, "<span class=\"hl-keyword\">red</span>")
  assert string.contains(html, "<span class=\"hl-punctuation\">{</span>")
}

pub fn html_escapes_special_chars_test() {
  // `<`, `>`, `&` in token text must be entity-escaped.
  let html = swatch.to_html("a { content: \"<>&\"; }")
  assert string.contains(html, "&lt;")
  assert string.contains(html, "&gt;")
  assert string.contains(html, "&amp;")
}

pub fn html_escapes_comment_body_test() {
  // Comment bodies must be escaped, else the page could execute injected markup.
  let html = swatch.to_html("/* <script>alert('x')</script> */")
  assert string.contains(html, "&lt;script&gt;")
  assert string.contains(html, "&lt;/script&gt;")
  assert !string.contains(html, "<script>")
}

// --- ANSI rendering ---------------------------------------------------------

// Exhaustive: one row per Token variant pins the color table documented on
// `to_ansi`. `comprehensive_ansi_snapshot_test` is the integration backstop;
// this is the readable per-variant guard against a careless snapshot re-accept.
// `tokens_to_ansi([t])` equals `token_to_ansi(t)` — rendering is map-and-concat.
pub fn ansi_colors_each_variant_test() {
  list.each(
    [
      #(swatch.Selector("a"), ansi.yellow("a")),
      #(swatch.ClassSelector(".btn"), ansi.yellow(".btn")),
      #(swatch.IdSelector("#id"), ansi.yellow("#id")),
      #(swatch.PseudoSelector(":hover"), ansi.yellow(":hover")),
      #(swatch.AttributeName("type"), ansi.yellow("type")),
      #(swatch.AttributeFlag("i"), ansi.yellow("i")),
      #(swatch.Keyword("red"), ansi.yellow("red")),
      #(swatch.Property("color"), ansi.cyan("color")),
      #(swatch.Variable("--brand"), ansi.cyan("--brand")),
      #(swatch.AttributeValue("text"), ansi.green("text")),
      #(swatch.String("\"hi\""), ansi.green("\"hi\"")),
      #(swatch.Number("10"), ansi.green("10")),
      #(swatch.Unit("px"), ansi.green("px")),
      #(swatch.HexColor("#fff"), ansi.green("#fff")),
      #(swatch.Function("rgb"), ansi.blue("rgb")),
      #(swatch.AtRule("@media"), ansi.magenta("@media")),
      #(swatch.Operator(">"), ansi.magenta(">")),
      #(swatch.Important("!important"), ansi.bold(ansi.red("!important"))),
      #(swatch.Comment("/* hi */"), ansi.italic(ansi.gray("/* hi */"))),
      #(swatch.Whitespace(" "), ansi.reset(" ")),
      #(swatch.Punctuation("{"), ansi.reset("{")),
      #(swatch.Other("@"), ansi.reset("@")),
    ],
    fn(row) {
      let #(token, expected) = row
      assert swatch.tokens_to_ansi([token]) == expected
    },
  )
}

// --- url() bodies -----------------------------------------------------------

pub fn url_unquoted_test() {
  let src = "a { background: url(http://example.com/x.png); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Function("url"))
  assert list.contains(tokens, swatch.String("http://example.com/x.png"))
  assert reassemble(tokens) == src
}

pub fn url_quoted_test() {
  let src = "a { background: url(\"x.png\"); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Function("url"))
  assert list.contains(tokens, swatch.String("\"x.png\""))
  assert reassemble(tokens) == src
}

pub fn url_uppercase_test() {
  let src = "a { background: URL(x.png); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Function("URL"))
  assert list.contains(tokens, swatch.String("x.png"))
}

// --- Numbers with exponents -------------------------------------------------

pub fn scientific_notation_test() {
  let tokens = swatch.to_tokens("a { z-index: 1e3; }")
  assert list.contains(tokens, swatch.Number("1e3"))
}

pub fn scientific_notation_signed_test() {
  let tokens = swatch.to_tokens("a { x: 1.5e-3; y: 2E+10; }")
  assert list.contains(tokens, swatch.Number("1.5e-3"))
  assert list.contains(tokens, swatch.Number("2E+10"))
}

pub fn exponent_without_digits_is_unit_test() {
  let tokens = swatch.to_tokens("a { x: 1e; }")
  assert list.contains(tokens, swatch.Number("1"))
  assert list.contains(tokens, swatch.Unit("e"))
}

// --- Non-ASCII identifiers --------------------------------------------------

pub fn non_ascii_identifier_in_value_test() {
  let tokens = swatch.to_tokens("a { color: 漢字; }")
  assert list.contains(tokens, swatch.Keyword("漢字"))
}

pub fn non_ascii_identifier_as_selector_test() {
  let tokens = swatch.to_tokens("日本語 { }")
  assert list.contains(tokens, swatch.Selector("日本語"))
}

// --- Case-insensitive !important --------------------------------------------

pub fn important_uppercase_test() {
  let tokens = swatch.to_tokens("a { color: red !IMPORTANT; }")
  assert list.contains(tokens, swatch.Important("!IMPORTANT"))
}

// --- CSS nesting ------------------------------------------------------------

pub fn nesting_ampersand_selector_test() {
  let tokens = swatch.to_tokens(".a { &:hover { color: red; } }")
  assert list.contains(tokens, swatch.Selector("&"))
  assert list.contains(tokens, swatch.PseudoSelector(":hover"))
}

pub fn nesting_resumes_property_mode_test() {
  let tokens = swatch.to_tokens(".a { &:hover { color: red; } padding: 10px; }")
  assert list.contains(tokens, swatch.Property("padding"))
}

pub fn nesting_bare_type_then_declaration_test() {
  // No `&` sigil — lookahead must promote `span` to Selector, not Property.
  let tokens = swatch.to_tokens(".a { span { color: red; } padding: 10px; }")
  assert list.contains(tokens, swatch.Selector("span"))
  assert !list.contains(tokens, swatch.Property("span"))
  assert list.contains(tokens, swatch.Property("padding"))
}

pub fn nesting_lookahead_does_not_misfire_on_pseudo_colon_test() {
  // The ambiguous `:` is skipped past; the run still ends in `{`.
  let tokens = swatch.to_tokens(".a { p:hover { color: red; } }")
  assert list.contains(tokens, swatch.Selector("p"))
}

pub fn inline_at_rule_resumes_property_mode_test() {
  let tokens = swatch.to_tokens(".a { @apply foo; color: red; }")
  assert list.contains(tokens, swatch.Property("color"))
}

// --- url() body escapes -----------------------------------------------------

pub fn url_with_escaped_space_test() {
  // §4.3.6: `\<space>` is a valid escape inside an unquoted url body — the
  // space mustn't terminate the URL. Whole body must surface as one String.
  let src = "a { background: url(file\\ name); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("file\\ name"))
  assert reassemble(tokens) == src
}

pub fn url_with_hex_escape_test() {
  // `\41 foo` is one escape (`A`) plus `foo` — the trailing space is absorbed
  // into the escape (§4.3.7).
  let src = "a { background: url(\\41 foo); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("\\41 foo"))
  assert reassemble(tokens) == src
}

// --- Positive-signed numbers ------------------------------------------------

pub fn positive_signed_number_test() {
  let tokens = swatch.to_tokens("a { margin: +5px; }")
  assert list.contains(tokens, swatch.Number("+5"))
  assert list.contains(tokens, swatch.Unit("px"))
}

pub fn plus_as_combinator_stays_operator_test() {
  // `+` followed by whitespace mustn't be misread as a number prefix.
  let tokens = swatch.to_tokens("a + b { color: red; }")
  assert list.contains(tokens, swatch.Operator("+"))
}

// --- :nth-child(An+B) micro-syntax ------------------------------------------

pub fn nth_child_n_plus_one_tokens_test() {
  // §4.3.12: `+1` is a signed `<number-token>`, not Operator + Number.
  let tokens = swatch.to_tokens(":nth-child(n+1)")
  assert list.contains(tokens, swatch.Selector("n"))
  assert list.contains(tokens, swatch.Number("+1"))
}

pub fn nth_child_2n_plus_one_tokens_test() {
  let tokens = swatch.to_tokens(":nth-child(2n+1)")
  assert list.contains(tokens, swatch.Number("2"))
  assert list.contains(tokens, swatch.Unit("n"))
  assert list.contains(tokens, swatch.Number("+1"))
}

pub fn nth_child_odd_test() {
  let tokens = swatch.to_tokens(":nth-child(odd)")
  assert list.contains(tokens, swatch.Selector("odd"))
}

pub fn nth_of_type_negative_n_plus_b_test() {
  // `-n` is one identifier (`-` then ident-start); `+3` is a signed number.
  let tokens = swatch.to_tokens(":nth-of-type(-n+3)")
  assert list.contains(tokens, swatch.Selector("-n"))
  assert list.contains(tokens, swatch.Number("+3"))
}

pub fn nth_child_negative_an_minus_b_test() {
  // `-2n-1` per §5.4.4 is one `<ndashdigit-dimension>`: `-` is ident-continue,
  // so the trailing `-1` is part of the unit, not a separate number.
  let tokens = swatch.to_tokens(":nth-child(-2n-1)")
  assert list.contains(tokens, swatch.Number("-2"))
  assert list.contains(tokens, swatch.Unit("n-1"))
  assert !list.contains(tokens, swatch.Number("-1"))
}

// --- @supports feature query ------------------------------------------------

pub fn supports_restores_at_rule_mode_after_parenthesis_test() {
  let tokens =
    swatch.to_tokens("@supports (display: grid) and (color: red) { a {} }")
  assert list.contains(tokens, swatch.Property("display"))
  // Value after the feature `:` stays a Keyword (formerly its own test).
  assert list.contains(tokens, swatch.Keyword("grid"))
  assert list.contains(tokens, swatch.Property("color"))
}

pub fn supports_selector_function_class_test() {
  // Conditional L4 `selector()` body is a selector list — `.foo` is a
  // ClassSelector, not Punctuation + Keyword.
  let src = "@supports selector(.foo) { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@supports"))
  assert list.contains(tokens, swatch.Function("selector"))
  assert list.contains(tokens, swatch.ClassSelector(".foo"))
  assert !list.contains(tokens, swatch.Keyword("foo"))
  assert reassemble(tokens) == src
}

pub fn supports_selector_function_type_test() {
  let tokens = swatch.to_tokens("@supports selector(p) { }")
  assert list.contains(tokens, swatch.Selector("p"))
  assert !list.contains(tokens, swatch.Keyword("p"))
}

pub fn supports_selector_function_pseudo_test() {
  let tokens = swatch.to_tokens("@supports selector(:hover) { }")
  assert list.contains(tokens, swatch.PseudoSelector(":hover"))
}

pub fn supports_selector_function_attribute_test() {
  let src = "@supports selector(a[type=\"text\"]) { }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Selector("a"))
  assert list.contains(tokens, swatch.AttributeName("type"))
  assert list.contains(tokens, swatch.String("\"text\""))
  assert reassemble(tokens) == src
}

pub fn supports_selector_then_feature_query_test() {
  // After `selector()` closes, AtRuleMode must be restored so `and (...)`
  // parses correctly.
  let src = "@supports selector(.a) and (display: grid) { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.Keyword("and"))
  assert list.contains(tokens, swatch.Property("display"))
  assert list.contains(tokens, swatch.Keyword("grid"))
  assert reassemble(tokens) == src
}

pub fn supports_selector_function_case_insensitive_test() {
  // Function and at-rule names are ASCII case-insensitive (§4.2).
  let tokens = swatch.to_tokens("@supports SELECTOR(.a) { }")
  assert list.contains(tokens, swatch.ClassSelector(".a"))

  let tokens2 = swatch.to_tokens("@Supports Selector(.a) { }")
  assert list.contains(tokens2, swatch.ClassSelector(".a"))
}

pub fn selector_function_outside_supports_stays_function_test() {
  // The SelectorMode flip is gated on `@supports`; elsewhere `foo` stays
  // a Keyword.
  let tokens = swatch.to_tokens("a { background: selector(foo); }")
  assert list.contains(tokens, swatch.Function("selector"))
  assert list.contains(tokens, swatch.Keyword("foo"))
  assert !list.contains(tokens, swatch.Selector("foo"))
}

pub fn supports_nested_grouping_keeps_property_test() {
  // Regression: nested grouping parens in an at-rule prelude must still
  // classify each declaration LHS as Property, not Keyword.
  let src = "@supports ((color: red) or (color: blue)) { .a {} }"
  let tokens = swatch.to_tokens(src)
  assert list.count(tokens, fn(t) { t == swatch.Property("color") }) == 2
  assert !list.contains(tokens, swatch.Keyword("color"))
  assert reassemble(tokens) == src
}

pub fn supports_nested_grouping_combinator_is_keyword_test() {
  // The combinator between sibling groups is still a feature-query keyword.
  let tokens = swatch.to_tokens("@supports ((color: red) or (color: blue)) {}")
  assert list.contains(tokens, swatch.Keyword("or"))
  assert !list.contains(tokens, swatch.Property("or"))
}

pub fn supports_selector_function_inside_grouping_test() {
  // Regression: the `selector()` flip must fire even inside an outer grouping
  // that already flipped to PropertyMode.
  let src = "@supports (selector(.foo)) { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.ClassSelector(".foo"))
  assert !list.contains(tokens, swatch.Keyword("foo"))
  assert reassemble(tokens) == src
}

pub fn supports_selector_function_pseudo_inside_grouping_test() {
  // The grouping `(` inside `selector(...)` must not flip back to PropertyMode;
  // selector context is preserved inside the function call.
  let tokens = swatch.to_tokens("@supports selector(:not(.a)) {}")
  assert list.contains(tokens, swatch.PseudoSelector(":not"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
}

// --- CSS escape sequences in identifiers ------------------------------------

pub fn dash_then_escape_starts_identifier_test() {
  // §4.3.9: `-` followed by a valid escape starts one identifier.
  let src = "-\\41 foo { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Selector("-\\41 foo"))
  assert !list.contains(tokens, swatch.Operator("-"))
  assert reassemble(tokens) == src
}

pub fn dash_then_escape_literal_starts_identifier_test() {
  // `\<space>` is a §4.3.7 literal escape; `-\<space>x` is one identifier.
  let tokens = swatch.to_tokens("-\\ x { color: red; }")
  assert list.contains(tokens, swatch.Selector("-\\ x"))
  assert !list.contains(tokens, swatch.Operator("-"))
}

pub fn dash_then_invalid_escape_stays_operator_test() {
  // `\<newline>` isn't a valid escape (§4.3.7), so `-` falls back to Operator.
  let src = "a - \\\n b"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Operator("-"))
  assert reassemble(tokens) == src
}

pub fn css_escape_starts_identifier_test() {
  let tokens = swatch.to_tokens("\\41 { color: red; }")
  assert list.contains(tokens, swatch.Selector("\\41 "))
}

pub fn mid_identifier_backslash_newline_terminates_identifier_test() {
  // §4.3.11: `\<newline>` mid-identifier isn't a valid escape, so the ident
  // ends at the `\` and the backslash falls back to a delim.
  let src = "foo\\\n"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Selector("foo"))
  assert list.contains(tokens, swatch.Other("\\"))
  assert reassemble(tokens) == src
}

// --- Hex color validation ---------------------------------------------------

pub fn valid_hex_3_test() {
  let tokens = swatch.to_tokens("a { color: #fff; }")
  assert list.contains(tokens, swatch.HexColor("#fff"))
}

pub fn valid_hex_8_test() {
  let tokens = swatch.to_tokens("a { color: #ff0000aa; }")
  assert list.contains(tokens, swatch.HexColor("#ff0000aa"))
}

pub fn invalid_hex_falls_back_to_other_test() {
  let tokens = swatch.to_tokens("a { color: #xyz; }")
  assert !list.contains(tokens, swatch.HexColor("#xyz"))
  assert list.contains(tokens, swatch.Other("#xyz"))
}

pub fn invalid_hex_wrong_length_test() {
  let tokens = swatch.to_tokens("a { color: #ff; }")
  assert !list.contains(tokens, swatch.HexColor("#ff"))
}

// --- !important with whitespace ---------------------------------------------

pub fn important_with_whitespace_emits_important_test() {
  let tokens = swatch.to_tokens("a { color: red ! important; }")
  assert list.contains(tokens, swatch.Important("! important"))
}

// --- String newline termination (§4.3.5) ------------------------------------

pub fn string_bare_newline_terminates_test() {
  // A bare newline ends the string and stays in the input (tokenizing as
  // whitespace); downstream content tokenizes normally.
  let src = "a { content: \"foo\nbar\"; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("\"foo"))
  assert list.contains(tokens, swatch.Keyword("bar"))
  assert reassemble(tokens) == src
}

pub fn string_line_continuation_test() {
  // §4.3.7: `\<newline>` is a valid escape — the string continues across it.
  let src = "a { content: \"foo\\\nbar\"; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("\"foo\\\nbar\""))
  assert reassemble(tokens) == src
}

pub fn string_crlf_terminates_test() {
  // `\r\n` is one extended grapheme cluster — must also terminate the string.
  let src = "a { content: \"foo\r\nbar\"; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("\"foo"))
  assert reassemble(tokens) == src
}

pub fn string_in_attribute_selector_keeps_newline_test() {
  // Attribute-selector inner strings stay lenient so a bare newline doesn't
  // fragment the surrounding `[...]`.
  let src = "[a=\"x\ny\"]"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("\"x\ny\""))
  assert reassemble(tokens) == src
}

// --- Compound selectors -----------------------------------------------------

pub fn compound_element_class_test() {
  let tokens = swatch.to_tokens("div.foo { }")
  assert list.contains(tokens, swatch.Selector("div"))
  assert list.contains(tokens, swatch.ClassSelector(".foo"))
}

pub fn stacked_class_selectors_test() {
  let tokens = swatch.to_tokens(".a.b { }")
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.ClassSelector(".b"))
}

pub fn universal_then_class_test() {
  let tokens = swatch.to_tokens("*.foo { }")
  assert list.contains(tokens, swatch.Selector("*"))
  assert list.contains(tokens, swatch.ClassSelector(".foo"))
}

// --- Functional pseudo-classes ----------------------------------------------

pub fn functional_pseudo_not_test() {
  let src = ":not(.foo) { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.PseudoSelector(":not"))
  assert list.contains(tokens, swatch.ClassSelector(".foo"))
  assert reassemble(tokens) == src
}

pub fn functional_pseudo_is_test() {
  let tokens = swatch.to_tokens(":is(a, b) { }")
  assert list.contains(tokens, swatch.PseudoSelector(":is"))
  assert list.contains(tokens, swatch.Selector("a"))
  assert list.contains(tokens, swatch.Selector("b"))
}

pub fn functional_pseudo_has_test() {
  let tokens = swatch.to_tokens(":has(> img) { }")
  assert list.contains(tokens, swatch.PseudoSelector(":has"))
  assert list.contains(tokens, swatch.Operator(">"))
  assert list.contains(tokens, swatch.Selector("img"))
}

pub fn nested_pseudo_test() {
  let tokens = swatch.to_tokens(":is(:hover) { }")
  assert list.contains(tokens, swatch.PseudoSelector(":is"))
  assert list.contains(tokens, swatch.PseudoSelector(":hover"))
}

// --- MQ4 range syntax -------------------------------------------------------

pub fn media_range_lt_test() {
  let src = "@media (width < 600px) { }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Operator("<"))
  assert reassemble(tokens) == src
}

pub fn media_range_lte_test() {
  let src = "@media (400px <= width <= 600px) { }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Operator("<="))
  assert reassemble(tokens) == src
}

pub fn media_range_gte_test() {
  let src = "@media (width >= 400px) { }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Operator(">="))
  assert reassemble(tokens) == src
}

pub fn child_combinator_still_works_test() {
  // `>` not followed by `=` stays the child combinator (not `>=`).
  let tokens = swatch.to_tokens("a > b { }")
  assert list.contains(tokens, swatch.Operator(">"))
  assert !list.contains(tokens, swatch.Operator(">="))
}

// --- Modern at-rules (@container, @layer) -----------------------------------

pub fn at_container_test() {
  let tokens =
    swatch.to_tokens(
      "@container card (min-width: 400px) { .a { color: red; } }",
    )
  assert list.contains(tokens, swatch.AtRule("@container"))
  assert list.contains(tokens, swatch.Keyword("card"))
  assert list.contains(tokens, swatch.Property("min-width"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.Property("color"))
}

pub fn at_layer_block_test() {
  let tokens = swatch.to_tokens("@layer base { .a { color: red; } }")
  assert list.contains(tokens, swatch.AtRule("@layer"))
  assert list.contains(tokens, swatch.Keyword("base"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.Property("color"))
}

pub fn at_layer_statement_test() {
  let tokens = swatch.to_tokens("@layer reset, base, theme;")
  assert list.contains(tokens, swatch.AtRule("@layer"))
  assert list.contains(tokens, swatch.Keyword("reset"))
  assert list.contains(tokens, swatch.Keyword("base"))
  assert list.contains(tokens, swatch.Keyword("theme"))
}

pub fn at_position_try_declarations_test() {
  // `@position-try` body holds descriptors, not nested rules.
  let tokens = swatch.to_tokens("@position-try --foo { top: 0; left: 0; }")
  assert list.contains(tokens, swatch.AtRule("@position-try"))
  assert list.contains(tokens, swatch.Property("top"))
  assert list.contains(tokens, swatch.Property("left"))
}

pub fn vendor_prefixed_at_rule_test() {
  // §4.3.9: `-` then ident-start counts as starting an ident sequence.
  let tokens = swatch.to_tokens("@-webkit-keyframes spin { }")
  assert list.contains(tokens, swatch.AtRule("@-webkit-keyframes"))
}

pub fn bare_at_is_other_test() {
  // `@` not followed by an ident sequence is a delim → Other.
  let tokens = swatch.to_tokens("@5px")
  assert list.contains(tokens, swatch.Other("@"))
  assert !list.contains(tokens, swatch.AtRule("@5px"))
}

// --- Number parsing: at most one dot ----------------------------------------

pub fn multi_dot_number_splits_test() {
  // §4.3.12: at most one dot per number — `1.2.3` splits.
  let tokens = swatch.to_tokens("a { x: 1.2.3; }")
  assert list.contains(tokens, swatch.Number("1.2"))
  assert list.contains(tokens, swatch.Number(".3"))
}

pub fn leading_dot_number_test() {
  let tokens = swatch.to_tokens("a { margin: .5em; }")
  assert list.contains(tokens, swatch.Number(".5"))
  assert list.contains(tokens, swatch.Unit("em"))
}

// --- Brackets outside selector contexts (grid line names, etc.) -------------

pub fn grid_line_names_are_not_attribute_selectors_test() {
  // `[…]` in value position is grid line names, not an attribute selector —
  // contents stay `Keyword`s.
  let src = "a { grid-template-columns: [start] 1fr [end]; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Punctuation("["))
  assert list.contains(tokens, swatch.Punctuation("]"))
  assert list.contains(tokens, swatch.Keyword("start"))
  assert list.contains(tokens, swatch.Keyword("end"))
  assert !list.contains(tokens, swatch.AttributeName("start"))
  assert !list.contains(tokens, swatch.AttributeName("end"))
  assert reassemble(tokens) == src
}

pub fn attribute_selector_still_works_in_selector_position_test() {
  // Regression guard for the `[` SelectorMode gate.
  let tokens = swatch.to_tokens("a[type=\"text\"] { color: red; }")
  assert list.contains(tokens, swatch.AttributeName("type"))
  assert list.contains(tokens, swatch.String("\"text\""))
}

// --- <unicode-range-token> --------------------------------------------------

pub fn unicode_range_single_test() {
  let tokens = swatch.to_tokens("@font-face { unicode-range: U+26; }")
  assert list.contains(tokens, swatch.Keyword("U+26"))
}

pub fn unicode_range_pair_test() {
  let src = "@font-face { unicode-range: U+0025-00FF; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Keyword("U+0025-00FF"))
  assert reassemble(tokens) == src
}

pub fn unicode_range_wildcard_test() {
  let tokens = swatch.to_tokens("@font-face { unicode-range: U+4??; }")
  assert list.contains(tokens, swatch.Keyword("U+4??"))
}

pub fn unicode_range_lowercase_test() {
  let tokens = swatch.to_tokens("@font-face { unicode-range: u+0-7f; }")
  assert list.contains(tokens, swatch.Keyword("u+0-7f"))
}

pub fn unicode_range_list_test() {
  let src = "@font-face { unicode-range: U+0025, U+0030-0050; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Keyword("U+0025"))
  assert list.contains(tokens, swatch.Keyword("U+0030-0050"))
  assert reassemble(tokens) == src
}

pub fn identifier_starting_with_u_is_not_unicode_range_test() {
  // Only `u`/`U` then `+<hex|?>` triggers the range token.
  let tokens = swatch.to_tokens("a { color: urgent; }")
  assert list.contains(tokens, swatch.Keyword("urgent"))
}

pub fn unicode_range_in_property_position_unaffected_test() {
  // Range detection is gated on ValueMode.
  let tokens = swatch.to_tokens("u { color: red; }")
  assert list.contains(tokens, swatch.Selector("u"))
}

pub fn unicode_range_trailing_wildcards_only_test() {
  // `?` may follow hex digits but a hex digit must not follow `?`. So `U+?4`
  // stops the range at the `?` — the `4` tokenizes separately.
  let src = "@font-face { unicode-range: U+?4; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Keyword("U+?"))
  assert list.contains(tokens, swatch.Number("4"))
  assert reassemble(tokens) == src
}

pub fn unicode_range_all_wildcards_test() {
  // `U+????` is "any code point in 0..F" — pure-wildcard runs are valid.
  let tokens = swatch.to_tokens("@font-face { unicode-range: U+????; }")
  assert list.contains(tokens, swatch.Keyword("U+????"))
}

// --- @font-feature-values family --------------------------------------------

pub fn font_feature_values_nested_styleset_test() {
  // Outer body holds at-rules; nested `@styleset` body holds declarations.
  let src = "@font-feature-values Lato { @styleset { nice: 12; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@font-feature-values"))
  assert list.contains(tokens, swatch.AtRule("@styleset"))
  assert list.contains(tokens, swatch.Property("nice"))
  assert list.contains(tokens, swatch.Number("12"))
  assert reassemble(tokens) == src
}

pub fn nested_media_in_media_test() {
  // brace_stack and at_rule reset survive arbitrary nesting depth.
  let src = "@media print { @media (color) { p { color: black; } } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@media"))
  assert list.contains(tokens, swatch.Property("color"))
  assert list.contains(tokens, swatch.Selector("p"))
  assert reassemble(tokens) == src
}

// --- <CDO-token> / <CDC-token> ----------------------------------------------

pub fn cdo_token_test() {
  // Vestigial HTML-comment markers — surfaced as Comment.
  let tokens = swatch.to_tokens("<!-- .a { } -->")
  assert list.contains(tokens, swatch.Comment("<!--"))
  assert list.contains(tokens, swatch.Comment("-->"))
}

// --- @page pseudo selectors -------------------------------------------------

pub fn at_page_pseudo_first_test() {
  // `:` in an at-rule prelude introduces a pseudo selector.
  let tokens = swatch.to_tokens("@page :first { margin: 0; }")
  assert list.contains(tokens, swatch.AtRule("@page"))
  assert list.contains(tokens, swatch.PseudoSelector(":first"))
  assert list.contains(tokens, swatch.Property("margin"))
}

// --- @scope selector-list parentheses ---------------------------------------

pub fn at_scope_root_and_bare_declaration_test() {
  // CSS Cascading L6: `@scope` prelude is a selector list and the body
  // allows bare declarations on the root.
  let tokens = swatch.to_tokens("@scope (.a) { color: red; }")
  assert list.contains(tokens, swatch.AtRule("@scope"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.Property("color"))
  assert list.contains(tokens, swatch.Keyword("red"))
  assert !list.contains(tokens, swatch.Selector("color"))
}

pub fn at_scope_to_keyword_test() {
  let src = "@scope (.a) to (.b) { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Keyword("to"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.ClassSelector(".b"))
  assert reassemble(tokens) == src
}

pub fn at_scope_bare_type_selector_test() {
  // The `@scope` prelude holds selectors, so a bare type is a Selector.
  let tokens = swatch.to_tokens("@scope (article) { color: red; }")
  assert list.contains(tokens, swatch.Selector("article"))
  assert !list.contains(tokens, swatch.Property("article"))
}

pub fn at_scope_mixed_body_test() {
  let src = "@scope (.a) { color: red; .nested { padding: 0; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Property("color"))
  assert list.contains(tokens, swatch.ClassSelector(".nested"))
  assert list.contains(tokens, swatch.Property("padding"))
  assert reassemble(tokens) == src
}

// --- CRLF line endings (one extended grapheme cluster) ----------------------

pub fn crlf_is_whitespace_test() {
  // `\r\n` is one grapheme cluster — must classify as Whitespace, not Other.
  let src = "a {\r\n  color: red;\r\n}"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Whitespace("\r\n  "))
  assert !list.contains(tokens, swatch.Other("\r\n"))
  assert reassemble(tokens) == src
}

pub fn bare_cr_is_whitespace_test() {
  let src = "a\rb"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Whitespace("\r"))
  assert reassemble(tokens) == src
}

pub fn hex_escape_absorbs_crlf_trailing_whitespace_test() {
  // §4.3.7: a hex escape absorbs one trailing whitespace unit; `\r\n` is one
  // such unit, so `\41` + CRLF stays inside the identifier (one Selector).
  let src = "a\\41\r\nb"
  assert swatch.to_tokens(src) == [swatch.Selector("a\\41\r\nb")]
}

pub fn string_line_continuation_crlf_test() {
  // §4.3.7: `\<newline>` is a valid escape and `\r\n` is one newline, so the
  // string continues across the CRLF.
  let src = "a { content: \"foo\\\r\nbar\"; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.String("\"foo\\\r\nbar\""))
  assert reassemble(tokens) == src
}

// --- Dotted at-rule names (e.g. `@layer base.tokens.colors`) ----------------

pub fn at_layer_dotted_name_test() {
  // `.` is gated on SelectorMode; in an at-rule prelude it's a separator.
  let src = "@layer base.tokens.colors { }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@layer"))
  assert list.contains(tokens, swatch.Keyword("base"))
  assert list.contains(tokens, swatch.Punctuation("."))
  assert list.contains(tokens, swatch.Keyword("tokens"))
  assert list.contains(tokens, swatch.Keyword("colors"))
  assert !list.contains(tokens, swatch.ClassSelector(".tokens"))
  assert reassemble(tokens) == src
}

// --- :nth-child(An+B of S) — Selectors L4 -----------------------------------

pub fn nth_child_of_selector_round_trip_test() {
  // `(... of S)` extends An+B with a selector list — `.a` is a ClassSelector.
  let src = ":nth-child(2n+1 of .a) { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.PseudoSelector(":nth-child"))
  assert list.contains(tokens, swatch.Number("2"))
  assert list.contains(tokens, swatch.Unit("n"))
  assert list.contains(tokens, swatch.Number("+1"))
  assert list.contains(tokens, swatch.Selector("of"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert reassemble(tokens) == src
}

// --- CSS Nesting beyond the bare-identifier prelude -------------------------

pub fn nesting_pseudo_class_start_test() {
  // `:` lookahead must promote PropertyMode → SelectorMode.
  let src = ".a { :hover { color: red; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.PseudoSelector(":hover"))
  assert list.contains(tokens, swatch.Property("color"))
  assert reassemble(tokens) == src
}

pub fn nesting_id_selector_start_test() {
  let src = ".a { #sub { color: red; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.IdSelector("#sub"))
  assert !list.contains(tokens, swatch.Other("#sub"))
  assert reassemble(tokens) == src
}

pub fn nesting_universal_start_test() {
  let src = ".a { *.foo { color: red; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Selector("*"))
  assert list.contains(tokens, swatch.ClassSelector(".foo"))
  assert !list.contains(tokens, swatch.Operator("*"))
  assert reassemble(tokens) == src
}

pub fn nesting_attribute_selector_start_test() {
  let src = ".a { [role=\"x\"] { color: red; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AttributeName("role"))
  assert list.contains(tokens, swatch.String("\"x\""))
  assert reassemble(tokens) == src
}

pub fn nesting_class_selector_start_test() {
  let src = ".a { .nested { color: red; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.ClassSelector(".nested"))
  assert reassemble(tokens) == src
}

pub fn nesting_chained_after_pseudo_start_test() {
  // After promotion, the rest of the prelude continues as selectors.
  let tokens = swatch.to_tokens(".a { :hover, p { color: red; } }")
  assert list.contains(tokens, swatch.PseudoSelector(":hover"))
  assert list.contains(tokens, swatch.Selector("p"))
}

pub fn nesting_attribute_chained_after_test() {
  // After promotion via `[`, trailing `.active` is a ClassSelector.
  let tokens = swatch.to_tokens(".a { [role=\"x\"].active { color: red; } }")
  assert list.contains(tokens, swatch.AttributeName("role"))
  assert list.contains(tokens, swatch.ClassSelector(".active"))
}

// A nested-rule prelude is classified correctly regardless of length: the
// one-pass annotation has no lookahead budget (the old scan was capped and fell
// back to Property past it), so the leading `.x` stays a ClassSelector at any
// depth. Stack-safety at scale is covered by `annotate_nested_js_stack_safe`.
pub fn very_long_nested_prelude_is_class_selector_test() {
  // ~18000 lex tokens (9000 `.x`), well past the old 16384-token cap.
  let prelude = string.repeat(".x", 9000)
  let src = ".outer { " <> prelude <> " { color: red; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.ClassSelector(".x"))
  assert !list.contains(tokens, swatch.Property("x"))
  assert reassemble(tokens) == src
}

// Regression: declaration `:` must not be misread as a pseudo-class.
pub fn declaration_colon_is_not_pseudo_test() {
  let tokens = swatch.to_tokens(".a { color: red; }")
  assert list.contains(tokens, swatch.Property("color"))
  assert list.contains(tokens, swatch.Keyword("red"))
  assert !list.contains(tokens, swatch.PseudoSelector(":red"))
}

// --- Modern color function syntax -------------------------------------------

pub fn rgb_space_separated_syntax_test() {
  let src = "a { color: rgb(255 0 0 / 0.5); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Function("rgb"))
  assert list.contains(tokens, swatch.Number("255"))
  assert list.contains(tokens, swatch.Number("0"))
  assert list.contains(tokens, swatch.Operator("/"))
  assert list.contains(tokens, swatch.Number("0.5"))
  assert reassemble(tokens) == src
}

pub fn oklch_color_test() {
  let src = "a { color: oklch(70% 0.15 200); }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Function("oklch"))
  assert list.contains(tokens, swatch.Number("70"))
  assert list.contains(tokens, swatch.Unit("%"))
  assert list.contains(tokens, swatch.Number("0.15"))
  assert list.contains(tokens, swatch.Number("200"))
  assert reassemble(tokens) == src
}

pub fn hsl_legacy_test() {
  let tokens = swatch.to_tokens("a { color: hsl(120, 50%, 50%); }")
  assert list.contains(tokens, swatch.Function("hsl"))
  assert list.contains(tokens, swatch.Number("120"))
  assert list.contains(tokens, swatch.Number("50"))
  assert list.contains(tokens, swatch.Unit("%"))
}

// --- Case-insensitive at-rule names -----------------------------------------

pub fn at_rule_uppercase_takes_declarations_test() {
  // §4.2: at-keywords are ASCII case-insensitive.
  let tokens = swatch.to_tokens("@FONT-FACE { font-family: \"X\"; }")
  assert list.contains(tokens, swatch.AtRule("@FONT-FACE"))
  assert list.contains(tokens, swatch.Property("font-family"))
}

pub fn at_rule_mixed_case_scope_holds_selectors_test() {
  let tokens = swatch.to_tokens("@Scope (article) { color: red; }")
  assert list.contains(tokens, swatch.AtRule("@Scope"))
  assert list.contains(tokens, swatch.Selector("article"))
  assert !list.contains(tokens, swatch.Property("article"))
}

// --- @page margin at-rules --------------------------------------------------

pub fn page_margin_at_rule_test() {
  // `@top-left` etc. inside `@page` have declaration-list bodies.
  let src =
    "@page { @top-left { content: \"x\"; } @bottom-right { content: \"y\"; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@page"))
  assert list.contains(tokens, swatch.AtRule("@top-left"))
  assert list.contains(tokens, swatch.AtRule("@bottom-right"))
  assert list.contains(tokens, swatch.Property("content"))
  assert reassemble(tokens) == src
}

// --- Attribute selector body with escapes -----------------------------------

pub fn attribute_selector_escaped_close_bracket_test() {
  // `\]` is part of the attribute name, not a closer.
  let src = "[a\\]b=\"x\"] { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AttributeName("a\\]b"))
  assert list.contains(tokens, swatch.String("\"x\""))
  assert reassemble(tokens) == src
}

// --- !important with comments -----------------------------------------------

pub fn important_with_comment_test() {
  let src = "a { color: red ! /* eh */ important; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Important("! /* eh */ important"))
  assert reassemble(tokens) == src
}

pub fn important_with_only_comment_test() {
  let src = "a { color: red !/* eh */important; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Important("!/* eh */important"))
  assert reassemble(tokens) == src
}

// --- Pipe: namespace separator (`|`) and column combinator (`||`) -----------

pub fn namespace_separator_test() {
  // CSS Namespaces L3: `svg|circle` is one qualified-name selector.
  let src = "svg|circle { fill: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Selector("svg"))
  assert list.contains(tokens, swatch.Operator("|"))
  assert list.contains(tokens, swatch.Selector("circle"))
  assert reassemble(tokens) == src
}

pub fn column_combinator_test() {
  // Selectors L4 `||` column combinator.
  let src = "col || td { color: red; }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Selector("col"))
  assert list.contains(tokens, swatch.Operator("||"))
  assert list.contains(tokens, swatch.Selector("td"))
  assert reassemble(tokens) == src
}

pub fn column_combinator_no_space_test() {
  let tokens = swatch.to_tokens("col||td { }")
  assert list.contains(tokens, swatch.Operator("||"))
  assert !list.contains(tokens, swatch.Other("|"))
}

// --- @container style() and scroll-state() — Conditional L5 -----------------

pub fn container_style_function_test() {
  // `style()` holds a single declaration — LHS classifies as Property.
  let src = "@container style(color: red) { .a { padding: 0; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.AtRule("@container"))
  assert list.contains(tokens, swatch.Function("style"))
  assert list.contains(tokens, swatch.Property("color"))
  assert list.contains(tokens, swatch.Keyword("red"))
  assert !list.contains(tokens, swatch.Keyword("color"))
  assert reassemble(tokens) == src
}

pub fn container_style_custom_property_test() {
  // The `--` arm handles this.
  let tokens = swatch.to_tokens("@container style(--theme: dark) { }")
  assert list.contains(tokens, swatch.Variable("--theme"))
  assert list.contains(tokens, swatch.Keyword("dark"))
}

pub fn container_scroll_state_with_value_test() {
  let src = "@container scroll-state(stuck: top) { }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Function("scroll-state"))
  assert list.contains(tokens, swatch.Property("stuck"))
  assert list.contains(tokens, swatch.Keyword("top"))
  assert reassemble(tokens) == src
}

pub fn container_scroll_state_boolean_test() {
  // Boolean form has no `:` — the feature name still classifies as Property.
  let tokens = swatch.to_tokens("@container scroll-state(stuck) { }")
  assert list.contains(tokens, swatch.Property("stuck"))
}

pub fn container_style_restores_at_rule_mode_test() {
  // After `style()` closes, AtRuleMode must restore so a trailing container
  // name plus the body declarations parse correctly.
  let src = "@container card style(color: red) { .a { padding: 0; } }"
  let tokens = swatch.to_tokens(src)
  assert list.contains(tokens, swatch.Keyword("card"))
  assert list.contains(tokens, swatch.Property("color"))
  assert list.contains(tokens, swatch.ClassSelector(".a"))
  assert list.contains(tokens, swatch.Property("padding"))
  assert reassemble(tokens) == src
}

pub fn container_style_function_case_insensitive_test() {
  // Function and at-rule names are ASCII case-insensitive (§4.2).
  let tokens = swatch.to_tokens("@CONTAINER STYLE(color: red) { }")
  assert list.contains(tokens, swatch.Property("color"))

  let tokens2 = swatch.to_tokens("@Container Style(color: red) { }")
  assert list.contains(tokens2, swatch.Property("color"))
}

pub fn style_function_outside_container_stays_keyword_test() {
  // The PropertyMode flip is gated on `@container`; elsewhere `color` inside
  // a `style()` call stays a Keyword.
  let tokens = swatch.to_tokens("a { background: style(color: red); }")
  assert list.contains(tokens, swatch.Function("style"))
  assert list.contains(tokens, swatch.Keyword("color"))
  assert !list.contains(tokens, swatch.Property("color"))
}

// --- Additive API: to_source / token_to_source / tokens_to_* ---------------------

pub fn token_to_source_returns_verbatim_payload_test() {
  // Each variant's text is the exact source slice, sigils and all.
  assert swatch.token_to_source(swatch.ClassSelector(".btn")) == ".btn"
  assert swatch.token_to_source(swatch.Comment("/* x */")) == "/* x */"
  assert swatch.token_to_source(swatch.String("\"hi\"")) == "\"hi\""
  assert swatch.token_to_source(swatch.Whitespace("\n  ")) == "\n  "
}

pub fn to_source_is_inverse_of_to_tokens_test() {
  let src = "@media (min-width: 600px) { .a::before { content: \"x\"; } }"
  assert swatch.to_source(swatch.to_tokens(src)) == src
}

pub fn to_source_empty_test() {
  assert swatch.to_source([]) == ""
}

pub fn tokens_to_html_matches_to_html_test() {
  // The pre-tokenized path must match the source-taking entry point exactly.
  let src = ".btn { color: red; }"
  assert swatch.tokens_to_html(swatch.to_tokens(src)) == swatch.to_html(src)
}

pub fn tokens_to_ansi_matches_to_ansi_test() {
  let src = ".btn { color: red; }"
  assert swatch.tokens_to_ansi(swatch.to_tokens(src)) == swatch.to_ansi(src)
}

// --- Helpers ----------------------------------------------------------------

// Round-trip helper. Delegates to `to_source`, so every `reassemble(...)`
// assert also pins the public API to the round-trip invariant.
fn reassemble(tokens: List(swatch.Token)) -> String {
  swatch.to_source(tokens)
}
