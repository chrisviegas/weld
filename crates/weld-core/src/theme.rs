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
pub struct ThemeData {
    pub source: String,
    pub is_light: bool,
    pub palette: ThemePalette,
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

pub fn luminance(hex: &str) -> f64 {
    let Some((r, g, b)) = parse_hex(hex) else {
        return 0.0;
    };
    0.299 * (r as f64) + 0.587 * (g as f64) + 0.114 * (b as f64)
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

/// What Omarchy calls color0 to color15 (default/themed/kitty.conf.tpl).
const TERMINAL: [&str; 16] = [
    "background",
    "red",
    "green",
    "yellow",
    "blue",
    "magenta",
    "cyan",
    "foreground",
    "muted",
    "bright_red",
    "bright_green",
    "bright_yellow",
    "bright_blue",
    "bright_magenta",
    "bright_cyan",
    "bright_foreground",
];

pub fn load_theme(path: &Path) -> ThemeData {
    let mut palette = ThemePalette::default();
    let mut source = "fallback".to_string();

    if let Ok(content) = fs::read_to_string(path) {
        let parsed = parse_colors_toml(&content);
        if !parsed.is_empty() {
            source = path.to_string_lossy().into_owned();
            let set = |target: &mut String, names: [&str; 2]| {
                if let Some(v) = names.iter().find_map(|name| parsed.get(*name)) {
                    *target = v.clone();
                }
            };
            set(&mut palette.accent, ["accent", "blue"]);
            set(&mut palette.cursor, ["cursor", "bright_foreground"]);
            set(&mut palette.foreground, ["foreground", "color7"]);
            set(&mut palette.background, ["background", "color0"]);
            set(&mut palette.selection_foreground, ["selection_foreground", "foreground"]);
            set(&mut palette.selection_background, ["selection_background", "selection"]);
            for (i, name) in TERMINAL.iter().enumerate() {
                set(&mut palette.colors[i], [&format!("color{i}"), name]);
            }
        }
    }

    ThemeData {
        source,
        is_light: luminance(&palette.background) > 128.0,
        palette,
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
    }

    #[test]
    fn reads_named_colors() {
        let dir = tempdir().unwrap();
        let file = dir.path().join("colors.toml");
        let names = "background = \"#282828\"\nblue = \"#7daea3\"\nmuted = \"#665c54\"\nselection = \"#504945\"\n";
        fs::write(&file, names).unwrap();

        let palette = load_theme(&file).palette;
        assert_eq!(palette.colors[0], "#282828");
        assert_eq!(palette.colors[4], "#7daea3");
        assert_eq!(palette.colors[8], "#665c54");
        assert_eq!(palette.selection_background, "#504945");
    }

    #[test]
    fn missing_file_uses_dark_fallback() {
        let data = load_theme(Path::new("/nonexistent/weld/colors.toml"));
        assert!(!data.is_light);
        assert_eq!(data.source, "fallback");
    }
}
