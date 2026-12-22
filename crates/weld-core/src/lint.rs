use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::Value;

const LINT_TIMEOUT: Duration = Duration::from_secs(15);
const POLL_INTERVAL: Duration = Duration::from_millis(15);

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
    /// 0-based UTF-8 byte column
    pub col: usize,
    /// 0-based UTF-8 end byte column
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

/// Convert a 1-based Unicode scalar (char) column to a 0-based UTF-8 byte column using `lines`.
fn char_col_to_byte_col(lines: &[&str], lnum: usize, col_1based: usize) -> usize {
    let char_idx = col_1based.saturating_sub(1);
    let Some(line) = lines.get(lnum) else {
        return char_idx;
    };
    if line.is_ascii() {
        return char_idx.min(line.len());
    }
    line.char_indices()
        .nth(char_idx)
        .map(|(b, _)| b)
        .unwrap_or(line.len())
}

enum CommandOutcome {
    Finished {
        exit_code: Option<i32>,
        stdout: String,
        stderr: String,
    },
    Cancelled,
    TimedOut,
}

/// Spawn subprocess with concurrent stdin/stdout/stderr servicing, deadline timeout,
/// and cooperative kill/reap on `cancel`.
fn run_command_cancellable(
    exe: &str,
    args: &[String],
    cwd: &Path,
    stdin_text: Option<&str>,
    cancel: &AtomicBool,
    timeout: Duration,
) -> Result<CommandOutcome, String> {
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

    let stdin_handle = stdin_text.map(|input| {
        let owned = input.as_bytes().to_vec();
        let mut stdin = child.stdin.take();
        thread::spawn(move || {
            if let Some(ref mut pipe) = stdin {
                let _ = pipe.write_all(&owned);
            }
            drop(stdin);
        })
    });

    let mut stdout_pipe = child.stdout.take();
    let stdout_handle = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(ref mut p) = stdout_pipe {
            let _ = p.read_to_end(&mut buf);
        }
        buf
    });

    let mut stderr_pipe = child.stderr.take();
    let stderr_handle = thread::spawn(move || {
        let mut buf = Vec::new();
        if let Some(ref mut p) = stderr_pipe {
            let _ = p.read_to_end(&mut buf);
        }
        buf
    });

    let deadline = Instant::now() + timeout;
    let status = loop {
        if cancel.load(Ordering::Relaxed) {
            let _ = child.kill();
            let _ = child.wait();
            if let Some(h) = stdin_handle {
                let _ = h.join();
            }
            let _ = stdout_handle.join();
            let _ = stderr_handle.join();
            return Ok(CommandOutcome::Cancelled);
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            if let Some(h) = stdin_handle {
                let _ = h.join();
            }
            let _ = stdout_handle.join();
            let _ = stderr_handle.join();
            return Ok(CommandOutcome::TimedOut);
        }
        match child.try_wait() {
            Ok(Some(st)) => break st,
            Ok(None) => thread::sleep(POLL_INTERVAL),
            Err(e) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(format!("wait '{exe}' failed: {e}"));
            }
        }
    };

    if let Some(h) = stdin_handle {
        let _ = h.join();
    }
    let stdout_bytes = stdout_handle.join().unwrap_or_default();
    let stderr_bytes = stderr_handle.join().unwrap_or_default();

    Ok(CommandOutcome::Finished {
        exit_code: status.code(),
        stdout: String::from_utf8_lossy(&stdout_bytes).into_owned(),
        stderr: String::from_utf8_lossy(&stderr_bytes).into_owned(),
    })
}

fn parse_first_json(stdout: &str) -> Result<Value, String> {
    let trimmed = stdout.trim();
    if trimmed.is_empty() {
        return Err("empty JSON output".to_string());
    }
    if let Ok(v) = serde_json::from_str::<Value>(trimmed) {
        return Ok(v);
    }
    // Some linters (e.g. golangci-lint v2 without --show-stats=false) append trailing plain-text stats
    // after a valid root JSON object. Parse the first JSON document cleanly if present.
    let mut de = serde_json::Deserializer::from_str(trimmed).into_iter::<Value>();
    match de.next() {
        Some(Ok(v)) => Ok(v),
        Some(Err(e)) => Err(format!("invalid JSON output: {e}")),
        None => Err("empty JSON output".to_string()),
    }
}

