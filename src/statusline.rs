//! The opt-in statusLine cost-HUD: a consent-gated Settings toggle that chains
//! rune's estimated-cost segment onto the user's *existing* `statusLine`
//! command (never clobbers it — the original is preserved verbatim in a
//! sidecar and restored byte-exactly on uninstall).
//!
//! Shape: `settings.json.statusLine.command` → a generated wrapper script that
//! pipes claude's status JSON to the original command first, then to
//! `rune statusline` (a CLI mode that walks `transcript_path` with the same
//! message.id-deduped pricing the dashboard uses) and prints both.

use std::path::PathBuf;

use gtk4::glib;
use serde_json::{json, Value};

use crate::hooks;

pub fn wrapper_path() -> PathBuf {
    glib::home_dir().join(".claude/rune-statusline.sh")
}

/// Sidecar holding the pre-install `statusLine` value VERBATIM (JSON `null`
/// when there was none) — the uninstall contract is byte-exact restore.
pub fn sidecar_path() -> PathBuf {
    glib::home_dir().join(".claude/rune-statusline-original.json")
}

pub fn is_installed() -> bool {
    match std::fs::read_to_string(hooks::settings_path()) {
        Ok(text) => match serde_json::from_str::<Value>(&text) {
            Ok(root) => statusline_is_rune(&root, &wrapper_path().to_string_lossy()),
            Err(_) => false,
        },
        Err(_) => false,
    }
}

/// Install the cost-HUD (with consent): back up `settings.json` (timestamped),
/// stash the current `statusLine` value in the sidecar, lay down the wrapper
/// script chaining it, and point `statusLine` at the wrapper — all through the
/// hardened atomic write path. Idempotent: already-ours → no-op. Refuses to
/// touch an unparseable file.
pub fn install() -> Result<(), String> {
    let path = hooks::settings_path();
    let existing = std::fs::read_to_string(&path).unwrap_or_default();
    let mut root: Value = if existing.trim().is_empty() {
        json!({})
    } else {
        serde_json::from_str(&existing)
            .map_err(|e| format!("{} is not valid JSON ({e}); not modifying it", path.display()))?
    };
    if !root.is_object() {
        return Err(format!("{} is not a JSON object; not modifying it", path.display()));
    }
    let wrapper = wrapper_path();
    let marker = wrapper.to_string_lossy();
    if statusline_is_rune(&root, &marker) {
        return Ok(()); // already installed — never re-take (the sidecar holds the true original)
    }

    // Timestamped backup of the whole file first (the same net the hooks
    // installer leaves).
    if !existing.is_empty() {
        let backup = path.with_extension(format!("json.rune-bak.{}", hooks::now_ms()));
        hooks::write_atomic(&backup, existing.as_bytes())
            .map_err(|e| format!("back up settings.json: {e}"))?;
        hooks::harden_and_prune_backup(&backup);
    }

    let original = take_statusline(&mut root, &marker);
    hooks::write_atomic(
        &sidecar_path(),
        serde_json::to_string_pretty(&original)
            .map_err(|e| format!("serialize original statusLine: {e}"))?
            .as_bytes(),
    )
    .map_err(|e| format!("write sidecar: {e}"))?;

    // The wrapper chains the original only when it was a plain command; any
    // other shape is still preserved verbatim in the sidecar for uninstall.
    let original_cmd = original
        .get("type")
        .and_then(|t| t.as_str())
        .filter(|t| *t == "command")
        .and_then(|_| original.get("command"))
        .and_then(|c| c.as_str());
    let rune_bin = std::env::current_exe()
        .map_err(|e| format!("resolve rune binary path: {e}"))?
        .to_string_lossy()
        .into_owned();
    hooks::write_atomic(&wrapper, wrapper_script(original_cmd, &rune_bin).as_bytes())
        .map_err(|e| format!("write wrapper script: {e}"))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&wrapper, std::fs::Permissions::from_mode(0o700))
            .map_err(|e| format!("chmod wrapper: {e}"))?;
    }

    hooks::write_settings(&path, &root)
}

/// Remove the cost-HUD: restore the sidecar's original `statusLine` verbatim
/// (or drop the key if there was none), then clean up the wrapper + sidecar.
pub fn uninstall() -> Result<(), String> {
    let path = hooks::settings_path();
    if let Ok(text) = std::fs::read_to_string(&path) {
        if !text.trim().is_empty() {
            let mut root: Value = serde_json::from_str(&text).map_err(|e| {
                format!("{} is not valid JSON ({e}); not modifying it", path.display())
            })?;
            if statusline_is_rune(&root, &wrapper_path().to_string_lossy()) {
                let original = std::fs::read_to_string(sidecar_path())
                    .ok()
                    .and_then(|s| serde_json::from_str(&s).ok())
                    .unwrap_or(Value::Null);
                restore_statusline(&mut root, original);
                hooks::write_settings(&path, &root)?;
            }
        }
    }
    let _ = std::fs::remove_file(wrapper_path());
    let _ = std::fs::remove_file(sidecar_path());
    Ok(())
}

