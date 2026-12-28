//! Where the cursor is in HTML and CSS: VS Code offers Emmet, words and trigger characters by place, and the language
//! servers do not tell. A single pass up to the cursor, which copes with the half-written text one types in.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Place {
    /// Between HTML tags.
    Text,
    /// Inside `<...>`, outside attribute values.
    Tag,
    /// The value of an attribute other than `style`.
    Attribute,
    Script,
    Comment,
    /// A name at the start of a CSS declaration, or an at-rule being named.
    Property,
    Value,
    /// A selector, or what follows the name of an at-rule.
    Selector,
    /// A quoted string in CSS.
    String,
}

impl Place {
    pub fn name(self) -> &'static str {
        match self {
            Place::Text => "text",
            Place::Tag => "tag",
            Place::Attribute => "attribute",
            Place::Script => "script",
            Place::Comment => "comment",
            Place::Property => "property",
            Place::Value => "value",
            Place::Selector => "selector",
            Place::String => "string",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Position {
    pub place: Place,
    /// Inside a `style="..."` attribute.
    pub inline: bool,
}

/// `<script>` types whose content is markup.
const TEMPLATE_TYPES: [&str; 7] = [
    "text/html",
    "text/plain",
    "text/x-template",
    "text/template",
    "text/ng-template",
    "text/x-handlebars",
    "text/x-handlebars-template",
];

/// The place at byte `offset` of `text`, written in `lang` (html, css, scss or less).
pub fn position(text: &str, offset: usize, lang: &str) -> Position {
    let mut end = offset.min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    if lang == "html" {
        return html(text, 0, end);
    }
    Position {
        place: css(&text[..end], lang != "css", false),
        inline: false,
    }
}

fn find(text: &str, from: usize, needle: &str) -> Option<usize> {
    let (text, needle) = (text.as_bytes(), needle.as_bytes());
    (from..(text.len() + 1).saturating_sub(needle.len()))
        .find(|&at| text[at..at + needle.len()].eq_ignore_ascii_case(needle))
}

fn html(text: &str, from: usize, end: usize) -> Position {
    let at = |place| Position {
        place,
        inline: false,
    };
    let bytes = text.as_bytes();
    let mut i = from;
    while i < end {
        if bytes[i] != b'<' {
            i += 1;
            continue;
        }
        if text[i..].starts_with("<!--") && end >= i + 4 {
            match find(text, i + 4, "-->") {
                Some(close) if close + 3 <= end => i = close + 3,
                _ => return at(Place::Comment),
            }
            continue;
        }
        let next = bytes.get(i + 1).copied().filter(|_| i + 1 < end);
        if next.is_some_and(|c| !c.is_ascii_alphabetic() && !matches!(c, b'/' | b'!' | b'?')) {
            i += 1; // a lone `<`, as in `a < b`
            continue;
        }
        let tag = match tag(text, i + 1, end) {
            Ok(tag) => tag,
            Err(position) => return position,
        };
        i = tag.end;
        let raw = ["script", "style"]
            .into_iter()
            .find(|name| tag.name.eq_ignore_ascii_case(name));
        let Some(raw) = raw.filter(|_| !tag.closed) else {
            continue;
        };
        let close = find(text, i, &format!("</{raw}")).unwrap_or(text.len());
        if close < end {
            i = close;
            continue;
        }
        return if raw == "style" {
            let nested = tag.lang.is_some_and(|lang| lang == "scss" || lang == "less");
            at(css(&text[i..end], nested, false))
        } else if tag.kind.is_some_and(|kind| TEMPLATE_TYPES.contains(&kind)) {
            html(text, i, end)
        } else {
            at(Place::Script)
        };
    }
    at(Place::Text)
}

struct Tag<'a> {
    name: &'a str,
    kind: Option<&'a str>,
    lang: Option<&'a str>,
    closed: bool,
    /// Just after the `>`.
    end: usize,
}

/// The tag whose name starts at `from`, or the place of the cursor when it is inside it.
fn tag(text: &str, from: usize, end: usize) -> Result<Tag<'_>, Position> {
    let bytes = text.as_bytes();
    let inside = |place, inline| Err(Position { place, inline });
    let word = |mut i: usize, stop: &[u8]| {
        while i < end && !bytes[i].is_ascii_whitespace() && !stop.contains(&bytes[i]) {
            i += 1;
        }
        i
    };
    let mut i = word(from, b">");
    let mut found = Tag {
        name: &text[from..i],
        kind: None,
        lang: None,
        closed: false,
        end: 0,
    };
    loop {
        while i < end && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= end {
            return inside(Place::Tag, false);
        }
        match bytes[i] {
            b'>' => {
                found.closed = bytes[i - 1] == b'/';
                found.end = i + 1;
                return Ok(found);
            }
            b'"' | b'\'' | b'=' | b'/' => {
                i += 1;
                continue;
            }
            _ => {}
        }
        let start = i;
        i = word(i, b"=>/\"'");
        let name = &text[start..i];
        if i >= end {
            return inside(Place::Tag, false);
        }
        let mut value = i;
        while value < end && bytes[value].is_ascii_whitespace() {
            value += 1;
        }
        if value >= end || bytes[value] != b'=' {
            continue;
        }
        value += 1;
        while value < end && bytes[value].is_ascii_whitespace() {
            value += 1;
        }
        if value >= end {
            return inside(Place::Attribute, false);
        }
        let quote = Some(bytes[value]).filter(|c| matches!(c, b'"' | b'\''));
        let start = value + usize::from(quote.is_some());
        i = match quote {
            Some(quote) => (start..end)
                .find(|&at| bytes[at] == quote)
                .unwrap_or(text.len()),
            None => word(start, b">"),
        };
        if i >= end {
            if name.eq_ignore_ascii_case("style") {
                return inside(css(&text[start.min(end)..end], false, true), true);
            }
            return inside(Place::Attribute, false);
        }
        match name {
            "type" => found.kind = Some(&text[start..i]),
            "lang" => found.lang = Some(&text[start..i]),
            _ => {}
        }
        i += usize::from(quote.is_some());
    }
}