pub fn parse_shellcheck_json(stdout: &str, source_lines: &[&str]) -> Result<Vec<LintDiagnostic>, String> {
    if stdout.trim().is_empty() {
        return Ok(Vec::new());
    }
    let val = parse_first_json(stdout)?;
    let comments = val
        .get("comments")
        .and_then(Value::as_array)
        .or_else(|| val.as_array())
        .ok_or_else(|| "shellcheck JSON missing comments array".to_string())?;

    Ok(comments
        .iter()
        .filter_map(|item| {
            let line = item.get("line")?.as_u64()?.saturating_sub(1) as usize;
            let end_line = item
                .get("endLine")
                .and_then(Value::as_u64)
                .map(|v| v.saturating_sub(1) as usize)
                .unwrap_or(line);
            let raw_col = item.get("column").and_then(Value::as_u64).unwrap_or(1) as usize;
            let raw_end_col = item
                .get("endColumn")
                .and_then(Value::as_u64)
                .map(|v| v as usize)
                .unwrap_or(raw_col);
            let col = char_col_to_byte_col(source_lines, line, raw_col);
            let end_col = char_col_to_byte_col(source_lines, end_line.max(line), raw_end_col);
            let level = item.get("level").and_then(Value::as_str).unwrap_or("warning");
            let code = item.get("code").and_then(Value::as_u64).map(|c| format!("SC{c}"));
            let message = item.get("message")?.as_str()?.to_string();
            Some(LintDiagnostic {
                lnum: line,
                end_lnum: end_line.max(line),
                col,
                end_col: if end_line == line { end_col.max(col) } else { end_col },
                severity: map_severity(level),
                source: "shellcheck".to_string(),
                code,
                message,
            })
        })
        .collect())
}

pub fn parse_hadolint_json(stdout: &str, source_lines: &[&str]) -> Result<Vec<LintDiagnostic>, String> {
    if stdout.trim().is_empty() {
        return Ok(Vec::new());
    }
    let val = parse_first_json(stdout)?;
    let items = val
        .as_array()
        .ok_or_else(|| "hadolint JSON is not an array".to_string())?;
    Ok(items
        .iter()
        .filter_map(|item| {
            let line = item.get("line")?.as_u64()?.saturating_sub(1) as usize;
            let raw_col = item.get("column").and_then(Value::as_u64).unwrap_or(1) as usize;
            let col = char_col_to_byte_col(source_lines, line, raw_col);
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
        .collect())
}

pub fn parse_sqlfluff_json(stdout: &str, source_lines: &[&str]) -> Result<Vec<LintDiagnostic>, String> {
    if stdout.trim().is_empty() {
        return Ok(Vec::new());
    }
    let val = parse_first_json(stdout)?;
    let files = val
        .as_array()
        .ok_or_else(|| "sqlfluff JSON is not an array".to_string())?;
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
            let raw_col = v
                .get("start_line_pos")
                .or_else(|| v.get("line_pos"))
                .and_then(Value::as_u64)
                .unwrap_or(1) as usize;
            let raw_end_col = v
                .get("end_line_pos")
                .and_then(Value::as_u64)
                .map(|n| n as usize)
                .unwrap_or(raw_col);
            let col = char_col_to_byte_col(source_lines, line, raw_col);
            let end_col = char_col_to_byte_col(source_lines, end_line.max(line), raw_end_col);
            let code = v.get("code").and_then(Value::as_str).map(str::to_string);
            let Some(message) = v.get("description").and_then(Value::as_str) else {
                continue;
            };
            let sev = if v.get("warning").and_then(Value::as_bool) == Some(false) {
                1
            } else {
                2
            };
            out.push(LintDiagnostic {
                lnum: line,
                end_lnum: end_line.max(line),
                col,
                end_col: if end_line == line { end_col.max(col) } else { end_col },
                severity: sev,
                source: "sqlfluff".to_string(),
                code,
                message: message.to_string(),
            });
        }
    }
    Ok(out)
}

