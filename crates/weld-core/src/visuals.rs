#[derive(Debug, PartialEq, Eq)]
pub struct ColorSpan {
    pub line: usize,
    pub col: usize,
    pub end_col: usize,
    pub hex: String,
}

// Tailwind 3.4.17 src/public/colors.js (MIT, Tailwind Labs).
// Use the sRGB hex mapping for the shared v3/v4 shade names.
fn color(token: &str) -> Option<&'static str> {
    let base = token.split_once('/').map_or(token, |(base, _)| base);
    let (prefix, suffix) = base.rsplit_once('-')?;
    let (utility, hex) = match suffix {
        "black" => (prefix, "#000000"),
        "white" => (prefix, "#ffffff"),
        _ => {
            let (utility, palette) = prefix.rsplit_once('-')?;
            let index = match suffix {
                "50" => 0,
                "100" => 1,
                "200" => 2,
                "300" => 3,
                "400" => 4,
                "500" => 5,
                "600" => 6,
                "700" => 7,
                "800" => 8,
                "900" => 9,
                "950" => 10,
                _ => return None,
            };
            let shades = match palette {
                "slate" => &[
                    "#f8fafc", "#f1f5f9", "#e2e8f0", "#cbd5e1", "#94a3b8", "#64748b", "#475569",
                    "#334155", "#1e293b", "#0f172a", "#020617",
                ],
                "gray" => &[
                    "#f9fafb", "#f3f4f6", "#e5e7eb", "#d1d5db", "#9ca3af", "#6b7280", "#4b5563",
                    "#374151", "#1f2937", "#111827", "#030712",
                ],
                "zinc" => &[
                    "#fafafa", "#f4f4f5", "#e4e4e7", "#d4d4d8", "#a1a1aa", "#71717a", "#52525b",
                    "#3f3f46", "#27272a", "#18181b", "#09090b",
                ],
                "neutral" => &[
                    "#fafafa", "#f5f5f5", "#e5e5e5", "#d4d4d4", "#a3a3a3", "#737373", "#525252",
                    "#404040", "#262626", "#171717", "#0a0a0a",
                ],
                "stone" => &[
                    "#fafaf9", "#f5f5f4", "#e7e5e4", "#d6d3d1", "#a8a29e", "#78716c", "#57534e",
                    "#44403c", "#292524", "#1c1917", "#0c0a09",
                ],
                "red" => &[
                    "#fef2f2", "#fee2e2", "#fecaca", "#fca5a5", "#f87171", "#ef4444", "#dc2626",
                    "#b91c1c", "#991b1b", "#7f1d1d", "#450a0a",
                ],
                "orange" => &[
                    "#fff7ed", "#ffedd5", "#fed7aa", "#fdba74", "#fb923c", "#f97316", "#ea580c",
                    "#c2410c", "#9a3412", "#7c2d12", "#431407",
                ],
                "amber" => &[
                    "#fffbeb", "#fef3c7", "#fde68a", "#fcd34d", "#fbbf24", "#f59e0b", "#d97706",
                    "#b45309", "#92400e", "#78350f", "#451a03",
                ],
                "yellow" => &[
                    "#fefce8", "#fef9c3", "#fef08a", "#fde047", "#facc15", "#eab308", "#ca8a04",
                    "#a16207", "#854d0e", "#713f12", "#422006",
                ],
                "lime" => &[
                    "#f7fee7", "#ecfccb", "#d9f99d", "#bef264", "#a3e635", "#84cc16", "#65a30d",
                    "#4d7c0f", "#3f6212", "#365314", "#1a2e05",
                ],
                "green" => &[
                    "#f0fdf4", "#dcfce7", "#bbf7d0", "#86efac", "#4ade80", "#22c55e", "#16a34a",
                    "#15803d", "#166534", "#14532d", "#052e16",
                ],
                "emerald" => &[
                    "#ecfdf5", "#d1fae5", "#a7f3d0", "#6ee7b7", "#34d399", "#10b981", "#059669",
                    "#047857", "#065f46", "#064e3b", "#022c22",
                ],
                "teal" => &[
                    "#f0fdfa", "#ccfbf1", "#99f6e4", "#5eead4", "#2dd4bf", "#14b8a6", "#0d9488",
                    "#0f766e", "#115e59", "#134e4a", "#042f2e",
                ],
                "cyan" => &[
                    "#ecfeff", "#cffafe", "#a5f3fc", "#67e8f9", "#22d3ee", "#06b6d4", "#0891b2",
                    "#0e7490", "#155e75", "#164e63", "#083344",
                ],
                "sky" => &[
                    "#f0f9ff", "#e0f2fe", "#bae6fd", "#7dd3fc", "#38bdf8", "#0ea5e9", "#0284c7",
                    "#0369a1", "#075985", "#0c4a6e", "#082f49",
                ],
                "blue" => &[
                    "#eff6ff", "#dbeafe", "#bfdbfe", "#93c5fd", "#60a5fa", "#3b82f6", "#2563eb",
                    "#1d4ed8", "#1e40af", "#1e3a8a", "#172554",
                ],
                "indigo" => &[
                    "#eef2ff", "#e0e7ff", "#c7d2fe", "#a5b4fc", "#818cf8", "#6366f1", "#4f46e5",
                    "#4338ca", "#3730a3", "#312e81", "#1e1b4b",
                ],
                "violet" => &[
                    "#f5f3ff", "#ede9fe", "#ddd6fe", "#c4b5fd", "#a78bfa", "#8b5cf6", "#7c3aed",
                    "#6d28d9", "#5b21b6", "#4c1d95", "#2e1065",
                ],
                "purple" => &[
                    "#faf5ff", "#f3e8ff", "#e9d5ff", "#d8b4fe", "#c084fc", "#a855f7", "#9333ea",
                    "#7e22ce", "#6b21a8", "#581c87", "#3b0764",
                ],
                "fuchsia" => &[
                    "#fdf4ff", "#fae8ff", "#f5d0fe", "#f0abfc", "#e879f9", "#d946ef", "#c026d3",
                    "#a21caf", "#86198f", "#701a75", "#4a044e",
                ],
                "pink" => &[
                    "#fdf2f8", "#fce7f3", "#fbcfe8", "#f9a8d4", "#f472b6", "#ec4899", "#db2777",
                    "#be185d", "#9d174d", "#831843", "#500724",
                ],
                "rose" => &[
                    "#fff1f2", "#ffe4e6", "#fecdd3", "#fda4af", "#fb7185", "#f43f5e", "#e11d48",
                    "#be123c", "#9f1239", "#881337", "#4c0519",
                ],
                _ => return None,
            };
            (utility, shades[index])
        }
    };
    matches!(
        utility,
        "bg" | "text"
            | "border"
            | "border-t"
            | "border-r"
            | "border-b"
            | "border-l"
            | "border-x"
            | "border-y"
            | "ring"
            | "ring-offset"
            | "fill"
            | "stroke"
            | "from"
            | "via"
            | "to"
            | "accent"
            | "caret"
            | "decoration"
            | "outline"
            | "shadow"
            | "divide"
            | "placeholder"
    )
    .then_some(hex)
}