/// Generate the wrapper script. `original` is the user's pre-install
/// `statusLine.command` (None = they had no statusLine — the wrapper prints
/// only rune's segment). `rune_bin` is the absolute path of the installed rune
/// binary at install time. The script reads stdin ONCE and feeds the same
/// JSON to both commands. The original command is embedded VERBATIM (it was a
/// shell command string already — re-quoting it would change its meaning);
/// only the rune path, which we control, is quoted.
pub fn wrapper_script(original: Option<&str>, rune_bin: &str) -> String {
    let rune = shell_quote(rune_bin);
    let mut s = String::from(
        "#!/bin/bash\n\
         # Generated by rune (statusLine cost-HUD). The Settings toggle removes\n\
         # this and restores the previous statusLine exactly.\n\
         json=$(cat)\n",
    );
    match original {
        Some(cmd) => {
            s.push_str(&format!(
                "base=$(printf '%s' \"$json\" | {cmd})\n\
                 extra=$(printf '%s' \"$json\" | {rune} statusline)\n\
                 if [ -n \"$base\" ] && [ -n \"$extra\" ]; then\n\
                 \x20 printf '%s %s' \"$base\" \"$extra\"\n\
                 else\n\
                 \x20 printf '%s%s' \"$base\" \"$extra\"\n\
                 fi\n"
            ));
        }
        None => {
            s.push_str(&format!("printf '%s' \"$(printf '%s' \"$json\" | {rune} statusline)\"\n"));
        }
    }
    s
}

/// Single-quote a path for a shell command string, escaping embedded quotes —
/// same rule as the hooks installer's `shell_quote`.
fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// Replace `root.statusLine` with rune's wrapper entry, returning the exact
/// original value (`Value::Null` if the key was absent) for the sidecar.
pub fn take_statusline(root: &mut Value, wrapper_cmd: &str) -> Value {
    let original = root
        .as_object_mut()
        .and_then(|o| o.remove("statusLine"))
        .unwrap_or(Value::Null);
    if let Some(o) = root.as_object_mut() {
        o.insert(
            "statusLine".into(),
            json!({"type": "command", "command": shell_quote(wrapper_cmd)}),
        );
    }
    original
}

/// Restore the pre-install `statusLine`: put back the sidecar value verbatim,
/// or remove the key entirely when the sidecar recorded "absent" (Null).
pub fn restore_statusline(root: &mut Value, original: Value) {
    let Some(o) = root.as_object_mut() else { return };
    if original.is_null() {
        o.remove("statusLine");
    } else {
        o.insert("statusLine".into(), original);
    }
}

/// Is the current `statusLine` rune's wrapper? Identity is the FULL wrapper
/// path (`marker`) appearing in the command — same rule as the hooks installer.
pub fn statusline_is_rune(root: &Value, marker: &str) -> bool {
    root.get("statusLine")
        .and_then(|s| s.get("command"))
        .and_then(|c| c.as_str())
        .is_some_and(|c| c.contains(marker))
}

/// The cost segment for one status render: parse claude's status JSON, walk
/// the transcript it names, and format rune's estimated session cost. `None`
/// (print nothing, degrade silently) on any malformed/missing input, and for a
/// zero-cost transcript (an empty chip would be noise).
pub fn segment_from_status_json(payload: &str) -> Option<String> {
    let v: Value = serde_json::from_str(payload).ok()?;
    let path = v.get("transcript_path")?.as_str()?;
    if !std::path::Path::new(path).is_file() {
        return None;
    }
    let cost = crate::sessions::transcript_cost_usd(std::path::Path::new(path));
    if cost <= 0.0 {
        return None;
    }
    Some(format!("· ~{}", crate::cost::format_usd(cost)))
}

#[cfg(test)]
mod tests {
    use super::*;

    const WRAPPER: &str = "/home/u/.claude/rune-statusline.sh";
    const RUNE: &str = "/home/u/.local/bin/rune";

    /// A realistic settings.json: an existing node statusLine plus unrelated
    /// keys that must survive untouched.
    fn sample_settings() -> Value {
        json!({
            "env": {"NODE_PATH": "/x"},
            "statusLine": {"type": "command", "command": "node \"/home/u/.claude/statusline.js\""},
            "theme": "dark"
        })
    }

