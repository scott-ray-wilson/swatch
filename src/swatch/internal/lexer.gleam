//// CSS Syntax §4 lexer — context-free tokenization. Internal module.
////
//// `lex` turns source into a flat list of `LexToken`s, one per §4 token (plus
//// comments and the vestigial CDO/CDC markers §4 discards). It has no notion
//// of context, so `lex_to_source(lex(s)) == s` for any `s`; the classifier
//// adds context.
////
//// Two departures from textbook §4, both so the classifier can reproduce the
//// pre-split output byte-for-byte:
////
////   - `Dimension`/`Percentage` carry number and unit split apart (the
////     classifier emits them as separate `Number` + `Unit`).
////   - `Urange` is recognized here, not coalesced in the classifier — the
////     urange grammar caps hex runs at 6 and §4 numbers don't, so they'd draw
////     different boundaries.
////
//// The bracket-nesting depth is threaded as structural state: inside `[...]`
//// strings are lexed leniently (a bare newline doesn't end them) so a `]`
//// inside an attribute-selector string isn't mistaken for the closer.
//// Outside, strings follow §4.3.5.

import gleam/bit_array
import gleam/list
import gleam/string

pub type LexToken {
  LexWhitespace(String)
  LexComment(String)
  LexCdo
  LexCdc
  LexString(String)
  LexHash(String)
  LexAtKeyword(String)
  LexIdent(String)
  LexFunction(String)
  LexUrlBody(String)
  LexNumber(String)
  LexDimension(number: String, unit: String)
  LexPercentage(number: String)
  LexUrange(String)
  LexDelim(String)
  LexColon
  LexSemicolon
  LexComma
  LexOpenParen
  LexCloseParen
  LexOpenBracket
  LexCloseBracket
  LexOpenBrace
  LexCloseBrace
}

// Verbatim source text a lex token was cut from.
pub fn lex_token_to_source(token: LexToken) -> String {
  case token {
    LexWhitespace(s) -> s
    LexComment(s) -> s
    LexCdo -> "<!--"
    LexCdc -> "-->"
    LexString(s) -> s
    LexHash(s) -> s
    LexAtKeyword(s) -> s
    LexIdent(s) -> s
    LexFunction(s) -> s
    LexUrlBody(s) -> s
    LexNumber(s) -> s
    LexDimension(number, unit) -> number <> unit
    LexPercentage(number) -> number <> "%"
    LexUrange(s) -> s
    LexDelim(s) -> s
    LexColon -> ":"
    LexSemicolon -> ";"
    LexComma -> ","
    LexOpenParen -> "("
    LexCloseParen -> ")"
    LexOpenBracket -> "["
    LexCloseBracket -> "]"
    LexOpenBrace -> "{"
    LexCloseBrace -> "}"
  }
}

pub fn lex(code: String) -> List(LexToken) {
  lex_loop(bit_array.from_string(code), 0, [])
}

// Concatenate a lex-token list back into source. Exposed for the round-trip
// property test.
pub fn lex_to_source(tokens: List(LexToken)) -> String {
  tokens
  |> list.map(lex_token_to_source)
  |> string.concat
}

fn lex_loop(
  code: BitArray,
  bracket_depth: Int,
  out: List(LexToken),
) -> List(LexToken) {
  case code {
    <<>> -> list.reverse(out)
    <<"/*", rest:bits>> -> {
      let #(body, rest2) = take_until(rest)
      lex_loop(rest2, bracket_depth, [LexComment("/*" <> body), ..out])
    }
    <<"<!--", rest:bits>> -> lex_loop(rest, bracket_depth, [LexCdo, ..out])
    <<"-->", rest:bits>> -> lex_loop(rest, bracket_depth, [LexCdc, ..out])
    <<"\"", rest:bits>> -> {
      let #(body, rest2) = lex_string(rest, "\"", bracket_depth)
      lex_loop(rest2, bracket_depth, [LexString("\"" <> body), ..out])
    }
    <<"'", rest:bits>> -> {
      let #(body, rest2) = lex_string(rest, "'", bracket_depth)
      lex_loop(rest2, bracket_depth, [LexString("'" <> body), ..out])
    }
    _ ->
      case pop_codepoint(code) {
        Error(_) -> list.reverse(out)
        Ok(#(char, rest)) -> {
          // `lex_step` returns rather than recursing, keeping `lex_loop` a
          // direct self-tail-call — Gleam only TCOs direct self-recursion, so a
          // mutual cycle would overflow the JS stack on long input.
          let #(rest2, depth2, out2) = lex_step(char, rest, bracket_depth, out)
          lex_loop(rest2, depth2, out2)
        }
      }
  }
}

