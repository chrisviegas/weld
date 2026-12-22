use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LintRequest {
    pub linter: String,
    pub executable: String,
    pub path: PathBuf,
    pub cwd: PathBuf,
    pub content: Option<String>,
    pub extra_args: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LintDiagnostic {
    /// 0-based line number (ready for `vim.diagnostic.set`)
    pub lnum: usize,
    /// 0-based end line number
    pub end_lnum: usize,
    /// 0-based byte column
    pub col: usize,
    /// 0-based end byte column
    pub end_col: usize,
    /// Neovim severity: 1=ERROR, 2=WARN, 3=INFO, 4=HINT
    pub severity: u8,
    pub source: String,
    pub code: Option<String>,
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct LintResult {
    pub linter: String,
    pub diagnostics: Vec<LintDiagnostic>,
    pub cancelled: bool,
}

fn map_severity(s: &str) -> u8 {
    match s.to_ascii_lowercase().as_str() {
        "error" | "err" | "fatal" => 1,
        "warning" | "warn" => 2,
        "info" | "information" => 3,
        "style" | "hint" | "convention" | "refactor" => 4,
        _ => 2,
    }
}

fn run_command(
    exe: &str,
    args: &[String],
    cwd: &Path,
    stdin_text: Option<&str>,
) -> Result<(String, String), String> {
    let mut cmd = Command::new(exe);
    cmd.args(args)
        .current_dir(cwd)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    if stdin_text.is_some() {
        cmd.stdin(Stdio::piped());
    } else {
        cmd.stdin(Stdio::null());
    }

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("failed to spawn '{exe}': {e}"))?;

    if let Some(input) = stdin_text {
        if let Some(mut stdin) = child.stdin.take() {
            let _ = stdin.write_all(input.as_bytes());
        }
    }

    let output = child
        .wait_with_output()
        .map_err(|e| format!("wait '{exe}' failed: {e}"))?;

    Ok((
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    ))
}

pub fn parse_shellcheck_json(stdout: &str) -> Vec<LintDiagnostic> {
    let Ok(val) = serde_json::from_str::<Value>(stdout) else {
        return Vec::new();
    };
    let comments = val
        .get("comments")
        .and_then(Value::as_array)
        .or_else(|| val.as_array());
    let Some(items) = comments else {
        return Vec::new();
    };
    items
        .iter()
        .filter_map(|item| {
            let line = item.get("line")?.as_u64()?.saturating_sub(1) as usize;
            let end_line = item
                .get("endLine")
                .and_then(Value::as_u64)
                .map(|v| v.saturating_sub(1) as usize)
                .unwrap_or(line);
            let col = item
                .get("column")
                .and_then(Value::as_u64)
                .unwrap_or(1)
                .saturating_sub(1) as usize;
            let end_col = item
                .get("endColumn")
                .and_then(Value::as_u64)
                .map(|v| v.saturating_sub(1) as usize)
                .unwrap_or(col);
            let level = item.get("level").and_then(Value::as_str).unwrap_or("warning");
            let code = item.get("code").and_then(Value::as_u64).map(|c| format!("SC{c}"));
            let message = item.get("message")?.as_str()?.to_string();
            Some(LintDiagnostic {
                lnum: line,
                end_lnum: end_line.max(line),
                col,
                end_col: end_col.max(col),
                severity: map_severity(level),
                source: "shellcheck".to_string(),
                code,
                message,
            })
        })
        .collect()
}

pub fn parse_hadolint_json(stdout: &str) -> Vec<LintDiagnostic> {
    let Ok(Value::Array(items)) = serde_json::from_str::<Value>(stdout) else {
        return Vec::new();
    };
    items
        .iter()
        .filter_map(|item| {
            let line = item.get("line")?.as_u64()?.saturating_sub(1) as usize;
            let col = item
                .get("column")
                .and_then(Value::as_u64)
                .unwrap_or(1)
                .saturating_sub(1) as usize;
            let level = item.get("level").and_then(Value::as_str).unwrap_or("warning");
            let code = item.get("code").and_then(Value::as_str).map(str::to_string);
            let message = item.get("message")?.as_str()?.to_string();
            Some(LintDiagnostic {
                lnum: line,
                end_lnum: line,
                col,
                end_col: col,
                severity: map_severity(level),
                source: "hadolint".to_string(),
                code,
                message,
            })
        })
        .collect()
}

pub fn parse_sqlfluff_json(stdout: &str) -> Vec<LintDiagnostic> {
    let Ok(Value::Array(files)) = serde_json::from_str::<Value>(stdout) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for file in files {
        let Some(violations) = file.get("violations").and_then(Value::as_array) else {
            continue;
        };
        for v in violations {
            let line = v
                .get("start_line_no")
                .or_else(|| v.get("line_no"))
                .and_then(Value::as_u64)
                .unwrap_or(1)
                .saturating_sub(1) as usize;
            let end_line = v
                .get("end_line_no")
                .and_then(Value::as_u64)
                .map(|n| n.saturating_sub(1) as usize)
                .unwrap_or(line);
            let col = v
                .get("start_line_pos")
                .or_else(|| v.get("line_pos"))
                .and_then(Value::as_u64)
                .unwrap_or(1)
                .saturating_sub(1) as usize;
            let end_col = v
                .get("end_line_pos")
                .and_then(Value::as_u64)
                .map(|n| n.saturating_sub(1) as usize)
                .unwrap_or(col);
            let code = v.get("code").and_then(Value::as_str).map(str::to_string);
            let Some(message) = v.get("description").and_then(Value::as_str) else {
                continue;
            };
            out.push(LintDiagnostic {
                lnum: line,
                end_lnum: end_line.max(line),
                col,
                end_col: end_col.max(col),
                severity: 2,
                source: "sqlfluff".to_string(),
                code,
                message: message.to_string(),
            });
        }
    }
    out
}

pub fn parse_golangci_lint_json(stdout: &str, target_file: &Path) -> Vec<LintDiagnostic> {
    let Ok(val) = serde_json::from_str::<Value>(stdout) else {
        return Vec::new();
    };
    let Some(issues) = val.get("Issues").and_then(Value::as_array) else {
        return Vec::new();
    };
    let target_name = target_file.file_name().and_then(|s| s.to_str());
    let mut out = Vec::new();
    for issue in issues {
        let Some(pos) = issue.get("Pos") else { continue };
        if let Some(fname) = pos.get("Filename").and_then(Value::as_str) {
            if let Some(tname) = target_name {
                if Path::new(fname).file_name().and_then(|s| s.to_str()) != Some(tname) {
                    continue;
                }
            }
        }
        let line = pos
            .get("Line")
            .and_then(Value::as_u64)
            .unwrap_or(1)
            .saturating_sub(1) as usize;
        let col = pos
            .get("Column")
            .and_then(Value::as_u64)
            .unwrap_or(1)
            .saturating_sub(1) as usize;
        let sev = issue
            .get("Severity")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or("warning");
        let linter = issue
            .get("FromLinter")
            .and_then(Value::as_str)
            .map(str::to_string);
        let Some(text) = issue.get("Text").and_then(Value::as_str) else {
            continue;
        };
        out.push(LintDiagnostic {
            lnum: line,
            end_lnum: line,
            col,
            end_col: col,
            severity: map_severity(sev),
            source: "golangci-lint".to_string(),
            code: linter,
            message: text.to_string(),
        });
    }
    out
}

pub fn parse_markdownlint_output(combined: &str) -> Vec<LintDiagnostic> {
    let mut out = Vec::new();
    for raw_line in combined.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        // Format: `path:line[:col] RULE/alias Message`
        let Some((head, rest)) = line.split_once(' ') else {
            continue;
        };
        let parts: Vec<&str> = head.rsplitn(3, ':').collect();
        let (lnum, col) = if parts.len() == 3 {
            if let (Ok(c), Ok(l)) = (parts[0].parse::<usize>(), parts[1].parse::<usize>()) {
                (l.saturating_sub(1), c.saturating_sub(1))
            } else if let Ok(l) = parts[0].parse::<usize>() {
                (l.saturating_sub(1), 0)
            } else {
                continue;
            }
        } else if parts.len() == 2 {
            if let Ok(l) = parts[0].parse::<usize>() {
                (l.saturating_sub(1), 0)
            } else {
                continue;
            }
        } else {
            continue;
        };

        let (code, message) = match rest.trim().split_once(' ') {
            Some((c, m)) => (Some(c.to_string()), m.trim().to_string()),
            None => (None, rest.trim().to_string()),
        };
        out.push(LintDiagnostic {
            lnum,
            end_lnum: lnum,
            col,
            end_col: col,
            severity: 2,
            source: "markdownlint-cli2".to_string(),
            code,
            message,
        });
    }
    out
}

