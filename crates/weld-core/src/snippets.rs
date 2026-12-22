use serde_json::Value;
use std::{
    collections::{HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SnippetEntry {
    pub prefix: String,
    pub body: String,
    pub description: String,
    pub source: String,
}

type Entries = Vec<SnippetEntry>;
struct View {
    entries: Entries,
    prefixes: Vec<String>,
}
#[derive(Default)]
struct SnippetCatalog {
    languages: HashMap<String, Entries>,
    views: Mutex<HashMap<String, Arc<View>>>,
}
type Catalogs = HashMap<Vec<PathBuf>, Arc<SnippetCatalog>>;
static CACHE: OnceLock<Mutex<Catalogs>> = OnceLock::new();

// Replace comments with whitespace. Track the last significant comma so
// comments between a trailing comma and its closing delimiter are harmless.
fn json(path: &Path) -> Option<Value> {
    let mut b = fs::read(path).ok()?;
    let mut i = 0;
    let mut comma = None;
    while i < b.len() {
        match b[i] {
            b'"' => {
                comma = None;
                i += 1;
                while i < b.len() {
                    match b[i] {
                        b'\\' => i += 2,
                        b'"' => {
                            i += 1;
                            break;
                        }
                        _ => i += 1,
                    }
                }
            }
            b'/' if b.get(i + 1) == Some(&b'/') => {
                while i < b.len() && !matches!(b[i], b'\r' | b'\n') {
                    b[i] = b' ';
                    i += 1
                }
            }
            b'/' if b.get(i + 1) == Some(&b'*') => {
                let end = i + 2 + b[i + 2..].windows(2).position(|w| w == b"*/")? + 2;
                b[i..end].fill(b' ');
                i = end
            }
            c => {
                if !c.is_ascii_whitespace() {
                    if matches!(c, b']' | b'}')
                        && let Some(pos) = comma
                    {
                        b[pos] = b' ';
                    }
                    comma = (c == b',').then_some(i);
                }
                i += 1
            }
        }
    }
    serde_json::from_slice(b.strip_prefix(&[239, 187, 191]).unwrap_or(&b)).ok()
}

fn strings(value: &Value) -> Vec<&str> {
    match value {
        Value::String(s) => vec![s],
        Value::Array(a) => a.iter().filter_map(Value::as_str).collect(),
        _ => vec![],
    }
}

impl SnippetCatalog {
    fn add(&mut self, path: &Path, langs: &[&str]) {
        let Some(Value::Object(items)) = json(path) else {
            return;
        };
        for (name, item) in items {
            let lines = strings(&item["body"]);
            if lines.is_empty() {
                continue;
            }
            let description = strings(&item["description"]).join("\n");
            for prefix in strings(&item["prefix"]) {
                let entry = SnippetEntry {
                    prefix: prefix.into(),
                    body: lines.join("\n"),
                    description: if description.is_empty() {
                        name.clone()
                    } else {
                        description.clone()
                    },
                    source: path.display().to_string(),
                };
                for lang in langs {
                    self.languages
                        .entry((*lang).into())
                        .or_default()
                        .push(entry.clone());
                }
            }
        }
    }
    fn load(dirs: &[PathBuf]) -> Self {
        let mut catalog = Self::default();
        for dir in dirs {
            let manifest = dir.join("package.json");
            if manifest.exists() {
                if let Some(package) = json(&manifest)
                    && let Some(items) = package["contributes"]["snippets"].as_array()
                {
                    for item in items {
                        if let Some(path) = item["path"].as_str() {
                            catalog.add(&dir.join(path), &strings(&item["language"]));
                        }
                    }
                }
            } else if let Ok(files) = fs::read_dir(dir) {
                for file in files.flatten() {
                    let path = file.path();
                    if path.extension().is_some_and(|s| s == "json")
                        && let Some(lang) = path.file_stem().and_then(|s| s.to_str())
                    {
                        catalog.add(&path, &[lang]);
                    }
                }
            }
        }
        catalog
    }
    fn view(&self, ft: &str) -> Arc<View> {
        let scopes: &[&str] = match ft {
            "typescriptreact" => &[
                "typescriptreact",
                "typescript",
                "javascriptreact",
                "javascript",
            ],
            "typescript" => &["typescript", "javascript"],
            "javascriptreact" => &["javascriptreact", "javascript"],
            "sh" | "bash" | "zsh" => &["shellscript", "sh", "bash"],
            "dockerfile" => &["dockerfile", "docker"],
            "yaml.docker-compose" => &["yaml", "dockercompose"],
            _ => &[ft],
        };
        // Unknown filetypes share a global-only view.
        let key = if scopes
            .iter()
            .any(|s| self.languages.contains_key(*s) || BUILTINS.iter().any(|b| b.0 == *s))
        {
            ft
        } else {
            ""
        };
        let mut views = self.views.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(v) = views.get(key) {
            return v.clone();
        }
        let mut entries: Entries = scopes
            .iter()
            .chain(&["all", "global"])
            .filter_map(|s| self.languages.get(*s))
            .flatten()
            .cloned()
            .collect();
        for &(lang, prefix, description, body) in BUILTINS {
            if scopes.contains(&lang) {
                entries.push(SnippetEntry {
                    prefix: prefix.into(),
                    description: description.into(),
                    body: body.into(),
                    source: "builtin".into(),
                });
            }
        }
        let mut seen = HashSet::new();
        entries.retain(|s| seen.insert((s.prefix.clone(), s.body.clone())));
        entries.sort_by(|a, b| a.prefix.cmp(&b.prefix));
        let view = Arc::new(View {
            prefixes: entries.iter().map(|s| s.prefix.clone()).collect(),
            entries,
        });
        views.insert(key.into(), view.clone());
        view
    }
}

fn view(dirs: &[PathBuf], ft: &str) -> Arc<View> {
    let mut cache = CACHE
        .get_or_init(Default::default)
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let catalog = if let Some(c) = cache.get(dirs) {
        c.clone()
    } else {
        let c = Arc::new(SnippetCatalog::load(dirs));
        cache.insert(dirs.to_vec(), c.clone());
        c
    };
    drop(cache);
    catalog.view(ft)
}

pub fn snippets_for_ft(search_dirs: &[PathBuf], filetype: &str) -> Entries {
    view(search_dirs, filetype).entries.clone()
}

pub fn query_snippets(
    search_dirs: &[PathBuf],
    filetype: &str,
    prefix: &str,
    limit: usize,
) -> Entries {
    if limit == 0 {
        return vec![];
    }
    let v = view(search_dirs, filetype);
    let start = v.prefixes.partition_point(|p| p.as_str() < prefix);
    let mut result: Entries = v.entries[start..]
        .iter()
        .take_while(|e| e.prefix.starts_with(prefix))
        .take(limit)
        .cloned()
        .collect();
    if result.len() < limit && !prefix.is_empty() {
        let remaining = limit - result.len();
        result.extend(
            crate::fuzzy_rank(prefix, &v.prefixes, limit)
                .into_iter()
                .filter(|m| !m.text.starts_with(prefix))
                .take(remaining)
                .map(|m| v.entries[m.index].clone()),
        );
    }
    result
}

const BUILTINS: &[(&str, &str, &str, &str)] = &[
    (
        "lua",
        "fn",
        "Local function",
        "local function ${1:name}($2)\n\t$0\nend",
    ),
    (
        "lua",
        "req",
        "Require module",
        "local ${1:mod} = require(\"$1\")$0",
    ),
    (
        "lua",
        "for",
        "Iterate pairs",
        "for ${1:k}, ${2:v} in pairs(${3:t}) do\n\t$0\nend",
    ),
    (
        "lua",
        "if",
        "Conditional",
        "if ${1:condition} then\n\t$0\nend",
    ),
    ("rust", "fn", "Function", "fn ${1:name}($2) {\n\t$0\n}"),
    (
        "rust",
        "test",
        "Unit test",
        "#[test]\nfn ${1:name}() {\n\t$0\n}",
    ),
    (
        "rust",
        "impl",
        "Implementation",
        "impl ${1:Type} {\n\t$0\n}",
    ),
    (
        "rust",
        "match",
        "Match expression",
        "match ${1:value} {\n\t${2:pattern} => $0,\n}",
    ),
    ("go", "fn", "Function", "func ${1:name}($2) $3 {\n\t$0\n}"),
    (
        "go",
        "iferr",
        "Return error",
        "if err != nil {\n\treturn err\n}\n$0",
    ),
    (
        "go",
        "for",
        "Range loop",
        "for ${1:i}, ${2:v} := range ${3:items} {\n\t$0\n}",
    ),
    ("python", "def", "Function", "def ${1:name}($2):\n    $0"),
    ("python", "class", "Class", "class ${1:Name}:\n    $0"),
    (
        "python",
        "main",
        "Main guard",
        "if __name__ == \"__main__\":\n    $0",
    ),
    (
        "python",
        "for",
        "For loop",
        "for ${1:item} in ${2:items}:\n    $0",
    ),
    (
        "typescript",
        "interface",
        "Interface",
        "interface ${1:Name} {\n\t$0\n}",
    ),
    (
        "typescript",
        "type",
        "Type alias",
        "type ${1:Name} = ${2:string};$0",
    ),
    (
        "javascript",
        "fn",
        "Function",
        "function ${1:name}($2) {\n\t$0\n}",
    ),
    ("javascript", "log", "Console log", "console.log($1);$0"),
    (
        "javascript",
        "imp",
        "Import",
        "import { $1 } from '${2:module}';$0",
    ),
    ("javascript", "af", "Arrow function", "($1) => {\n\t$0\n}"),
    (
        "html",
        "!",
        "HTML document",
        "<!doctype html>\n<html>\n<head><title>$1</title></head>\n<body>\n\t$0\n</body>\n</html>",
    ),
    ("html", "a", "Anchor", "<a href=\"$1\">$0</a>"),
    ("html", "div", "Division", "<div class=\"$1\">$0</div>"),
    (
        "css",
        "flex",
        "Flexbox",
        "display: flex;\njustify-content: ${1:center};\nalign-items: ${2:center};$0",
    ),
    (
        "css",
        "grid",
        "Grid",
        "display: grid;\ngrid-template-columns: repeat(${1:2}, 1fr);$0",
    ),
    (
        "css",
        "media",
        "Media query",
        "@media (min-width: ${1:768px}) {\n\t$0\n}",
    ),
    ("markdown", "link", "Link", "[${1:text}](${2:url})$0"),
    ("markdown", "code", "Code block", "```$1\n$0\n```"),
    ("markdown", "task", "Task", "- [ ] $0"),
    (
        "sh",
        "shebang",
        "Bash script",
        "#!/usr/bin/env bash\nset -euo pipefail\n\n$0",
    ),
    ("sh", "if", "Conditional", "if ${1:command}; then\n\t$0\nfi"),
    (
        "sh",
        "for",
        "For loop",
        "for ${1:item} in ${2:items}; do\n\t$0\ndone",
    ),
    ("dockerfile", "from", "Base image", "FROM ${1:alpine}\n$0"),
    (
        "dockerfile",
        "copy",
        "Copy files",
        "COPY ${1:.} ${2:/app}\n$0",
    ),
    (
        "sql",
        "select",
        "Select rows",
        "SELECT ${1:*} FROM ${2:table_name} WHERE ${3:condition};$0",
    ),
    (
        "sql",
        "insert",
        "Insert row",
        "INSERT INTO ${1:table_name} ($2) VALUES ($3);$0",
    ),
    ("json", "obj", "Object", "{\n\t\"${1:key}\": $0\n}"),
    ("json", "arr", "Array", "[\n\t$0\n]"),
    ("yaml", "list", "List", "${1:key}:\n  - $0"),
    ("yaml", "map", "Mapping", "${1:key}:\n  ${2:child}: $0"),
];

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn manifest_jsonc_and_cache() {
        let d = tempfile::tempdir().unwrap();
        let dirs = [d.path().to_owned()];
        fs::write(d.path().join("package.json"),r#"{"contributes":{"snippets":[{"language":["javascriptreact","lua"],"path":"./sample.json",},{"language":"global","path":"common.json"},]}}"#).unwrap();
        fs::write(
            d.path().join("common.json"),
            r#"{"common":{"prefix":"global_test","body":"shared"}}"#,
        )
        .unwrap();
        let file = d.path().join("sample.json");
        fs::write(&file,r#"{// comment
 "demo":{"prefix":["abc","ab",],"body":["http://a/*b*/", "quote \" //",/* test */],"description":["one","two"],},
 "duplicate":{"prefix":"abc","body":["http://a/*b*/","quote \" //"]},}"#).unwrap();
        let entries = query_snippets(&dirs, "typescriptreact", "ab", 2);
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].prefix, "ab");
        assert_eq!(entries[0].body, "http://a/*b*/\nquote \" //");
        assert_eq!(entries[0].description, "one\ntwo");
        fs::remove_file(file).unwrap();
        assert_eq!(query_snippets(&dirs, "lua", "ac", 1)[0].prefix, "abc");
        assert_eq!(snippets_for_ft(&dirs, "unknown")[0].description, "common");
        assert_eq!(
            snippets_for_ft(&dirs, "lua")
                .iter()
                .filter(|e| e.prefix == "abc")
                .count(),
            1
        );
    }
    #[test]
    fn direct_priority_and_aliases() {
        let d = tempfile::tempdir().unwrap();
        let dirs = [d.path().to_owned()];
        fs::write(
            d.path().join("sh.json"),
            r#"{"custom":{"prefix":"if","body":"if ${1:command}; then\n\t$0\nfi"}}"#,
        )
        .unwrap();
        let entries = snippets_for_ft(&dirs, "zsh");
        assert_eq!(entries.iter().filter(|e| e.prefix == "if").count(), 1);
        assert_eq!(
            query_snippets(&dirs, "bash", "if", 1)[0].description,
            "custom"
        );
        assert!(query_snippets(&[], "go", "", 0).is_empty());
        for ft in [
            "lua",
            "rust",
            "go",
            "python",
            "typescript",
            "javascriptreact",
            "html",
            "css",
            "markdown",
            "sh",
            "dockerfile",
            "sql",
            "json",
            "yaml.docker-compose",
        ] {
            let all = snippets_for_ft(&[], ft);
            assert!(all.len() >= 2 && all.windows(2).all(|w| w[0].prefix <= w[1].prefix));
            assert_eq!(query_snippets(&[], ft, "", 2), all[..2]);
        }
    }
    #[test]
    fn friendly_snippets() {
        let dir = PathBuf::from("/home/viegas/.local/share/nvim/lazy/friendly-snippets");
        if dir.exists() {
            let all = snippets_for_ft(&[dir], "rust");
            assert!(
                all.iter()
                    .any(|e| e.source.contains("rust") && !e.body.is_empty())
            );
        }
    }
}