// Inside `[...]` strings are lenient (kept whole across bare newlines); outside
// they follow §4.3.5 and terminate at a bare newline.
fn lex_string(
  input: BitArray,
  quote: String,
  bracket_depth: Int,
) -> #(String, BitArray) {
  case bracket_depth > 0 {
    True -> take_quoted(input, quote)
    False -> take_string(input, quote)
  }
}

// One scanning step: classify the leading codepoint into lex token(s) and
// return the remaining input + bracket depth. Never calls `lex_loop` (see the
// TCO note there).
fn lex_step(
  char: String,
  rest: BitArray,
  bracket_depth: Int,
  out: List(LexToken),
) -> #(BitArray, Int, List(LexToken)) {
  case char {
    " " | "\t" | "\n" | "\r" | "\f" | "\r\n" -> {
      let #(whitespace, rest2) = take_whitespace(rest, char)
      #(rest2, bracket_depth, [LexWhitespace(whitespace), ..out])
    }

    "{" -> #(rest, bracket_depth, [LexOpenBrace, ..out])
    "}" -> #(rest, bracket_depth, [LexCloseBrace, ..out])
    "(" -> #(rest, bracket_depth, [LexOpenParen, ..out])
    ")" -> #(rest, bracket_depth, [LexCloseParen, ..out])
    "[" -> #(rest, bracket_depth + 1, [LexOpenBracket, ..out])
    "]" -> #(rest, int_max(bracket_depth - 1, 0), [LexCloseBracket, ..out])
    ":" -> #(rest, bracket_depth, [LexColon, ..out])
    ";" -> #(rest, bracket_depth, [LexSemicolon, ..out])
    "," -> #(rest, bracket_depth, [LexComma, ..out])

    "@" ->
      case starts_identifier_sequence(rest) {
        True -> {
          let #(name, rest2) = take_identifier(rest, "")
          #(rest2, bracket_depth, [LexAtKeyword("@" <> name), ..out])
        }
        False -> #(rest, bracket_depth, [LexDelim("@"), ..out])
      }

    "#" -> {
      let #(name, rest2) = take_identifier(rest, "")
      case name {
        "" -> #(rest, bracket_depth, [LexDelim("#"), ..out])
        _ -> #(rest2, bracket_depth, [LexHash("#" <> name), ..out])
      }
    }

    "." ->
      case pop_codepoint(rest) {
        Ok(#(next, _)) ->
          case is_digit(next) {
            True -> {
              let #(num, rest2) = take_number(rest, ".")
              let #(token, rest3) = lex_number_token(num, rest2)
              #(rest3, bracket_depth, [token, ..out])
            }
            False -> #(rest, bracket_depth, [LexDelim("."), ..out])
          }
        Error(_) -> #(rest, bracket_depth, [LexDelim("."), ..out])
      }

    "-" ->
      case would_start_number(rest) {
        True -> {
          let #(num, rest2) = take_number(rest, "-")
          let #(token, rest3) = lex_number_token(num, rest2)
          #(rest3, bracket_depth, [token, ..out])
        }
        False ->
          case starts_identifier_sequence(rest) {
            True -> {
              let #(name, rest2) = take_identifier(rest, "-")
              lex_ident_or_function(name, rest2, bracket_depth, out)
            }
            False -> #(rest, bracket_depth, [LexDelim("-"), ..out])
          }
      }

    "+" ->
      case would_start_number(rest) {
        True -> {
          let #(num, rest2) = take_number(rest, "+")
          let #(token, rest3) = lex_number_token(num, rest2)
          #(rest3, bracket_depth, [token, ..out])
        }
        False -> #(rest, bracket_depth, [LexDelim("+"), ..out])
      }

    "\\" ->
      case starts_with_valid_escape(rest) {
        True -> {
          let #(escape, rest2) = take_identifier_escape(rest)
          let #(name, rest3) = take_identifier(rest2, "\\" <> escape)
          lex_ident_or_function(name, rest3, bracket_depth, out)
        }
        False -> #(rest, bracket_depth, [LexDelim("\\"), ..out])
      }

    "*" | "/" | "<" | ">" | "~" | "|" | "&" | "=" | "!" -> #(
      rest,
      bracket_depth,
      [LexDelim(char), ..out],
    )

    _ ->
      case is_digit(char) {
        True -> {
          let #(num, rest2) = take_number(rest, char)
          let #(token, rest3) = lex_number_token(num, rest2)
          #(rest3, bracket_depth, [token, ..out])
        }
        False ->
          case is_identifier_start(char) {
            True ->
              case lex_starts_urange(char, rest) {
                True -> {
                  let #(urange, rest2) = lex_take_urange(char, rest)
                  #(rest2, bracket_depth, [LexUrange(urange), ..out])
                }
                False -> {
                  let #(name, rest2) = take_identifier(rest, char)
                  lex_ident_or_function(name, rest2, bracket_depth, out)
                }
              }
            False -> #(rest, bracket_depth, [LexDelim(char), ..out])
          }
      }
  }
}

