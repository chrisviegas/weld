//! Markdown preview subset. Raw HTML is always text, including inside fences.
use std::fmt::Write;

fn escape(out: &mut String, s: &str) {
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(c),
        }
    }
}

fn safe_url(url: &str) -> &str {
    let url = url.trim();
    let scheme = url.split(['/', '?', '#']).next().unwrap_or_default();
    if let Some((name, _)) = scheme.split_once(':') {
        let name: String = name
            .chars()
            .filter(|c| !c.is_ascii_control() && !c.is_whitespace())
            .collect();
        if matches!(
            name.to_ascii_lowercase().as_str(),
            "javascript" | "vbscript" | "data"
        ) {
            return "#";
        }
    }
    url
}

fn link<'a>(out: &mut String, s: &'a str, depth: usize) -> Option<&'a str> {
    let image = s.starts_with('!');
    let (label, tail) = s
        .strip_prefix('!')
        .unwrap_or(s)
        .strip_prefix('[')?
        .split_once(']')?;
    let tail = tail.strip_prefix('(')?;
    let mut level = 0;
    let end = tail.char_indices().find_map(|(i, c)| {
        match c {
            '(' => level += 1,
            ')' if level == 0 => return Some(i),
            ')' => level -= 1,
            _ => {}
        }
        None
    })?;
    let url = safe_url(&tail[..end]);
    if image {
        out.push_str("<img src=\"");
        escape(out, url);
        out.push_str("\" alt=\"");
        escape(out, label);
        out.push_str("\">");
    } else {
        out.push_str("<a href=\"");
        escape(out, url);
        out.push_str("\">");
        inline(out, label, depth + 1);
        out.push_str("</a>");
    }
    Some(&tail[end + 1..])
}

fn inline(out: &mut String, mut s: &str, depth: usize) {
    if depth >= 24 {
        escape(out, s);
        return;
    }
    while !s.is_empty() {
        let n = s.find(['`', '*', '_', '~', '!', '[']).unwrap_or(s.len());
        if n > 0 {
            escape(out, &s[..n]);
            s = &s[n..];
            continue;
        }
        if s.starts_with(['[', '!'])
            && let Some(rest) = link(out, s, depth)
        {
            s = rest;
            continue;
        }
        let (marker, tag) = match s.as_bytes()[0] {
            b'`' => ("`", "code"),
            b'*' if s.starts_with("**") => ("**", "strong"),
            b'_' if s.starts_with("__") => ("__", "strong"),
            b'*' => ("*", "em"),
            b'_' => ("_", "em"),
            _ => ("~~", "del"),
        };
        if let Some(rest) = s.strip_prefix(marker)
            && let Some((body, tail)) = rest.split_once(marker)
            && !body.is_empty()
        {
            let _ = write!(out, "<{tag}>");
            if tag == "code" {
                escape(out, body)
            } else {
                inline(out, body, depth + 1)
            }
            let _ = write!(out, "</{tag}>");
            s = tail;
        } else {
            out.push(s.as_bytes()[0] as char);
            s = &s[1..]
        }
    }
}

fn heading(s: &str) -> Option<(usize, &str)> {
    let n = s.bytes().take_while(|&b| b == b'#').count();
    let body = &s[n..];
    if !(1..=6).contains(&n) || !(body.is_empty() || body.starts_with(char::is_whitespace)) {
        return None;
    }
    let trimmed = body.trim_end_matches('#');
    Some((
        n,
        if trimmed.ends_with(char::is_whitespace) {
            trimmed
        } else {
            body
        }
        .trim(),
    ))
}