/// The place at the end of `text`. `nested` is SCSS or Less; `inline` starts among declarations.
fn css(text: &str, nested: bool, inline: bool) -> Place {
    let bytes = text.as_bytes();
    let (mut depth, mut parens) = (usize::from(inline), 0usize);
    let (mut statement, mut i) = (0, 0);
    let mut interpolations = Vec::new();
    while i < bytes.len() {
        let next = bytes.get(i + 1).copied();
        match bytes[i] {
            b'/' if next == Some(b'*') || (nested && next == Some(b'/') && parens == 0) => {
                let close = if next == Some(b'*') { "*/" } else { "\n" };
                let Some(at) = text[i + 2..].find(close) else {
                    return Place::Comment;
                };
                let blank = text[statement..i].trim().is_empty();
                i += 2 + at + close.len();
                if blank {
                    statement = i;
                }
                continue;
            }
            quote @ (b'"' | b'\'') => {
                i += 1;
                while i < bytes.len() && bytes[i] != quote && bytes[i] != b'\n' {
                    i += if bytes[i] == b'\\' { 2 } else { 1 };
                }
                if i >= bytes.len() {
                    return Place::String;
                }
            }
            b'(' => parens += 1,
            b')' => parens = parens.saturating_sub(1),
            b'#' if nested && next == Some(b'{') => {
                interpolations.push(depth);
                i += 1;
            }
            b'}' if interpolations.last() == Some(&depth) => {
                interpolations.pop();
            }
            c @ (b'{' | b'}') => {
                depth = if c == b'{' {
                    depth + 1
                } else {
                    depth.saturating_sub(1)
                };
                (statement, parens) = (i + 1, 0);
            }
            b';' if parens == 0 => statement = i + 1,
            _ => {}
        }
        i += 1;
    }

    let statement = text[statement..].trim_start();
    let spaced = statement.contains(char::is_whitespace);
    if let Some((name, _)) = statement.split_once(':') {
        let name = name.trim_end();
        let variable = name.starts_with(['$', '@']) || name.starts_with("--");
        let plain = name.trim_start_matches(['$', '@']);
        let word = |c: char| c.is_alphanumeric() || matches!(c, '-' | '_');
        if !plain.is_empty() && plain.chars().all(word) && (variable || depth > 0) {
            return Place::Value;
        }
        return Place::Selector;
    }
    let selector = |c: char| matches!(c, '.' | '#' | '&' | '>' | '+' | '~' | '*' | '[' | '%');
    if spaced || statement.starts_with(selector) {
        Place::Selector
    } else if depth > 0 || statement.starts_with('@') {
        Place::Property
    } else {
        Place::Selector
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The place at `|`, with a `+` when it is inside a style attribute.
    fn at(lang: &str, text: &str) -> String {
        let offset = text.find('|').expect("a cursor");
        let found = position(&text.replacen('|', "", 1), offset, lang);
        format!(
            "{}{}",
            found.place.name(),
            if found.inline { "+" } else { "" }
        )
    }

    #[test]
    fn html_places() {
        for (text, want) in [
            ("|", "text"),
            ("<p>a|</p>", "text"),
            ("a < b |", "text"),
            ("<|", "tag"),
            ("</|", "tag"),
            ("<di|", "tag"),
            ("<input pla|>", "tag"),
            ("<br/>|", "text"),
            ("<a href=|>", "attribute"),
            ("<a href=\"a>b|\">", "attribute"),
            ("<a href='x'>y|", "text"),
            ("<a href=\"x\" cl|></a>", "tag"),
            ("<!-- a|", "comment"),
            ("<!-- a| --><p>", "comment"),
            ("<!-- <p --> |", "text"),
            ("<p title=\"é|\">", "attribute"),
        ] {
            assert_eq!(at("html", text), want, "{text}");
        }
    }

    #[test]
    fn embedded_places() {
        for (text, want) in [
            ("<script>docum|</script>", "script"),
            ("<script type=\"module\">if (a<b) |", "script"),
            ("<script>var a = '<p>'</script>|", "text"),
            ("<script type=\"text/template\"><p>|</script>", "text"),
            ("<script src=\"a.js\"></script><p>|", "text"),
            ("<style>|</style>", "selector"),
            ("<style>.a { m1| }</style>", "property"),
            ("<style>.a { color: r|", "value"),
            ("<STYLE>.a{}</STYLE>|", "text"),
            ("<style lang=\"scss\">// a|</style>", "comment"),
            ("<p style=\"|\">", "property+"),
            ("<p style=\"color: r|\">", "value+"),
            ("<p style=\"color: red; m1|\">", "property+"),
            ("<p style=\"color: red\">|", "text"),
        ] {
            assert_eq!(at("html", text), want, "{text}");
        }
    }

    #[test]
    fn css_places() {
        for (text, want) in [
            ("but|", "selector"),
            ("@med|", "property"),
            ("@media (min|) {}", "selector"),
            (".a { | }", "property"),
            (".a { -web|", "property"),
            (".a { color:|", "value"),
            (".a { color: red; m1|", "property"),
            (".a {} .b|", "selector"),
            (".a { /* m1| */ }", "comment"),
            ("/* x */ .a { /* y */ m1|", "property"),
            (".a { content: \"x;| \" }", "string"),
            (".a { background: url(data:a;b|", "value"),
            (".a:hov|", "selector"),
            (".a { &:hov|", "selector"),
            ("@media print { .a { m1|", "property"),
            (":root { --a|", "property"),
            (":root { --a: 1|", "value"),
        ] {
            assert_eq!(at("css", text), want, "{text}");
        }
    }

    #[test]
    fn scss_places() {
        for (text, want) in [
            ("$a: 1|", "value"),
            ("// m1|", "comment"),
            ("// x\n.a { m1|", "property"),
            (".a { background: url(http://x|", "value"),
            (".a { @include bo|", "selector"),
            (".a { #{$b}: 1px; m1|", "property"),
            (".a { .b { color: red } m1|", "property"),
            ("@use \"x\"; @mix|", "property"),
        ] {
            assert_eq!(at("scss", text), want, "{text}");
        }
        assert_eq!(at("less", "@a: 1|"), "value");
    }
}