fn word(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

pub fn scan_colors(lines: &[String]) -> Vec<ColorSpan> {
    let mut out = Vec::new();
    for (line, s) in lines.iter().enumerate() {
        let bytes = s.as_bytes();
        if bytes.len() > 1000 {
            continue;
        }
        let mut i = 0;
        while i < bytes.len() {
            let col = i;
            if bytes[i] == b'#'
                && (i == 0 || !(word(bytes[i - 1]) || bytes[i - 1] == b'#'))
                && bytes
                    .get(i + 1..i + 7)
                    .is_some_and(|b| b.iter().all(u8::is_ascii_hexdigit))
                && !bytes.get(i + 7).is_some_and(u8::is_ascii_hexdigit)
            {
                i += 7;
                out.push(ColorSpan {
                    line,
                    col,
                    end_col: i,
                    hex: s[col..i].to_ascii_lowercase(),
                });
            } else if word(bytes[i]) || bytes[i] == b'-' {
                while i < bytes.len() && (word(bytes[i]) || bytes[i] == b'-') {
                    i += 1
                }
                if bytes.get(i) == Some(&b'/') && bytes.get(i + 1).is_some_and(u8::is_ascii_digit) {
                    i += 1;
                    while bytes.get(i).is_some_and(u8::is_ascii_digit) {
                        i += 1
                    }
                    if bytes.get(i).is_some_and(|&b| word(b) || b == b'-') {
                        continue;
                    }
                }
                if let Some(hex) = color(&s[col..i]) {
                    out.push(ColorSpan {
                        line,
                        col,
                        end_col: i,
                        hex: hex.into(),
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
    #[test]
    fn byte_offsets() {
        let spans = scan_colors(&[
            "#123456".repeat(150),
            "é #AbCDEF x#123456 _#123456 ##abcdef #abcdef0 #12345678 #012345!".into(),
        ]);
        assert_eq!(spans.len(), 2);
        assert_eq!(
            spans[0],
            ColorSpan {
                line: 1,
                col: 3,
                end_col: 10,
                hex: "#abcdef".into()
            }
        );
        assert_eq!(spans[1].hex, "#012345");
    }
    #[test]
    fn utilities() {
        let s = "hover:bg-sky-500 dark:md:text-emerald-400/80 ring-offset-white border-x-rose-950/50 fill-black from-slate-50 foo-bg-red-500 _bg-white bg-black_x text-red-500/80px";
        let spans = scan_colors(&[s.into()]);
        assert_eq!(
            spans
                .iter()
                .map(|v| (&s[v.col..v.end_col], v.hex.as_str()))
                .collect::<Vec<_>>(),
            [
                ("bg-sky-500", "#0ea5e9"),
                ("text-emerald-400/80", "#34d399"),
                ("ring-offset-white", "#ffffff"),
                ("border-x-rose-950/50", "#4c0519"),
                ("fill-black", "#000000"),
                ("from-slate-50", "#f8fafc")
            ]
        );
    }
}