fn fence(s: &str) -> Option<(&str, &str)> {
    let c = *s.as_bytes().first()?;
    if !matches!(c, b'`' | b'~') {
        return None;
    }
    let n = s.bytes().take_while(|&b| b == c).count();
    (n >= 3).then(|| s.split_at(n))
}
fn rule(s: &str) -> bool {
    let Some(c @ (b'-' | b'_' | b'*')) = s.bytes().next() else {
        return false;
    };
    s.bytes()
        .filter(|b| !b.is_ascii_whitespace())
        .all(|b| b == c)
        && s.bytes().filter(|&b| b == c).count() >= 3
}
fn item(s: &str) -> Option<(&'static str, &str)> {
    let (marker, body) = s.split_once([' ', '\t'])?;
    let tag = match marker {
        "-" | "*" | "+" => "ul",
        _ => {
            let num = marker.strip_suffix('.')?;
            if num.is_empty() || !num.bytes().all(|b| b.is_ascii_digit()) {
                return None;
            }
            "ol"
        }
    };
    Some((tag, body.trim_start()))
}

fn cells(row: &str) -> impl Iterator<Item = &str> {
    let row = row.trim();
    let row = row.strip_prefix('|').unwrap_or(row);
    row.strip_suffix('|')
        .unwrap_or(row)
        .split('|')
        .map(str::trim)
}
fn alignment(row: &str) -> Option<Vec<&'static str>> {
    if !row.contains('|') {
        return None;
    }
    cells(row)
        .map(|cell| {
            let left = cell.starts_with(':');
            let right = cell.ends_with(':');
            let core = cell.strip_prefix(':').unwrap_or(cell);
            let core = core.strip_suffix(':').unwrap_or(core);
            if core.is_empty() || !core.bytes().all(|b| b == b'-') {
                return None;
            }
            Some(match (left, right) {
                (true, true) => " align=\"center\"",
                (true, false) => " align=\"left\"",
                (false, true) => " align=\"right\"",
                _ => "",
            })
        })
        .collect()
}
fn table_row(out: &mut String, row: &str, align: &[&str], tag: &str) {
    out.push_str("<tr>");
    let mut values = cells(row);
    for attr in align {
        let _ = write!(out, "<{tag}{attr}>");
        inline(out, values.next().unwrap_or_default(), 0);
        let _ = write!(out, "</{tag}>");
    }
    out.push_str("</tr>\n");
}

fn blocks(out: &mut String, lines: &[&str], depth: usize) {
    let mut i = 0;
    let mut paragraph = false;
    while i < lines.len() {
        let s = lines[i].trim();
        i += 1;
        let table = if s.contains('|') {
            lines
                .get(i)
                .and_then(|r| alignment(r))
                .filter(|a| a.len() == cells(s).count())
        } else {
            None
        };
        let quote = s.starts_with('>') && depth < 24;
        if !s.is_empty()
            && heading(s).is_none()
            && fence(s).is_none()
            && !quote
            && !rule(s)
            && item(s).is_none()
            && table.is_none()
        {
            out.push_str(if paragraph { "\n" } else { "<p>" });
            paragraph = true;
            inline(out, s, 0);
            continue;
        }
        if paragraph {
            out.push_str("</p>\n");
            paragraph = false
        }
        if s.is_empty() {
            continue;
        }
        if let Some((mark, info)) = fence(s) {
            out.push_str("<pre><code");
            if let Some(lang) = info.split_whitespace().next() {
                out.push_str(" class=\"language-");
                escape(out, lang);
                out.push('"');
            }
            out.push('>');
            while i < lines.len() {
                let line = lines[i];
                i += 1;
                if line.trim().starts_with(mark)
                    && line.trim().bytes().all(|b| b == mark.as_bytes()[0])
                {
                    break;
                }
                escape(out, line);
                out.push('\n');
            }
            out.push_str("</code></pre>\n");
        } else if let Some((n, body)) = heading(s) {
            let slug = body
                .split(|c: char| !c.is_alphanumeric())
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
                .join("-")
                .to_lowercase();
            let _ = write!(out, "<h{n} id=\"{slug}\">");
            inline(out, body, 0);
            let _ = writeln!(out, "</h{n}>");
        } else if quote {
            let mut quoted = Vec::new();
            i -= 1;
            while let Some(line) = lines.get(i).and_then(|l| l.trim_start().strip_prefix('>')) {
                quoted.push(line.strip_prefix(' ').unwrap_or(line));
                i += 1;
            }
            out.push_str("<blockquote>\n");
            blocks(out, &quoted, depth + 1);
            out.push_str("</blockquote>\n");
        } else if rule(s) {
            out.push_str("<hr>\n")
        } else if let Some(align) = table {
            i += 1;
            out.push_str("<table>\n<thead>\n");
            table_row(out, s, &align, "th");
            out.push_str("</thead>\n<tbody>\n");
            while i < lines.len() && lines[i].contains('|') {
                table_row(out, lines[i], &align, "td");
                i += 1;
            }
            out.push_str("</tbody>\n</table>\n");
        } else if let Some((tag, _)) = item(s) {
            let _ = writeln!(out, "<{tag}>");
            i -= 1;
            while let Some((kind, mut body)) = lines.get(i).and_then(|l| item(l.trim())) {
                if kind != tag || rule(lines[i].trim()) {
                    break;
                }
                i += 1;
                out.push_str("<li>");
                if let Some(mark @ ("[x]" | "[X]" | "[ ]")) = body.get(..3)
                    && (body.len() == 3 || body[3..].starts_with(char::is_whitespace))
                {
                    out.push_str("<input type=\"checkbox\" disabled");
                    if mark != "[ ]" {
                        out.push_str(" checked")
                    }
                    out.push_str("> ");
                    body = body[3..].trim_start();
                }
                inline(out, body, 0);
                out.push_str("</li>\n");
            }
            let _ = writeln!(out, "</{tag}>");
        }
    }
    if paragraph {
        out.push_str("</p>\n")
    }
}