fn int_max(a: Int, b: Int) -> Int {
  case a > b {
    True -> a
    False -> b
  }
}

// An ident immediately followed by `(` is a function token (§4.3.4). `url(` is
// special: its unquoted body is a single `<url-token>` (`LexUrlBody`).
// `--`-prefixed names are never functions, so the `(` lexes on its own.
fn lex_ident_or_function(
  name: String,
  rest: BitArray,
  bracket_depth: Int,
  out: List(LexToken),
) -> #(BitArray, Int, List(LexToken)) {
  case rest {
    <<"(", after_paren:bits>> ->
      case string.starts_with(name, "--") {
        True -> #(rest, bracket_depth, [LexIdent(name), ..out])
        False ->
          case string.lowercase(name) == "url" {
            True -> lex_url_call(name, after_paren, bracket_depth, out)
            False -> #(after_paren, bracket_depth, [
              LexOpenParen,
              LexFunction(name),
              ..out
            ])
          }
      }
    _ -> #(rest, bracket_depth, [LexIdent(name), ..out])
  }
}

fn lex_url_call(
  name: String,
  after_paren: BitArray,
  bracket_depth: Int,
  out: List(LexToken),
) -> #(BitArray, Int, List(LexToken)) {
  let out2 = [LexOpenParen, LexFunction(name), ..out]
  let #(whitespace, after_whitespace) = take_whitespace(after_paren, "")
  let out3 = case whitespace {
    "" -> out2
    _ -> [LexWhitespace(whitespace), ..out2]
  }
  // Quoted/empty body → ordinary lexing; an unquoted body is one url body.
  case pop_codepoint(after_whitespace) {
    Ok(#("\"", _)) | Ok(#("'", _)) | Ok(#(")", _)) -> #(
      after_whitespace,
      bracket_depth,
      out3,
    )
    Ok(_) -> {
      let #(body, after_body) = take_url_body(after_whitespace)
      #(after_body, bracket_depth, [LexUrlBody(body), ..out3])
    }
    Error(_) -> #(after_whitespace, bracket_depth, out3)
  }
}