    #[test]
    fn wrapper_chains_original_then_rune_segment() {
        let s = wrapper_script(Some("node \"/home/u/.claude/statusline.js\""), RUNE);
        // Reads stdin exactly once into a variable, feeds BOTH commands from it.
        assert!(s.contains("json=$(cat)"));
        // The original command runs verbatim — quoting preserved.
        assert!(s.contains("node \"/home/u/.claude/statusline.js\""));
        // rune's segment comes from the installed binary's statusline mode.
        assert!(s.contains("'/home/u/.local/bin/rune' statusline"));
        // Original first, rune appended after (cost is a suffix, not a prefix).
        let base = s.find("statusline.js").unwrap();
        let extra = s.find("statusline").unwrap();
        assert!(base < extra);
    }

    #[test]
    fn wrapper_without_an_original_prints_only_the_segment() {
        let s = wrapper_script(None, RUNE);
        assert!(s.contains("'/home/u/.local/bin/rune' statusline"));
        assert!(!s.contains("base=$("), "no base command should be invoked");
    }

    #[test]
    fn take_statusline_swaps_in_the_wrapper_and_returns_the_original() {
        let mut root = sample_settings();
        let original = take_statusline(&mut root, WRAPPER);
        assert_eq!(
            original,
            json!({"type": "command", "command": "node \"/home/u/.claude/statusline.js\""})
        );
        assert_eq!(
            root["statusLine"],
            json!({"type": "command", "command": format!("'{WRAPPER}'")})
        );
        // Unrelated keys untouched.
        assert_eq!(root["env"]["NODE_PATH"], "/x");
        assert_eq!(root["theme"], "dark");
    }

    #[test]
    fn take_statusline_with_no_existing_key_records_null() {
        let mut root = json!({"theme": "dark"});
        let original = take_statusline(&mut root, WRAPPER);
        assert_eq!(original, Value::Null);
        assert!(root["statusLine"]["command"].as_str().unwrap().contains(WRAPPER));
    }

    #[test]
    fn restore_puts_the_original_back_byte_for_byte() {
        let mut root = sample_settings();
        let original = take_statusline(&mut root, WRAPPER);
        restore_statusline(&mut root, original);
        assert_eq!(root, sample_settings());
    }

    #[test]
    fn restore_of_null_removes_the_key_entirely() {
        let mut root = json!({"theme": "dark"});
        let original = take_statusline(&mut root, WRAPPER);
        restore_statusline(&mut root, original);
        assert_eq!(root, json!({"theme": "dark"}), "no statusLine key must remain");
    }

    #[test]
    fn is_rune_detects_only_the_full_wrapper_path() {
        let mut root = sample_settings();
        assert!(!statusline_is_rune(&root, WRAPPER));
        take_statusline(&mut root, WRAPPER);
        assert!(statusline_is_rune(&root, WRAPPER));
        // A user's own script that merely *mentions* a rune-statusline.sh
        // elsewhere is not ours.
        let other = json!({"statusLine": {"type": "command", "command": "sh /tmp/rune-statusline.sh"}});
        assert!(!statusline_is_rune(&other, WRAPPER));
    }

    #[test]
    fn segment_degrades_silently_on_bad_payloads() {
        assert_eq!(segment_from_status_json("not json"), None);
        assert_eq!(segment_from_status_json("{}"), None);
        // A transcript path that doesn't exist → nothing, never a panic.
        assert_eq!(
            segment_from_status_json(r#"{"transcript_path": "/nonexistent/x.jsonl"}"#),
            None
        );
    }

    #[test]
    fn segment_formats_the_transcript_cost() {
        // A minimal real transcript: two lines sharing one message.id (the
        // duplicate must be deduped, not double-priced) on a known model.
        let dir = std::env::temp_dir().join(format!("rune-sl-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("t.jsonl");
        let line = r#"{"type":"assistant","message":{"id":"msg_1","model":"claude-sonnet-4-20250514","usage":{"input_tokens":1000000,"output_tokens":0}}}"#;
        std::fs::write(&path, format!("{line}\n{line}\n")).unwrap();
        let payload = format!(r#"{{"transcript_path": {}}}"#, serde_json::to_string(path.to_str().unwrap()).unwrap());
        let seg = segment_from_status_json(&payload).expect("segment for a real transcript");
        // 1M input tokens on sonnet = $3.00, deduped (not $6.00); the segment is
        // a suffix chip: "· ~$3.00".
        assert!(seg.contains("$3.00"), "got: {seg}");
        assert!(seg.starts_with("· ~"), "got: {seg}");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