pub fn render_markdown_html(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    blocks(&mut out, &input.lines().collect::<Vec<_>>(), 0);
    out
}

#[cfg(test)]
mod tests {
    use super::render_markdown_html as render;
    #[test]
    fn structure() {
        let html = render(
            "## Olá, Mundo!\n> one\n> two\n\n---\n- [x] done\n- [ ] todo\n1. one\n2. two\n***\n___",
        );
        assert!(html.starts_with("<h2 id=\"olá-mundo\">Olá, Mundo!</h2>"));
        assert!(html.contains("<blockquote>\n<p>one\ntwo</p>"));
        assert_eq!(html.matches("<hr>").count(), 3);
        assert!(html.contains("disabled checked> done") && html.contains("disabled> todo"));
        assert!(html.contains("<ol>\n<li>one</li>\n<li>two</li>"));
    }
    #[test]
    fn table() {
        let html = render("| a | b | c |\n| --- | :---: | ---: |\n| **A** | x | 42 |");
        assert!(html.contains("<th align=\"center\">b</th>"));
        assert!(html.contains("<td><strong>A</strong></td>"));
        assert!(html.contains("<td align=\"right\">42</td>"));
    }
    #[test]
    fn code() {
        for fence in ["```", "~~~"] {
            let html = render(&format!(
                "{fence}rust extra\n  **x** <>&\"'\n{fence}\n`_x_`"
            ));
            assert_eq!(
                html,
                "<pre><code class=\"language-rust\">  **x** &lt;&gt;&amp;&quot;&#39;\n</code></pre>\n<p><code>_x_</code></p>\n"
            );
        }
    }
    #[test]
    fn safety() {
        let html = render(
            "<script> [**ok**](JaVa\tScript:alert(1)) ![\"] (x) ![bad](data:text/html,x) [x](VBSCRIPT:y) [ok](https://a/?a&b) ![a\"](x\")",
        );
        assert_eq!(html.matches("=\"#\"").count(), 3);
        assert!(!html.contains("<script>"));
        assert!(html.contains("https://a/?a&amp;b"));
        assert!(html.contains("<img src=\"x&quot;\" alt=\"a&quot;\">"));
        assert_eq!(
            render("__b__ *i* _x_ ~~s~~"),
            "<p><strong>b</strong> <em>i</em> <em>x</em> <del>s</del></p>\n"
        );
    }
}
