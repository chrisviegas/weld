// Colour patterns of mini.hipatterns as LazyVim's `util.mini-hipatterns` extra configures it.

#[derive(Debug, PartialEq, Eq)]
pub struct ColorSpan {
    pub line: usize,
    pub col: usize,
    pub end_col: usize,
    pub hex: String,
    pub fg: String,
}

// Tailwind 3.4.17 src/public/colors.js (MIT, Tailwind Labs).
fn shades(palette: &str) -> Option<&'static [&'static str; 11]> {
    Some(match palette {
        "slate" => &[
            "#f8fafc", "#f1f5f9", "#e2e8f0", "#cbd5e1", "#94a3b8", "#64748b", "#475569", "#334155",
            "#1e293b", "#0f172a", "#020617",
        ],
        "gray" => &[
            "#f9fafb", "#f3f4f6", "#e5e7eb", "#d1d5db", "#9ca3af", "#6b7280", "#4b5563", "#374151",
            "#1f2937", "#111827", "#030712",
        ],
        "zinc" => &[
            "#fafafa", "#f4f4f5", "#e4e4e7", "#d4d4d8", "#a1a1aa", "#71717a", "#52525b", "#3f3f46",
            "#27272a", "#18181b", "#09090b",
        ],
        "neutral" => &[
            "#fafafa", "#f5f5f5", "#e5e5e5", "#d4d4d4", "#a3a3a3", "#737373", "#525252", "#404040",
            "#262626", "#171717", "#0a0a0a",
        ],
        "stone" => &[
            "#fafaf9", "#f5f5f4", "#e7e5e4", "#d6d3d1", "#a8a29e", "#78716c", "#57534e", "#44403c",
            "#292524", "#1c1917", "#0c0a09",
        ],
        "red" => &[
            "#fef2f2", "#fee2e2", "#fecaca", "#fca5a5", "#f87171", "#ef4444", "#dc2626", "#b91c1c",
            "#991b1b", "#7f1d1d", "#450a0a",
        ],
        "orange" => &[
            "#fff7ed", "#ffedd5", "#fed7aa", "#fdba74", "#fb923c", "#f97316", "#ea580c", "#c2410c",
            "#9a3412", "#7c2d12", "#431407",
        ],
        "amber" => &[
            "#fffbeb", "#fef3c7", "#fde68a", "#fcd34d", "#fbbf24", "#f59e0b", "#d97706", "#b45309",
            "#92400e", "#78350f", "#451a03",
        ],
        "yellow" => &[
            "#fefce8", "#fef9c3", "#fef08a", "#fde047", "#facc15", "#eab308", "#ca8a04", "#a16207",
            "#854d0e", "#713f12", "#422006",
        ],
        "lime" => &[
            "#f7fee7", "#ecfccb", "#d9f99d", "#bef264", "#a3e635", "#84cc16", "#65a30d", "#4d7c0f",
            "#3f6212", "#365314", "#1a2e05",
        ],
        "green" => &[
            "#f0fdf4", "#dcfce7", "#bbf7d0", "#86efac", "#4ade80", "#22c55e", "#16a34a", "#15803d",
            "#166534", "#14532d", "#052e16",
        ],
        "emerald" => &[
            "#ecfdf5", "#d1fae5", "#a7f3d0", "#6ee7b7", "#34d399", "#10b981", "#059669", "#047857",
            "#065f46", "#064e3b", "#022c22",
        ],
        "teal" => &[
            "#f0fdfa", "#ccfbf1", "#99f6e4", "#5eead4", "#2dd4bf", "#14b8a6", "#0d9488", "#0f766e",
            "#115e59", "#134e4a", "#042f2e",
        ],
        "cyan" => &[
            "#ecfeff", "#cffafe", "#a5f3fc", "#67e8f9", "#22d3ee", "#06b6d4", "#0891b2", "#0e7490",
            "#155e75", "#164e63", "#083344",
        ],
        "sky" => &[
            "#f0f9ff", "#e0f2fe", "#bae6fd", "#7dd3fc", "#38bdf8", "#0ea5e9", "#0284c7", "#0369a1",
            "#075985", "#0c4a6e", "#082f49",
        ],
        "blue" => &[
            "#eff6ff", "#dbeafe", "#bfdbfe", "#93c5fd", "#60a5fa", "#3b82f6", "#2563eb", "#1d4ed8",
            "#1e40af", "#1e3a8a", "#172554",
        ],
        "indigo" => &[
            "#eef2ff", "#e0e7ff", "#c7d2fe", "#a5b4fc", "#818cf8", "#6366f1", "#4f46e5", "#4338ca",
            "#3730a3", "#312e81", "#1e1b4b",
        ],
        "violet" => &[
            "#f5f3ff", "#ede9fe", "#ddd6fe", "#c4b5fd", "#a78bfa", "#8b5cf6", "#7c3aed", "#6d28d9",
            "#5b21b6", "#4c1d95", "#2e1065",
        ],
        "purple" => &[
            "#faf5ff", "#f3e8ff", "#e9d5ff", "#d8b4fe", "#c084fc", "#a855f7", "#9333ea", "#7e22ce",
            "#6b21a8", "#581c87", "#3b0764",
        ],
        "fuchsia" => &[
            "#fdf4ff", "#fae8ff", "#f5d0fe", "#f0abfc", "#e879f9", "#d946ef", "#c026d3", "#a21caf",
            "#86198f", "#701a75", "#4a044e",
        ],
        "pink" => &[
            "#fdf2f8", "#fce7f3", "#fbcfe8", "#f9a8d4", "#f472b6", "#ec4899", "#db2777", "#be185d",
            "#9d174d", "#831843", "#500724",
        ],
        "rose" => &[
            "#fff1f2", "#ffe4e6", "#fecdd3", "#fda4af", "#fb7185", "#f43f5e", "#e11d48", "#be123c",
            "#9f1239", "#881337", "#4c0519",
        ],
        _ => return None,
    })
}