/// Execute a configured linter off the Neovim main loop and parse its output natively in Rust.
pub fn run_lint(req: &LintRequest, cancel: &AtomicBool) -> Result<LintResult, String> {
    if cancel.load(Ordering::Relaxed) {
        return Ok(LintResult {
            linter: req.linter.clone(),
            diagnostics: Vec::new(),
            cancelled: true,
        });
    }

    let (stdout, stderr) = run_command(
        &req.executable,
        &req.extra_args,
        &req.cwd,
        req.content.as_deref(),
    )?;

    if cancel.load(Ordering::Relaxed) {
        return Ok(LintResult {
            linter: req.linter.clone(),
            diagnostics: Vec::new(),
            cancelled: true,
        });
    }

    let diagnostics = match req.linter.as_str() {
        "shellcheck" => parse_shellcheck_json(&stdout),
        "hadolint" => parse_hadolint_json(&stdout),
        "sqlfluff" => parse_sqlfluff_json(&stdout),
        "golangci-lint" => parse_golangci_lint_json(&stdout, &req.path),
        "markdownlint-cli2" => {
            let combined = format!("{stdout}\n{stderr}");
            parse_markdownlint_output(&combined)
        }
        _ => Vec::new(),
    };

    Ok(LintResult {
        linter: req.linter.clone(),
        diagnostics,
        cancelled: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_shellcheck_hadolint_sqlfluff_golangci_and_markdownlint() {
        let sc = r#"{"comments":[{"line":2,"endLine":2,"column":1,"endColumn":4,"level":"warning","code":2034,"message":"foo appears unused."}]}"#;
        let d_sc = parse_shellcheck_json(sc);
        assert_eq!(d_sc.len(), 1);
        assert_eq!(d_sc[0].lnum, 1);
        assert_eq!(d_sc[0].code.as_deref(), Some("SC2034"));

        let hd = r#"[{"line":1,"column":1,"level":"error","code":"DL3006","message":"Always tag image"}]"#;
        let d_hd = parse_hadolint_json(hd);
        assert_eq!(d_hd.len(), 1);
        assert_eq!(d_hd[0].severity, 1);

        let sq = r#"[{"filepath":"stdin","violations":[{"start_line_no":3,"start_line_pos":2,"code":"CP01","description":"Keywords must be uppercase"}]}]"#;
        let d_sq = parse_sqlfluff_json(sq);
        assert_eq!(d_sq.len(), 1);
        assert_eq!(d_sq[0].lnum, 2);

        let gl = r#"{"Issues":[{"FromLinter":"unused","Text":"func foo is unused","Severity":"warning","Pos":{"Filename":"pkg/a.go","Line":10,"Column":6}}]}"#;
        let d_gl = parse_golangci_lint_json(gl, Path::new("/repo/pkg/a.go"));
        assert_eq!(d_gl.len(), 1);
        assert_eq!(d_gl[0].lnum, 9);
        assert_eq!(d_gl[0].code.as_deref(), Some("unused"));

        let md = "README.md:5:1 MD013/line-length Line length\nREADME.md:12 MD022/blanks-around-headings Headings should be surrounded";
        let d_md = parse_markdownlint_output(md);
        assert_eq!(d_md.len(), 2);
        assert_eq!(d_md[0].lnum, 4);
        assert_eq!(d_md[1].lnum, 11);
    }
}
