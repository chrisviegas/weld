use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use serde_json::Value;

// The first golangci-lint run on a large module takes minutes.
const LINT_TIMEOUT: Duration = Duration::from_secs(300);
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
        "error" => 1,
        "info" | "refactor" => 3,
        "style" | "convention" => 4,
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

pub fn parse_hadolint_json(stdout: &str) -> Result<Vec<LintDiagnostic>, String> {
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
            // nvim-lint reports hadolint's 1-based column as is
            let col = item.get("column").and_then(Value::as_u64).unwrap_or(0) as usize;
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
    // sqlfluff prints configuration errors as plain text: show them on the first line
    let Ok(Value::Array(files)) = parse_first_json(stdout) else {
        return Ok(vec![LintDiagnostic {
            lnum: 0,
            end_lnum: 0,
            col: 0,
            end_col: 0,
            severity: 2,
            source: "sqlfluff".to_string(),
            code: Some("jsonparsingerror".to_string()),
            message: stdout.trim().to_string(),
        }]);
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
            let sev = if code.as_deref() == Some("PRS") { 1 } else { 2 };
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

pub fn parse_golangci_lint_json(stdout: &str, target_file: &Path, cwd: &Path) -> Result<Vec<LintDiagnostic>, String> {
    if stdout.trim().is_empty() {
        return Ok(Vec::new());
    }
    let val = parse_first_json(stdout)?;
    let issues = match val.get("Issues") {
        Some(Value::Array(arr)) => arr,
        Some(Value::Null) | None => return Ok(Vec::new()),
        _ => return Err("golangci-lint JSON Issues field is invalid".to_string()),
    };
    let mut out = Vec::new();
    for issue in issues {
        let Some(pos) = issue.get("Pos") else { continue };
        // `--path-mode=abs`, or relative to the working directory before v2.1
        let file = pos.get("Filename").and_then(Value::as_str).unwrap_or_default();
        if cwd.join(file) != target_file {
            continue;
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
        let source = issue
            .get("FromLinter")
            .and_then(Value::as_str)
            .unwrap_or("golangci-lint");
        let Some(text) = issue.get("Text").and_then(Value::as_str) else {
            continue;
        };
        out.push(LintDiagnostic {
            lnum: line,
            end_lnum: line,
            col,
            end_col: col,
            severity: map_severity(sev),
            source: source.to_string(),
            code: None,
            message: text.to_string(),
        });
    }
    Ok(out)
}

/// Parse `markdownlint-cli2 -` findings: `stdin:1:3 error MD018/no-missing-space-atx No space…`
pub fn parse_markdownlint_output(stderr: &str, source_lines: &[&str]) -> Vec<LintDiagnostic> {
    stderr
        .lines()
        .filter_map(|line| {
            let (position, message) = line.strip_prefix("stdin:")?.split_once(' ')?;
            let (lnum, col) = position.split_once(':').unwrap_or((position, "1"));
            let lnum = lnum.parse::<usize>().ok()?.saturating_sub(1);
            let col = char_col_to_byte_col(source_lines, lnum, col.parse().ok()?);
            Some(LintDiagnostic {
                lnum,
                end_lnum: lnum,
                col,
                end_col: col,
                severity: 2,
                source: "markdownlint".to_string(),
                code: None,
                message: message.trim().to_string(),
            })
        })
        .collect()
}

/// Parse `fish --no-execute`: `file (line 3): message`, then the source line and a `^` pointer.
pub fn parse_fish_output(stderr: &str) -> Vec<LintDiagnostic> {
    let mut out: Vec<LintDiagnostic> = Vec::new();
    for line in stderr.lines() {
        let located = line.split_once(" (line ").and_then(|(_, rest)| {
            let (lnum, message) = rest.split_once("): ")?;
            Some((lnum.parse::<usize>().ok()?.saturating_sub(1), message))
        });
        if let Some((lnum, message)) = located {
            out.push(LintDiagnostic {
                lnum,
                end_lnum: lnum,
                col: 0,
                end_col: 0,
                severity: 1,
                source: "fish".to_string(),
                code: None,
                message: message.trim().to_string(),
            });
        } else if let (Some(last), Some(indent)) = (out.last_mut(), line.strip_suffix('^')) {
            if indent.trim().is_empty() {
                last.col = indent.len();
                last.end_col = last.col;
            }
        }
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

    let source_lines: Vec<&str> = req.content.as_deref().unwrap_or("").lines().collect();
    let code = exit_code.unwrap_or(1);
    // golangci-lint runs with --issues-exit-code=0; the others exit 1 when they find something.
    let failed = if req.linter == "golangci-lint" { code != 0 } else { code > 1 };

    let diagnostics = match req.linter.as_str() {
        "shellcheck" => parse_shellcheck_json(&stdout, &source_lines)?,
        "hadolint" => parse_hadolint_json(&stdout)?,
        "sqlfluff" => parse_sqlfluff_json(&stdout, &source_lines)?,
        "golangci-lint" => parse_golangci_lint_json(&stdout, &req.path, &req.cwd)?,
        "markdownlint-cli2" => parse_markdownlint_output(&stderr, &source_lines),
        "fish" => parse_fish_output(&stderr),
        other => return Err(format!("unknown linter '{other}'")),
    };
    if failed && diagnostics.is_empty() {
        return Err(format!("{} exited with code {code}: {}", req.linter, stderr.trim()));
    }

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
    fn parses_the_output_of_every_linter() {
        let sh_lines = vec!["echo éé $foo"];
        // In "echo éé $foo", '$' is char index 9 (1-based col 9) -> byte offset 10 ("echo "=5, "é"=2, "é"=2, " "=1 => 10)
        let sc = r#"{"comments":[{"line":1,"endLine":1,"column":9,"endColumn":13,"level":"info","code":2086,"message":"Double quote"}]}"#;
        let d_sc = parse_shellcheck_json(sc, &sh_lines).unwrap();
        assert_eq!(d_sc.len(), 1);
        assert_eq!(d_sc[0].col, 10);
        assert_eq!(d_sc[0].code.as_deref(), Some("SC2086"));

        let hd = r#"[{"line":1,"column":1,"level":"error","code":"DL3006","message":"Always tag image"}]"#;
        let d_hd = parse_hadolint_json(hd).unwrap();
        assert_eq!(d_hd.len(), 1);
        assert_eq!(d_hd[0].severity, 1);
        assert_eq!(d_hd[0].col, 1);

        let sq = r#"[{"filepath":"stdin","violations":[{"start_line_no":1,"start_line_pos":1,"code":"CP01","description":"Keywords must be uppercase"}]}]"#;
        let d_sq = parse_sqlfluff_json(sq, &["select 1"]).unwrap();
        assert_eq!(d_sq.len(), 1);
        assert_eq!(d_sq[0].severity, 2);
        let d_sq = parse_sqlfluff_json("User Error: no dialect", &["select 1"]).unwrap();
        assert_eq!(d_sq[0].code.as_deref(), Some("jsonparsingerror"));

        // golangci-lint v2 with trailing stats text still parses cleanly!
        let gl = "{\"Issues\":[{\"FromLinter\":\"unused\",\"Text\":\"func foo is unused\",\"Severity\":\"warning\",\"Pos\":{\"Filename\":\"pkg/a.go\",\"Line\":10,\"Column\":6}}]}\n1 issues:\n* unused: 1\n";
        let d_gl = parse_golangci_lint_json(gl, Path::new("/repo/pkg/a.go"), Path::new("/repo")).unwrap();
        assert_eq!(d_gl.len(), 1);
        assert_eq!(d_gl[0].lnum, 9);
        assert_eq!(d_gl[0].source, "unused");
        // same file name in another package
        let other = parse_golangci_lint_json(gl, Path::new("/repo/cmd/a.go"), Path::new("/repo")).unwrap();
        assert!(other.is_empty());

        let md = "markdownlint-cli2 v0.18\nstdin:1:2 error MD018/no-missing-space-atx No space after hash\nstdin:12 error MD022/blanks Headings";
        let d_md = parse_markdownlint_output(md, &["#Title"]);
        assert_eq!(d_md.len(), 2);
        assert_eq!((d_md[0].lnum, d_md[0].col, d_md[0].severity), (0, 1, 2));
        assert_eq!(d_md[0].message, "error MD018/no-missing-space-atx No space after hash");
        assert_eq!(d_md[1].lnum, 11);

        let fish = "/tmp/a b.fish (line 2): Missing end to balance this if statement\nif true\n  ^\nwarning: Error while reading file\n";
        let d_fish = parse_fish_output(fish);
        assert_eq!(d_fish.len(), 1);
        assert_eq!((d_fish[0].lnum, d_fish[0].col, d_fish[0].severity), (1, 2, 1));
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