// A number is followed by `%` (percentage), an ident-start (dimension), or
// nothing (plain number).
fn lex_number_token(num: String, rest: BitArray) -> #(LexToken, BitArray) {
  case pop_codepoint(rest) {
    Ok(#("%", rest2)) -> #(LexPercentage(num), rest2)
    Ok(#(char, _)) ->
      case is_identifier_start(char) {
        True -> {
          let #(unit, rest2) = take_identifier(rest, "")
          #(LexDimension(num, unit), rest2)
        }
        False -> #(LexNumber(num), rest)
      }
    Error(_) -> #(LexNumber(num), rest)
  }
}

// Context-free `<urange>` start: `u`/`U`, then `+`, then a hex digit or `?`.
fn lex_starts_urange(char1: String, rest: BitArray) -> Bool {
  case char1 == "u" || char1 == "U" {
    False -> False
    True ->
      case pop_codepoint(rest) {
        Ok(#("+", after_plus)) ->
          case pop_codepoint(after_plus) {
            Ok(#(char2, _)) -> is_hex_digit(char2) || char2 == "?"
            Error(_) -> False
          }
        _ -> False
      }
  }
}

// Consume a `<urange>` (begins with `+`); returns its text and the remainder.
fn lex_take_urange(char: String, rest: BitArray) -> #(String, BitArray) {
  let after_plus = case rest {
    <<"+", after:bits>> -> after
    _ -> rest
  }
  let #(first, after_first) = take_range_chars(after_plus, "", 0, True)
  let prefix = char <> "+" <> first
  case string.contains(first, "?") {
    True -> #(prefix, after_first)
    False ->
      case range_continuation(after_first) {
        Ok(#(second, after_second)) -> #(prefix <> "-" <> second, after_second)
        Error(_) -> #(prefix, after_first)
      }
  }
}

// --- Codepoint scanning -----------------------------------------------------
//
// The source is threaded as a `BitArray`: `<<..., rest:bits>>` makes `rest` an
// O(1) sub-array, unlike re-slicing a `String` front (O(n²) on JS). It's always
// valid UTF-8 starting on a codepoint boundary. `utf8_codepoint` segments are
// unsupported on JS, so we read the leading byte and slice by UTF-8 width.

// Pop one scanning unit: a single codepoint, except `\r\n` which is returned
// whole. CRLF is the one multi-codepoint cluster whose splitting would shift a
// token boundary (the trailing newline of a hex escape, a string line
// continuation), so absorbing only the `\r` would leak a stray `\n`.
fn pop_codepoint(input: BitArray) -> Result(#(String, BitArray), Nil) {
  case input {
    <<0x0D, 0x0A, rest:bits>> -> Ok(#("\r\n", rest))
    <<b0, rest:bits>> if b0 < 0x80 -> codepoint_string(<<b0>>, rest)
    <<b0, b1, rest:bits>> if b0 < 0xE0 -> codepoint_string(<<b0, b1>>, rest)
    <<b0, b1, b2, rest:bits>> if b0 < 0xF0 ->
      codepoint_string(<<b0, b1, b2>>, rest)
    <<b0, b1, b2, b3, rest:bits>> -> codepoint_string(<<b0, b1, b2, b3>>, rest)
    _ -> Error(Nil)
  }
}

fn codepoint_string(
  cp: BitArray,
  rest: BitArray,
) -> Result(#(String, BitArray), Nil) {
  case bit_array.to_string(cp) {
    Ok(char) -> Ok(#(char, rest))
    Error(_) -> Error(Nil)
  }
}

fn take_url_body(input: BitArray) -> #(String, BitArray) {
  let rest = scan_url_body(input)
  #(consumed(input, rest), rest)
}

// Scan an unquoted `url(...)` body, stopping before `)`, whitespace, or EOF.
fn scan_url_body(input: BitArray) -> BitArray {
  case input {
    // §4.3.6: `\` begins an escape if valid (so `url(file\ name)` doesn't split
    // at the space); an invalid escape ends the body at the `\`.
    <<0x5C, after:bits>> ->
      case starts_with_valid_escape(after) {
        True -> {
          let #(_escape, rest2) = take_identifier_escape(after)
          scan_url_body(rest2)
        }
        False -> input
      }
    // 0x29 = `)`; the rest are the whitespace bytes (`is_whitespace`).
    <<b, _:bits>>
      if b == 0x29
      || b == 0x20
      || b == 0x09
      || b == 0x0A
      || b == 0x0D
      || b == 0x0C
    -> input
    <<_, rest:bits>> -> scan_url_body(rest)
    // EOF; the arm above covers all non-empty byte-aligned input.
    _ -> <<>>
  }
}

fn range_continuation(input: BitArray) -> Result(#(String, BitArray), Nil) {
  case pop_codepoint(input) {
    Ok(#("-", after_dash)) ->
      case pop_codepoint(after_dash) {
        Ok(#(char, _)) ->
          case is_hex_digit(char) {
            True -> Ok(take_range_chars(after_dash, "", 0, False))
            False -> Error(Nil)
          }
        Error(_) -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

// `<urange>`: hex digits then (when permitted) trailing `?` wildcards. After a
// `?` we switch to `take_range_wildcards`, so `?` can't precede hex digits.
fn take_range_chars(
  input: BitArray,
  acc: String,
  count: Int,
  allow_wildcard: Bool,
) -> #(String, BitArray) {
  case count >= 6 {
    True -> #(acc, input)
    False ->
      case pop_codepoint(input) {
        Ok(#(char, rest)) ->
          case is_hex_digit(char) {
            True ->
              take_range_chars(rest, acc <> char, count + 1, allow_wildcard)
            False ->
              case allow_wildcard && char == "?" {
                True -> take_range_wildcards(rest, acc <> char, count + 1)
                False -> #(acc, input)
              }
          }
        Error(_) -> #(acc, input)
      }
  }
}

fn take_range_wildcards(
  input: BitArray,
  acc: String,
  count: Int,
) -> #(String, BitArray) {
  case count >= 6 {
    True -> #(acc, input)
    False ->
      case pop_codepoint(input) {
        Ok(#("?", rest)) -> take_range_wildcards(rest, acc <> "?", count + 1)
        _ -> #(acc, input)
      }
  }
}

// Hex color: 3, 4, 6, or 8 hex digits. Other shapes surface as `Other`.
pub fn is_valid_hex_color(name: String) -> Bool {
  let bytes = bit_array.from_string(name)
  case bit_array.byte_size(bytes) {
    3 | 4 | 6 | 8 -> all_hex_digits(bytes)
    _ -> False
  }
}

fn all_hex_digits(input: BitArray) -> Bool {
  case pop_codepoint(input) {
    Error(_) -> True
    Ok(#(char, rest)) ->
      case is_hex_digit(char) {
        True -> all_hex_digits(rest)
        False -> False
      }
  }
}

// --- Take helpers -----------------------------------------------------------
//
// Each `take_*` finds a token boundary with a byte-level `scan_*` and cuts the
// payload once via `consumed` — one allocation per token, not one `String` per
// code point.

// Consume through the closing `*/` of a block comment (delimiter included), or
// to EOF if unterminated.
fn take_until(input: BitArray) -> #(String, BitArray) {
  let rest = scan_comment_body(input)
  #(consumed(input, rest), rest)
}

// Scan to the closing `*/` (ASCII, so no false match inside a multi-byte
// codepoint) or to EOF.
fn scan_comment_body(input: BitArray) -> BitArray {
  case input {
    <<"*/", rest:bits>> -> rest
    <<_, rest:bits>> -> scan_comment_body(rest)
    // EOF (unterminated); the arm above covers all non-empty input.
    _ -> <<>>
  }
}

// Spec-strict <string-token> (§4.3.5): a bare newline terminates the string and
// stays in the input (tokenizing as whitespace). `\<newline>` is still a valid
// escape.
fn take_string(input: BitArray, quote: String) -> #(String, BitArray) {
  let rest = scan_quoted(input, quote_byte(quote), True)
  #(consumed(input, rest), rest)
}

// Lenient quoted-body consumer for `[...]` contents: a bare newline doesn't
// terminate, keeping the string and surrounding attribute selector intact.
fn take_quoted(input: BitArray, quote: String) -> #(String, BitArray) {
  let rest = scan_quoted(input, quote_byte(quote), False)
  #(consumed(input, rest), rest)
}

// The quote delimiter as a byte. Only `"` and `'` ever reach here.
fn quote_byte(quote: String) -> Int {
  case quote {
    "\"" -> 0x22
    _ -> 0x27
  }
}

// Scan a quoted body. `\` consumes the next whole unit (so `\<CRLF>` stays
// coalesced and an escaped quote never closes the string). With
// `stop_on_newline`, a bare newline ends the body and is left in the input
// (§4.3.5); attribute bodies pass False.
fn scan_quoted(input: BitArray, quote: Int, stop_on_newline: Bool) -> BitArray {
  case input {
    <<0x5C, after:bits>> ->
      case pop_codepoint(after) {
        Ok(#(_, rest2)) -> scan_quoted(rest2, quote, stop_on_newline)
        Error(_) -> <<>>
      }
    <<b, rest:bits>> ->
      case stop_on_newline && { b == 0x0A || b == 0x0D || b == 0x0C } {
        True -> input
        False ->
          case b == quote {
            True -> rest
            False -> scan_quoted(rest, quote, stop_on_newline)
          }
      }
    // EOF (unterminated string); the arm above covers all non-empty input.
    _ -> <<>>
  }
}

// Cut the prefix of `input` that a scan consumed, as a `String`. `here` is the
// scan's returned suffix, so the consumed length is the byte-size difference.
// Scans advance by whole codepoints, so the cut lands on a UTF-8 boundary and
// both asserts hold.
fn consumed(input: BitArray, here: BitArray) -> String {
  let len = bit_array.byte_size(input) - bit_array.byte_size(here)
  let assert Ok(bytes) = bit_array.slice(input, 0, len)
  let assert Ok(text) = bit_array.to_string(bytes)
  text
}

// Consume an ident sequence (§4.3.11), returning its verbatim text and the
// remainder. The hot path: selectors, properties, keywords, and units.
fn take_identifier(input: BitArray, acc: String) -> #(String, BitArray) {
  let rest = scan_identifier(input)
  #(acc <> consumed(input, rest), rest)
}

// Advance over a maximal ident run. ASCII ident chars advance one byte via a
// range guard; `\` defers to the escape helpers; any non-ASCII codepoint is an
// ident codepoint (§4.2). Directly self-recursive → TCO'd, JS-stack-safe.
fn scan_identifier(input: BitArray) -> BitArray {
  case input {
    // 0x5C = `\`. §4.3.11: continue through `\` only on a valid escape;
    // otherwise the ident ends and the `\` is left for the dispatcher.
    <<0x5C, after:bits>> ->
      case starts_with_valid_escape(after) {
        True -> {
          let #(_escape, rest2) = take_identifier_escape(after)
          scan_identifier(rest2)
        }
        False -> input
      }
    <<b, rest:bits>> if b >= 0x61 && b <= 0x7A -> scan_identifier(rest)
    <<b, rest:bits>> if b >= 0x41 && b <= 0x5A -> scan_identifier(rest)
    <<b, rest:bits>> if b >= 0x30 && b <= 0x39 -> scan_identifier(rest)
    <<b, rest:bits>> if b == 0x2D || b == 0x5F -> scan_identifier(rest)
    <<b, _:bits>> if b >= 0x80 ->
      case pop_codepoint(input) {
        Ok(#(_, rest)) -> scan_identifier(rest)
        Error(_) -> input
      }
    _ -> input
  }
}

// §4.3.7 escape: `\` then 1-6 hex digits (and optional trailing whitespace), or
// any non-newline char literally. Original bytes kept so the token round-trips.
fn take_identifier_escape(input: BitArray) -> #(String, BitArray) {
  case pop_codepoint(input) {
    Error(_) -> #("", input)
    Ok(#("\n", _)) | Ok(#("\r", _)) | Ok(#("\f", _)) -> #("", input)
    Ok(#(char, rest)) ->
      case is_hex_digit(char) {
        True -> take_hex_escape(rest, char, 1)
        False -> #(char, rest)
      }
  }
}

fn take_hex_escape(
  input: BitArray,
  acc: String,
  count: Int,
) -> #(String, BitArray) {
  case count >= 6 {
    True -> escape_trailing_whitespace(input, acc)
    False ->
      case pop_codepoint(input) {
        Ok(#(char, rest)) ->
          case is_hex_digit(char) {
            True -> take_hex_escape(rest, acc <> char, count + 1)
            False -> escape_trailing_whitespace(input, acc)
          }
        Error(_) -> #(acc, input)
      }
  }
}

fn escape_trailing_whitespace(
  input: BitArray,
  acc: String,
) -> #(String, BitArray) {
  // §4.3.7: a hex escape absorbs a single trailing whitespace. `pop_codepoint`
  // returns `\r\n` as one unit, so it's absorbed whole (absorbing only `\r`
  // would leak a stray `\n`).
  case pop_codepoint(input) {
    Ok(#(char, rest)) ->
      case is_whitespace(char) {
        True -> #(acc <> char, rest)
        False -> #(acc, input)
      }
    Error(_) -> #(acc, input)
  }
}

// Would-start-a-number check (any leading sign already consumed): a digit, or
// `.` then a digit.
fn would_start_number(input: BitArray) -> Bool {
  case pop_codepoint(input) {
    Ok(#(char1, rest)) ->
      case is_digit(char1) {
        True -> True
        False ->
          case char1 == "." {
            True ->
              case pop_codepoint(rest) {
                Ok(#(char2, _)) -> is_digit(char2)
                Error(_) -> False
              }
            False -> False
          }
      }
    Error(_) -> False
  }
}

fn take_number(input: BitArray, acc: String) -> #(String, BitArray) {
  // `acc` is the dispatcher's prefill (sign/dot/empty). §4.3.12: at most one
  // dot per number, so `1.2.3` splits.
  let already_has_dot = string.contains(acc, ".")
  let #(int_digits, after_int) = take_digits(input, "")
  let mantissa = acc <> int_digits
  let #(mantissa2, after_fraction) = case already_has_dot {
    True -> #(mantissa, after_int)
    False -> take_optional_fraction(after_int, mantissa)
  }
  case maybe_exponent(after_fraction) {
    Ok(#(exponent, rest)) -> #(mantissa2 <> exponent, rest)
    Error(_) -> #(mantissa2, after_fraction)
  }
}

fn take_optional_fraction(input: BitArray, acc: String) -> #(String, BitArray) {
  case pop_codepoint(input) {
    Ok(#(".", after_dot)) ->
      case pop_codepoint(after_dot) {
        Ok(#(char, _)) ->
          case is_digit(char) {
            True -> {
              let #(fraction, rest) = take_digits(after_dot, "")
              #(acc <> "." <> fraction, rest)
            }
            False -> #(acc, input)
          }
        Error(_) -> #(acc, input)
      }
    _ -> #(acc, input)
  }
}

fn maybe_exponent(input: BitArray) -> Result(#(String, BitArray), Nil) {
  case pop_codepoint(input) {
    Ok(#("e", rest)) -> finish_exponent("e", rest)
    Ok(#("E", rest)) -> finish_exponent("E", rest)
    _ -> Error(Nil)
  }
}

fn finish_exponent(
  exponent_char: String,
  rest: BitArray,
) -> Result(#(String, BitArray), Nil) {
  let #(sign, after_sign) = case pop_codepoint(rest) {
    Ok(#("+", after)) -> #("+", after)
    Ok(#("-", after)) -> #("-", after)
    _ -> #("", rest)
  }
  let #(digits, rest2) = take_digits(after_sign, "")
  case digits {
    "" -> Error(Nil)
    _ -> Ok(#(exponent_char <> sign <> digits, rest2))
  }
}

// ASCII digits `0`–`9` only (§4.3.12).
fn take_digits(input: BitArray, acc: String) -> #(String, BitArray) {
  let rest = scan_digits(input)
  #(acc <> consumed(input, rest), rest)
}

fn scan_digits(input: BitArray) -> BitArray {
  case input {
    <<b, rest:bits>> if b >= 0x30 && b <= 0x39 -> scan_digits(rest)
    _ -> input
  }
}

// Consume a run of whitespace. The five whitespace code points (§3) are single
// ASCII bytes, so `\r\n` is just two back-to-back.
fn take_whitespace(input: BitArray, acc: String) -> #(String, BitArray) {
  let rest = scan_whitespace(input)
  #(acc <> consumed(input, rest), rest)
}

fn scan_whitespace(input: BitArray) -> BitArray {
  case input {
    <<b, rest:bits>>
      if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    -> scan_whitespace(rest)
    _ -> input
  }
}

// --- Character predicates ---------------------------------------------------

fn is_whitespace(char: String) -> Bool {
  case char {
    " " | "\t" | "\n" | "\r" | "\f" | "\r\n" -> True
    _ -> False
  }
}

fn is_digit(char: String) -> Bool {
  case char {
    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" -> True
    _ -> False
  }
}

fn is_hex_digit(char: String) -> Bool {
  case char {
    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" -> True
    "a" | "b" | "c" | "d" | "e" | "f" -> True
    "A" | "B" | "C" | "D" | "E" | "F" -> True
    _ -> False
  }
}

// ASCII letters via literal arms (no UTF-8 decode); multi-codepoint input falls
// through to the codepoint check.
fn is_alpha(char: String) -> Bool {
  case char {
    "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h" | "i" | "j" -> True
    "k" | "l" | "m" | "n" | "o" | "p" | "q" | "r" | "s" | "t" -> True
    "u" | "v" | "w" | "x" | "y" | "z" -> True
    "A" | "B" | "C" | "D" | "E" | "F" | "G" | "H" | "I" | "J" -> True
    "K" | "L" | "M" | "N" | "O" | "P" | "Q" | "R" | "S" | "T" -> True
    "U" | "V" | "W" | "X" | "Y" | "Z" -> True
    _ ->
      case string.to_utf_codepoints(char) {
        [_] | [] -> False
        [codepoint, ..] -> {
          let n = string.utf_codepoint_to_int(codepoint)
          { n >= 0x41 && n <= 0x5A } || { n >= 0x61 && n <= 0x7A }
        }
      }
  }
}

fn is_identifier_start(char: String) -> Bool {
  is_alpha(char) || char == "_" || is_non_ascii(char)
}

// §4.2 "non-ASCII code point": any code point >= U+0080.
fn is_non_ascii(char: String) -> Bool {
  case string.to_utf_codepoints(char) {
    [first, ..] -> string.utf_codepoint_to_int(first) >= 0x80
    [] -> False
  }
}

// §4.3.9: ident-start, valid escape, or `-` then (`-`/ident-start/escape).
// The `-`-led forms cover `-webkit-foo` and `---foo`.
fn starts_identifier_sequence(input: BitArray) -> Bool {
  case pop_codepoint(input) {
    Ok(#("-", rest)) ->
      case pop_codepoint(rest) {
        Ok(#("-", _)) -> True
        Ok(#("\\", escape_rest)) -> starts_with_valid_escape(escape_rest)
        Ok(#(char, _)) -> is_identifier_start(char)
        Error(_) -> False
      }
    Ok(#("\\", rest)) -> starts_with_valid_escape(rest)
    Ok(#(char, _)) -> is_identifier_start(char)
    Error(_) -> False
  }
}

fn starts_with_valid_escape(input: BitArray) -> Bool {
  case pop_codepoint(input) {
    Ok(#("\n", _)) | Ok(#("\r", _)) | Ok(#("\f", _)) -> False
    Ok(_) -> True
    Error(_) -> False
  }
}

// --- Nested-rule annotation -------------------------------------------------
//
// `annotate_nested` returns one `Bool` per token: starting a fresh depth-0 scan
// at that token, is the first top-level (`()`/`[]`-balanced) `{`/`;`/`}` an
// opening `{`? The PropertyMode triggers read this flag instead of re-scanning.
// One pass, O(n) (fuzzed against the reference `nested_scan` in the tests).
//
// Computed right-to-left: `answer` is the scan result for the suffix at the
// current bracket level. Crossing a closer saves the outer answer and resets to
// `False`; the matching opener restores it. Tail-recursive → JS-stack-safe.
pub fn annotate_nested(tokens: List(LexToken)) -> List(Bool) {
  annotate_loop(list.reverse(tokens), False, [], [])
}

fn annotate_loop(
  rev_tokens: List(LexToken),
  answer: Bool,
  stack: List(Bool),
  out: List(Bool),
) -> List(Bool) {
  case rev_tokens {
    [] -> out
    [token, ..rest] -> {
      let #(flag, answer2, stack2) = annotate_step(token, answer, stack)
      annotate_loop(rest, answer2, stack2, [flag, ..out])
    }
  }
}

fn annotate_step(
  token: LexToken,
  answer: Bool,
  stack: List(Bool),
) -> #(Bool, Bool, List(Bool)) {
  case token, stack {
    // Opener (right-to-left = leaving a balanced bracket): restore the outer
    // answer saved at the matching closer.
    LexOpenParen, [saved, ..rest] | LexOpenBracket, [saved, ..rest] -> #(
      saved,
      saved,
      rest,
    )
    // Opener with no matching closer: the scan never reaches depth 0 → False.
    LexOpenParen, [] | LexOpenBracket, [] -> #(False, False, [])

    // Closer (entering a bracket from the right): save the outer answer, reset
    // to `False` (a scan starting at a closer is at depth 0).
    LexCloseParen, _ | LexCloseBracket, _ -> #(False, False, [answer, ..stack])

    // At depth 0 these are constant: `{` → nested rule, `;`/`}` → declaration.
    LexOpenBrace, _ -> #(True, True, stack)
    LexCloseBrace, _ | LexSemicolon, _ -> #(False, False, stack)

    // Transparent: inherit the suffix's answer.
    _, _ -> #(answer, answer, stack)
  }
}