pub fn parse_golangci_lint_json(stdout: &str, target_file: &Path) -> Result<Vec<LintDiagnostic>, String> {
    if stdout.trim().is_empty() {
        return Ok(Vec::new());
    }
    let val = parse_first_json(stdout)?;
    let issues = match val.get("Issues") {
        Some(Value::Array(arr)) => arr,
        Some(Value::Null) | None => return Ok(Vec::new()),
        _ => return Err("golangci-lint JSON Issues field is invalid".to_string()),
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
    Ok(out)
}

/// Parse `markdownlint-cli2` output supporting filenames with spaces and optional severity tokens:
///   `path with space.md:1:1 error MD018/no-missing-space-atx No space after hash`
///   `README.md:12 MD022/blanks-around-headings Headings should be surrounded`
pub fn parse_markdownlint_output(combined: &str, source_lines: &[&str]) -> Vec<LintDiagnostic> {
    let mut out = Vec::new();
    for raw_line in combined.lines() {
        let line = raw_line.trim();
        if line.is_empty() {
            continue;
        }
        // Locate ` MD<digits>` token cleanly regardless of spaces in the filename!
        let Some(md_pos) = find_md_rule_pos(line) else {
            continue;
        };
        let before_rule = line[..md_pos].trim_end();
        let after_rule = &line[md_pos..];

        // Optional severity token right before rule (`error` or `warning`)
        let (loc_part, severity) = if let Some(stripped) = before_rule.strip_suffix(" error") {
            (stripped, 1u8)
        } else if let Some(stripped) = before_rule.strip_suffix(" warning") {
            (stripped, 2u8)
        } else {
            (before_rule, 2u8)
        };

        // Parse trailing `:line` or `:line:col` from `loc_part`
        let parts: Vec<&str> = loc_part.rsplitn(3, ':').collect();
        let (lnum, raw_col) = if parts.len() == 3 {
            if let (Ok(c), Ok(l)) = (parts[0].parse::<usize>(), parts[1].parse::<usize>()) {
                (l.saturating_sub(1), c)
            } else if let Ok(l) = parts[0].parse::<usize>() {
                (l.saturating_sub(1), 1)
            } else {
                continue;
            }
        } else if parts.len() == 2 {
            if let Ok(l) = parts[0].parse::<usize>() {
                (l.saturating_sub(1), 1)
            } else {
                continue;
            }
        } else {
            continue;
        };

        let col = char_col_to_byte_col(source_lines, lnum, raw_col);
        let (code, message) = match after_rule.split_once(' ') {
            Some((c, m)) => (Some(c.to_string()), m.trim().to_string()),
            None => (Some(after_rule.to_string()), after_rule.to_string()),
        };

        out.push(LintDiagnostic {
            lnum,
            end_lnum: lnum,
            col,
            end_col: col,
            severity,
            source: "markdownlint-cli2".to_string(),
            code,
            message,
        });
    }
    out
}

fn find_md_rule_pos(line: &str) -> Option<usize> {
    let bytes = line.as_bytes();
    let mut i = 0;
    while i + 4 < bytes.len() {
        if bytes[i] == b' '
            && bytes[i + 1] == b'M'
            && bytes[i + 2] == b'D'
            && bytes[i + 3].is_ascii_digit()
        {
            return Some(i + 1);
        }
        i += 1;
    }
    None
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

    let outcome = run_command_cancellable(
        &req.executable,
        &req.extra_args,
        &req.cwd,
        req.content.as_deref(),
        cancel,
        LINT_TIMEOUT,
    )?;

    let (exit_code, stdout, stderr) = match outcome {
        CommandOutcome::Cancelled => {
            return Ok(LintResult {
                linter: req.linter.clone(),
                diagnostics: Vec::new(),
                cancelled: true,
            });
        }
        CommandOutcome::TimedOut => {
            return Err(format!("{} timed out after {}s", req.linter, LINT_TIMEOUT.as_secs()));
        }
        CommandOutcome::Finished {
            exit_code,
            stdout,
            stderr,
        } => (exit_code, stdout, stderr),
    };

    // Prepare source lines for accurate UTF-8 char-column -> byte-column mapping.
    let disk_text;
    let source_text: &str = if let Some(ref c) = req.content {
        c.as_str()
    } else {
        disk_text = fs::read_to_string(&req.path).unwrap_or_default();
        disk_text.as_str()
    };
    let source_lines: Vec<&str> = source_text.lines().collect();

    // Non-diagnostic fatal execution failures (e.g. bad flags, missing config, crash)
    let code = exit_code.unwrap_or(1);
    let max_ok_code = match req.linter.as_str() {
        "shellcheck" | "hadolint" | "sqlfluff" | "markdownlint-cli2" => 1,
        "golangci-lint" => 1,
        _ => 1,
    };

    let diagnostics = match req.linter.as_str() {
        "shellcheck" => {
            if code > max_ok_code && stdout.trim().is_empty() {
                return Err(format!("shellcheck failed (exit {code}): {}", stderr.trim()));
            }
            parse_shellcheck_json(&stdout, &source_lines)?
        }
        "hadolint" => {
            if code > max_ok_code && stdout.trim().is_empty() {
                return Err(format!("hadolint failed (exit {code}): {}", stderr.trim()));
            }
            parse_hadolint_json(&stdout, &source_lines)?
        }
        "sqlfluff" => {
            if code > max_ok_code && stdout.trim().is_empty() {
                return Err(format!("sqlfluff failed (exit {code}): {}", stderr.trim()));
            }
            parse_sqlfluff_json(&stdout, &source_lines)?
        }
        "golangci-lint" => {
            if code > max_ok_code && stdout.trim().is_empty() {
                return Err(format!("golangci-lint failed (exit {code}): {}", stderr.trim()));
            }
            parse_golangci_lint_json(&stdout, &req.path)?
        }
        "markdownlint-cli2" => {
            let combined = format!("{stdout}\n{stderr}");
            let parsed = parse_markdownlint_output(&combined, &source_lines);
            if code > max_ok_code && parsed.is_empty() {
                return Err(format!("markdownlint-cli2 failed (exit {code}): {}", stderr.trim()));
            }
            parsed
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
    fn parses_shellcheck_utf8_columns_hadolint_sqlfluff_golangci_v2_and_markdownlint_spaces() {
        let sh_lines = vec!["echo éé $foo"];
        // In "echo éé $foo", '$' is char index 9 (1-based col 9) -> byte offset 10 ("echo "=5, "é"=2, "é"=2, " "=1 => 10)
        let sc = r#"{"comments":[{"line":1,"endLine":1,"column":9,"endColumn":13,"level":"info","code":2086,"message":"Double quote"}]}"#;
        let d_sc = parse_shellcheck_json(sc, &sh_lines).unwrap();
        assert_eq!(d_sc.len(), 1);
        assert_eq!(d_sc[0].col, 10);
        assert_eq!(d_sc[0].code.as_deref(), Some("SC2086"));

        let hd = r#"[{"line":1,"column":1,"level":"error","code":"DL3006","message":"Always tag image"}]"#;
        let d_hd = parse_hadolint_json(hd, &["FROM ubuntu"]).unwrap();
        assert_eq!(d_hd.len(), 1);
        assert_eq!(d_hd[0].severity, 1);

        let sq = r#"[{"filepath":"stdin","violations":[{"start_line_no":1,"start_line_pos":1,"code":"CP01","description":"Keywords must be uppercase"}]}]"#;
        let d_sq = parse_sqlfluff_json(sq, &["select 1"]).unwrap();
        assert_eq!(d_sq.len(), 1);

        // golangci-lint v2 with trailing stats text still parses cleanly!
        let gl = "{\"Issues\":[{\"FromLinter\":\"unused\",\"Text\":\"func foo is unused\",\"Severity\":\"warning\",\"Pos\":{\"Filename\":\"pkg/a.go\",\"Line\":10,\"Column\":6}}]}\n1 issues:\n* unused: 1\n";
        let d_gl = parse_golangci_lint_json(gl, Path::new("/repo/pkg/a.go")).unwrap();
        assert_eq!(d_gl.len(), 1);
        assert_eq!(d_gl[0].lnum, 9);
        assert_eq!(d_gl[0].code.as_deref(), Some("unused"));

        // markdownlint-cli2 with spaces in filename + explicit `error` severity
        let md = "with space.md:1:1 error MD018/no-missing-space-atx No space after hash\nREADME.md:12 MD022/blanks-around-headings Headings should be surrounded";
        let d_md = parse_markdownlint_output(md, &["#Title"]);
        assert_eq!(d_md.len(), 2);
        assert_eq!(d_md[0].lnum, 0);
        assert_eq!(d_md[0].severity, 1);
        assert_eq!(d_md[0].code.as_deref(), Some("MD018/no-missing-space-atx"));
        assert_eq!(d_md[1].lnum, 11);
        assert_eq!(d_md[1].severity, 2);
    }

    #[test]
    fn cancelling_running_subprocess_releases_worker_promptly() {
        let cancel = std::sync::Arc::new(AtomicBool::new(false));
        let cancel_bg = std::sync::Arc::clone(&cancel);
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(50));
            cancel_bg.store(true, Ordering::Relaxed);
        });
        let start = Instant::now();
        let req = LintRequest {
            linter: "shellcheck".to_string(),
            executable: "sleep".to_string(),
            path: PathBuf::from("/tmp/x.sh"),
            cwd: PathBuf::from("/tmp"),
            content: None,
            extra_args: vec!["5".to_string()],
        };
        let res = run_lint(&req, &cancel).unwrap();
        assert!(res.cancelled);
        assert!(start.elapsed() < Duration::from_millis(500));
    }
}