fn tailwind_color(token: &str) -> Option<(&'static str, &'static str)> {
    let (rest, shade) = token.rsplit_once('-')?;
    let (prefix, palette) = rest.rsplit_once('-')?;
    if prefix.is_empty() || prefix.ends_with(':') {
        return None;
    }
    let steps = [
        "50", "100", "200", "300", "400", "500", "600", "700", "800", "900", "950",
    ];
    let index = steps.iter().position(|step| *step == shade)?;
    let shades = shades(palette)?;
    let fg = match index {
        5 => 10,
        0..5 => 9,
        _ => 1,
    };
    Some((shades[index], shades[fg]))
}

/// Black or white, whichever is on the other side of the Oklab lightness of `hex`.
fn contrast(hex: &str) -> &'static str {
    let channel = |at: usize| {
        let x = u8::from_str_radix(&hex[at..at + 2], 16).unwrap_or(0) as f64 / 255.0;
        if x > 0.04045 {
            ((x + 0.055) / 1.055).powf(2.4)
        } else {
            x / 12.92
        }
    };
    let (r, g, b) = (channel(1), channel(3), channel(5));
    let l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b).cbrt();
    let m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b).cbrt();
    let s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b).cbrt();
    let x = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
    let (k1, k2) = (0.206, 0.03);
    let k3 = (1.0 + k1) / (1.0 + k2);
    let y = k3 * x - k1;
    if 0.5 * (y + (y * y + 4.0 * k2 * k3 * x).sqrt()) < 0.5 {
        "#ffffff"
    } else {
        "#000000"
    }
}

pub fn scan_colors(lines: &[String], tailwind: bool) -> Vec<ColorSpan> {
    let class_byte = |b: &u8| b.is_ascii_alphanumeric() || matches!(b, b':' | b'-');
    let mut out = Vec::new();
    for (line, s) in lines.iter().enumerate() {
        let bytes = s.as_bytes();
        let mut i = 0;
        while i < bytes.len() {
            let col = i;
            if bytes[i] == b'#' {
                let rest = &bytes[i + 1..];
                let digits = rest.iter().take_while(|b| b.is_ascii_hexdigit()).count();
                let hex = if digits == 6 {
                    s[col..col + 7].to_ascii_lowercase()
                } else if digits == 3
                    && !rest.get(3).is_some_and(u8::is_ascii_alphanumeric)
                    && &rest[..3] != b"add"
                {
                    let doubled = s[col + 1..col + 4].chars().flat_map(|c| [c, c]);
                    "#".chars()
                        .chain(doubled)
                        .collect::<String>()
                        .to_ascii_lowercase()
                } else {
                    i += 1;
                    continue;
                };
                i += digits + 1;
                out.push(ColorSpan {
                    line,
                    col,
                    end_col: i,
                    fg: contrast(&hex).into(),
                    hex,
                });
            } else if tailwind && class_byte(&bytes[i]) {
                i += bytes[i..].iter().take_while(|b| class_byte(b)).count();
                if let Some((hex, fg)) = tailwind_color(&s[col..i]) {
                    out.push(ColorSpan {
                        line,
                        col,
                        end_col: i,
                        hex: hex.into(),
                        fg: fg.into(),
                    });
                }
            } else {
                i += 1
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn found(s: &str, tailwind: bool) -> Vec<(String, String, String)> {
        scan_colors(&[s.into()], tailwind)
            .into_iter()
            .map(|v| (s[v.col..v.end_col].into(), v.hex, v.fg))
            .collect()
    }

    fn row(text: &str, hex: &str, fg: &str) -> (String, String, String) {
        (text.into(), hex.into(), fg.into())
    }

    #[test]
    fn hex_and_shorthand() {
        assert_eq!(
            found(
                "é #AbCDEF x#123456 ##fff #add #abcd #abcdef0 #12345678 #012345! bg-sky-500",
                false
            ),
            [
                row("#AbCDEF", "#abcdef", "#000000"),
                row("#123456", "#123456", "#ffffff"),
                row("#fff", "#ffffff", "#000000"),
                row("#012345", "#012345", "#ffffff"),
            ]
        );
    }

    #[test]
    fn tailwind_classes() {
        assert_eq!(
            found(
                "hover:bg-sky-500 text-emerald-400/80 from-slate-700 sky-500 bg-black bg-nope-500 bg-sky-550",
                true
            ),
            [
                row("hover:bg-sky-500", "#0ea5e9", "#082f49"),
                row("text-emerald-400", "#34d399", "#064e3b"),
                row("from-slate-700", "#334155", "#f1f5f9"),
            ]
        );
    }
}
