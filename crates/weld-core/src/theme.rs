use std::collections::HashMap;
use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ThemePalette {
    pub accent: String,
    pub cursor: String,
    pub foreground: String,
    pub background: String,
    pub selection_foreground: String,
    pub selection_background: String,
    pub colors: [String; 16],
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DerivedColors {
    pub bg_subtle: String,
    pub bg_surface: String,
    pub bg_float: String,
    pub bg_accent: String,
    pub border: String,
    pub subtle: String,
    pub comment_fg: String,
    pub delimiter_fg: String,
    pub bracket_fg: String,
    pub err_bg: String,
    pub warn_bg: String,
    pub info_bg: String,
    pub hint_bg: String,
    pub diff_add_bg: String,
    pub diff_change_bg: String,
    pub diff_delete_bg: String,
    pub diff_text_bg: String,
    pub color_column: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ThemeData {
    pub source: String,
    pub is_light: bool,
    pub palette: ThemePalette,
    pub derived: DerivedColors,
}

impl Default for ThemePalette {
    fn default() -> Self {
        Self {
            accent: "#6e94b2".to_string(),
            cursor: "#cdcdcd".to_string(),
            foreground: "#cdcdcd".to_string(),
            background: "#141415".to_string(),
            selection_foreground: "#cdcdcd".to_string(),
            selection_background: "#405065".to_string(),
            colors: [
                "#252530".to_string(),
                "#d8647e".to_string(),
                "#7fa563".to_string(),
                "#f3be7c".to_string(),
                "#6e94b2".to_string(),
                "#bb9dbd".to_string(),
                "#aeaed1".to_string(),
                "#cdcdcd".to_string(),
                "#606079".to_string(),
                "#e08398".to_string(),
                "#99b782".to_string(),
                "#f5cb96".to_string(),
                "#8ba9c1".to_string(),
                "#c9b1ca".to_string(),
                "#bebeda".to_string(),
                "#d7d7d7".to_string(),
            ],
        }
    }
}

fn parse_hex(hex: &str) -> Option<(u8, u8, u8)> {
    let h = hex.strip_prefix('#')?;
    if h.len() != 6 || !h.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let r = u8::from_str_radix(&h[0..2], 16).ok()?;
    let g = u8::from_str_radix(&h[2..4], 16).ok()?;
    let b = u8::from_str_radix(&h[4..6], 16).ok()?;
    Some((r, g, b))
}

fn format_hex(r: f64, g: f64, b: f64) -> String {
    let clamp = |v: f64| -> u8 { v.round().clamp(0.0, 255.0) as u8 };
    format!("#{:02x}{:02x}{:02x}", clamp(r), clamp(g), clamp(b))
}

pub fn luminance(hex: &str) -> f64 {
    let Some((r, g, b)) = parse_hex(hex) else {
        return 0.0;
    };
    0.299 * (r as f64) + 0.587 * (g as f64) + 0.114 * (b as f64)
}

pub fn blend(fg: &str, bg: &str, alpha: f64) -> String {
    let (fr, fg_c, fb) = parse_hex(fg).unwrap_or((0, 0, 0));
    let (br, bg_c, bb) = parse_hex(bg).unwrap_or((0, 0, 0));
    format_hex(
        alpha * (fr as f64) + (1.0 - alpha) * (br as f64),
        alpha * (fg_c as f64) + (1.0 - alpha) * (bg_c as f64),
        alpha * (fb as f64) + (1.0 - alpha) * (bb as f64),
    )
}

pub fn parse_colors_toml(content: &str) -> HashMap<String, String> {
    let mut map = HashMap::new();
    for raw_line in content.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with('[') {
            continue;
        }
        let Some((lhs, rhs)) = line.split_once('=') else {
            continue;
        };
        let key = lhs.trim();
        let rhs = rhs.trim();
        let quote = rhs.as_bytes().first().copied();
        if quote != Some(b'"') && quote != Some(b'\'') {
            continue;
        }
        let q = quote.unwrap() as char;
        let rest = &rhs[1..];
        let Some(end) = rest.find(q) else { continue };
        let val = rest[..end].trim();
        if parse_hex(val).is_some() {
            map.insert(key.to_string(), val.to_ascii_lowercase());
        }
    }
    map
}

pub fn load_theme(path: &Path) -> ThemeData {
    let mut palette = ThemePalette::default();
    let mut source = "fallback".to_string();

    if let Ok(content) = fs::read_to_string(path) {
        let parsed = parse_colors_toml(&content);
        if !parsed.is_empty() {
            source = path.to_string_lossy().into_owned();
            if let Some(v) = parsed.get("accent") {
                palette.accent = v.clone();
            }
            if let Some(v) = parsed.get("cursor") {
                palette.cursor = v.clone();
            }
            if let Some(v) = parsed.get("foreground") {
                palette.foreground = v.clone();
            }
            if let Some(v) = parsed.get("background") {
                palette.background = v.clone();
            }
            if let Some(v) = parsed.get("selection_foreground") {
                palette.selection_foreground = v.clone();
            }
            if let Some(v) = parsed.get("selection_background") {
                palette.selection_background = v.clone();
            }
            for i in 0..16 {
                if let Some(v) = parsed.get(&format!("color{i}")) {
                    palette.colors[i] = v.clone();
                }
            }
        }
    }

    let is_light = luminance(&palette.background) > 128.0;
    let bg = &palette.background;
    let fg = &palette.foreground;
    let accent = &palette.accent;
    let red = &palette.colors[1];
    let green = &palette.colors[2];
    let yellow = &palette.colors[3];
    let blue = &palette.colors[4];
    let cyan = &palette.colors[6];
    let muted = &palette.colors[8];

    let derived = DerivedColors {
        bg_subtle: blend(fg, bg, if is_light { 0.05 } else { 0.06 }),
        bg_surface: blend(fg, bg, if is_light { 0.08 } else { 0.10 }),
        bg_float: blend(fg, bg, if is_light { 0.04 } else { 0.05 }),
        bg_accent: blend(accent, bg, if is_light { 0.18 } else { 0.24 }),
        border: blend(fg, bg, if is_light { 0.24 } else { 0.28 }),
        subtle: blend(fg, bg, if is_light { 0.32 } else { 0.34 }),
        comment_fg: blend(fg, muted, if is_light { 0.15 } else { 0.10 }),
        delimiter_fg: blend(fg, muted, 0.50),
        bracket_fg: blend(fg, muted, 0.65),
        err_bg: blend(red, bg, if is_light { 0.10 } else { 0.14 }),
        warn_bg: blend(yellow, bg, if is_light { 0.10 } else { 0.14 }),
        info_bg: blend(blue, bg, if is_light { 0.10 } else { 0.14 }),
        hint_bg: blend(cyan, bg, if is_light { 0.10 } else { 0.14 }),
        diff_add_bg: blend(green, bg, if is_light { 0.14 } else { 0.16 }),
        diff_change_bg: blend(blue, bg, if is_light { 0.12 } else { 0.15 }),
        diff_delete_bg: blend(red, bg, if is_light { 0.14 } else { 0.16 }),
        diff_text_bg: blend(blue, bg, if is_light { 0.24 } else { 0.30 }),
        color_column: if is_light {
            "#d6d0ca".to_string()
        } else {
            "#3b3432".to_string()
        },
    };

    ThemeData {
        source,
        is_light,
        palette,
        derived,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn parses_omarchy_toml_and_detects_light_dark() {
        let dir = tempdir().unwrap();
        let file = dir.path().join("colors.toml");
        fs::write(
            &file,
            r##"
            # sample omarchy theme
            accent = "#6e94b2"
            background = "#f5f2ed"
            foreground = "#222222"
            color1 = "#c94c4c"
            "##,
        )
        .unwrap();

        let data = load_theme(&file);
        assert!(data.is_light);
        assert_eq!(data.palette.accent, "#6e94b2");
        assert_eq!(data.palette.colors[1], "#c94c4c");
        assert_eq!(data.derived.color_column, "#d6d0ca");
    }

    #[test]
    fn missing_file_uses_dark_fallback() {
        let data = load_theme(Path::new("/nonexistent/weld/colors.toml"));
        assert!(!data.is_light);
        assert_eq!(data.source, "fallback");
        assert_eq!(data.derived.color_column, "#3b3432");
    }
}
