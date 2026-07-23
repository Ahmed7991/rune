//! Smart paste + drag-and-drop: get images and files INTO a claude session.
//!
//! Claude Code attaches a file when its path appears in the prompt input (this
//! is what drag-and-drop in a stock terminal does), and its parser strips one
//! outer pair of quotes from a pasted token (verified against the installed
//! cli.js: `startsWith("'") && endsWith("'") → slice(1, -1)`). So everything
//! here reduces to: turn clipboard/drop content into *quoted absolute paths*
//! and feed them to the PTY. Images have no path yet — they're written under
//! `~/.cache/rune/pastes/` first (owner-only 0600, opened `create_new`/O_EXCL —
//! an existing or raced paste is never overwritten, a planted symlink refused),
//! then their path is fed. Feeding uses VTE's `paste_text`, which wraps the
//! text in bracketed-paste guards, so claude's TUI treats it as a paste — a
//! hostile filename can't inject an Enter keypress or a TUI keybinding.

use gtk4::prelude::*;
use gtk4::{gdk, glib};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};
use vte4::{Terminal, TerminalExt};

/// Pasted screenshots older than this are pruned at startup.
const MAX_PASTE_AGE: Duration = Duration::from_secs(7 * 24 * 60 * 60);

/// Quote one path for claude's prompt input. Single-quote wrapped — the style
/// terminals use for drag-and-drop and the one claude's parser strips. Inner
/// quotes survive (claude slices only the outer pair; this is NOT shell
/// quoting). Returns `None` for paths that can't be fed safely: non-UTF-8, or
/// containing control bytes (a `\n`/`\x1b` in a filename must never reach the
/// PTY, even inside bracketed paste).
fn quote_path(path: &Path) -> Option<String> {
    let s = path.to_str()?;
    if s.chars().any(|c| c.is_control()) {
        return None;
    }
    Some(format!("'{s}'"))
}

/// Join several paths into one feed string: quoted, space-separated, with a
/// trailing space so consecutive pastes/drops compose. `None` if the list is
/// empty or ANY path is unfeedable — a partial drop would be a silent failure.
pub(crate) fn paths_feed(paths: &[PathBuf]) -> Option<String> {
    if paths.is_empty() {
        return None;
    }
    let quoted: Option<Vec<String>> = paths.iter().map(|p| quote_path(p)).collect();
    Some(quoted?.join(" ") + " ")
}

/// File name for a pasted image: `paste-<stamp>.png`, or `paste-<stamp>-<seq>.png`
/// for `seq >= 2` (collision within the same second).
fn paste_file_name(stamp: &str, seq: u32) -> String {
    if seq >= 2 {
        format!("paste-{stamp}-{seq}.png")
    } else {
        format!("paste-{stamp}.png")
    }
}

/// Prune policy: stale iff strictly older than `MAX_PASTE_AGE`. A file whose
/// mtime is in the future (clock skew) is NOT stale — never delete on skew.
fn is_stale(modified: SystemTime, now: SystemTime) -> bool {
    match now.duration_since(modified) {
        Ok(age) => age > MAX_PASTE_AGE,
        Err(_) => false, // mtime in the future (clock skew): keep
    }
}

/// Write PNG bytes into `dir` as a fresh `paste-<stamp>[-<seq>].png`. The open
/// is `create_new` (O_EXCL, 0600): an existing file — or one that appears in a
/// race with another rune instance — can never be overwritten (a path already
/// fed into a session must keep showing the image that was fed), and O_EXCL
/// also refuses a pre-planted symlink. A crash mid-write leaves only a partial
/// fresh paste, which the age prune sweeps.
fn save_png_in(dir: &Path, stamp: &str, bytes: &[u8]) -> std::io::Result<PathBuf> {
    use std::io::Write;
    let mut seq = 0;
    loop {
        let path = dir.join(paste_file_name(stamp, seq));
        let mut opts = std::fs::OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        match opts.open(&path) {
            Ok(mut f) => {
                f.write_all(bytes)?;
                return Ok(path);
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists && seq <= 9999 => {
                seq = if seq == 0 { 2 } else { seq + 1 };
            }
            Err(e) => return Err(e),
        }
    }
}

/// Where pasted screenshots live: `~/.cache/rune/pastes`.
fn pastes_dir() -> PathBuf {
    glib::user_cache_dir().join("rune").join("pastes")
}

/// Paste, but content-aware: files on the clipboard become quoted paths in the
/// prompt, a raw image becomes a PNG under [`pastes_dir`] + its quoted path,
/// anything else falls through to VTE's plain text paste. This is what Ctrl+V,
/// Ctrl+Shift+V and the context-menu Paste all invoke.
pub fn smart_paste(terminal: &Terminal) {
    let clipboard = terminal.clipboard();
    let formats = clipboard.formats();

    // Files first: a file copied in a file manager often ALSO advertises an
    // image rendition; the original path is strictly better (no re-encode,
    // keeps the format claude sees). Cross-app content shows up as the
    // `text/uri-list` mime (the GType only appears for in-process content),
    // so check both — `read_value_async` deserializes either into a FileList.
    if formats.contains_type(gdk::FileList::static_type())
        || formats.contain_mime_type("text/uri-list")
    {
        clipboard.read_value_async(
            gdk::FileList::static_type(),
            glib::Priority::DEFAULT,
            gtk4::gio::Cancellable::NONE,
            glib::clone!(
                #[weak]
                terminal,
                move |res| match res.map(|v| v.get::<gdk::FileList>()) {
                    Ok(Ok(files)) => feed_files(&terminal, &files.files()),
                    Ok(Err(e)) => paste_failed(&terminal, &format!("clipboard file list: {e}")),
                    Err(e) => paste_failed(&terminal, &format!("read clipboard files: {e}")),
                }
            ),
        );
        return;
    }

    let looks_like_image = formats.contains_type(gdk::Texture::static_type())
        || ["image/png", "image/jpeg", "image/bmp", "image/tiff"]
            .iter()
            .any(|m| formats.contain_mime_type(m));
    if looks_like_image {
        clipboard.read_texture_async(
            gtk4::gio::Cancellable::NONE,
            glib::clone!(
                #[weak]
                terminal,
                move |res| match res {
                    Ok(Some(texture)) => match save_texture(&texture) {
                        Ok(path) => feed_paths(&terminal, &[path]),
                        Err(e) => paste_failed(&terminal, &format!("save pasted image: {e}")),
                    },
                    Ok(None) => paste_failed(&terminal, "clipboard image was empty"),
                    Err(e) => paste_failed(&terminal, &format!("read clipboard image: {e}")),
                }
            ),
        );
        return;
    }

    terminal.paste_clipboard();
}

/// Accept files dragged onto the terminal (file manager → session) and feed
/// their quoted paths, same as a file paste.
pub fn wire_drop(terminal: &Terminal) {
    let target = gtk4::DropTarget::new(gdk::FileList::static_type(), gdk::DragAction::COPY);
    target.connect_drop(glib::clone!(
        #[weak]
        terminal,
        #[upgrade_or]
        false,
        move |_, value, _x, _y| match value.get::<gdk::FileList>() {
            Ok(files) => {
                feed_files(&terminal, &files.files());
                true
            }
            Err(e) => {
                paste_failed(&terminal, &format!("drop was not a file list: {e}"));
                false
            }
        }
    ));
    terminal.add_controller(target);
}

/// Resolve pasted/dropped `gio::File`s to local paths — all-or-nothing. A
/// selection with a non-local entry (e.g. an http URL dragged from a browser)
/// is refused whole rather than silently fed in part.
fn feed_files(terminal: &Terminal, files: &[gtk4::gio::File]) {
    let paths: Vec<PathBuf> = files.iter().filter_map(|f| f.path()).collect();
    if paths.len() != files.len() {
        return paste_failed(terminal, "selection contains a non-local file");
    }
    feed_paths(terminal, &paths);
}

/// Feed quoted paths through VTE's `paste_text` (bracketed paste — the child
/// sees a paste event, never loose keystrokes). Loud on unfeedable names.
fn feed_paths(terminal: &Terminal, paths: &[PathBuf]) {
    match paths_feed(paths) {
        Some(feed) => terminal.paste_text(&feed),
        None => paste_failed(
            terminal,
            "path can't be fed (non-UTF-8 or control chars in a filename)",
        ),
    }
}

/// Write a clipboard texture as a PNG under [`pastes_dir`] and return its path.
fn save_texture(texture: &gdk::Texture) -> std::io::Result<PathBuf> {
    let dir = pastes_dir();
    std::fs::create_dir_all(&dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));
    }
    let stamp = glib::DateTime::now_local()
        .and_then(|dt| dt.format("%Y%m%d-%H%M%S"))
        .map(|s| s.to_string())
        .unwrap_or_else(|_| {
            SystemTime::now()
                .duration_since(SystemTime::UNIX_EPOCH)
                .map(|d| d.as_secs().to_string())
                .unwrap_or_else(|_| "0".into())
        });
    save_png_in(&dir, &stamp, &texture.save_to_png_bytes())
}

/// Every paste failure lands here: audible + on stderr, never silent.
fn paste_failed(terminal: &Terminal, why: &str) {
    eprintln!("rune: paste: {why}");
    terminal.display().beep();
}

/// Delete pastes older than [`MAX_PASTE_AGE`]. Called once at startup, off the
/// main thread. Only touches our own `paste-*.png` names.
pub fn prune_stale() {
    let dir = pastes_dir();
    let Ok(entries) = std::fs::read_dir(&dir) else {
        return; // no pastes yet
    };
    let now = SystemTime::now();
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name) = name.to_str() else { continue };
        if !(name.starts_with("paste-") && name.ends_with(".png")) {
            continue;
        }
        let Ok(meta) = entry.metadata() else { continue };
        let Ok(modified) = meta.modified() else { continue };
        if meta.is_file() && is_stale(modified, now) {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quote_wraps_simple_absolute_path() {
        assert_eq!(
            quote_path(Path::new("/home/a/shot.png")).as_deref(),
            Some("'/home/a/shot.png'")
        );
    }

    #[test]
    fn quote_preserves_spaces_and_arabic() {
        assert_eq!(
            quote_path(Path::new("/home/a/Screenshot from 2026-07-02 10-11-12.png")).as_deref(),
            Some("'/home/a/Screenshot from 2026-07-02 10-11-12.png'")
        );
        assert_eq!(
            quote_path(Path::new("/home/a/صورة الفاتورة.png")).as_deref(),
            Some("'/home/a/صورة الفاتورة.png'")
        );
    }

    #[test]
    fn quote_keeps_inner_quotes_verbatim() {
        // Claude strips only the OUTER pair — no shell-style '\'' escaping.
        assert_eq!(
            quote_path(Path::new("/home/a/it's here.png")).as_deref(),
            Some("'/home/a/it's here.png'")
        );
    }

    #[test]
    fn quote_rejects_control_bytes() {
        // A newline or ESC in a filename could act as a keypress — refuse loudly.
        assert_eq!(quote_path(Path::new("/home/a/evil\nname.png")), None);
        assert_eq!(quote_path(Path::new("/home/a/evil\x1b[1mname.png")), None);
        assert_eq!(quote_path(Path::new("/home/a/evil\tname.png")), None);
    }

    #[cfg(unix)]
    #[test]
    fn quote_rejects_non_utf8() {
        use std::os::unix::ffi::OsStrExt;
        let raw = std::ffi::OsStr::from_bytes(b"/home/a/\xff\xfe.png");
        assert_eq!(quote_path(Path::new(raw)), None);
    }

    #[test]
    fn feed_joins_quoted_paths_with_trailing_space() {
        let paths = [
            PathBuf::from("/a/x.png"),
            PathBuf::from("/b/y pic.jpg"),
        ];
        assert_eq!(paths_feed(&paths).as_deref(), Some("'/a/x.png' '/b/y pic.jpg' "));
    }

    #[test]
    fn feed_is_all_or_nothing_and_rejects_empty() {
        assert_eq!(paths_feed(&[]), None);
        let mixed = [PathBuf::from("/a/ok.png"), PathBuf::from("/b/bad\nname")];
        assert_eq!(paths_feed(&mixed), None);
    }

    #[test]
    fn paste_names_are_stamped_and_collision_suffixed() {
        assert_eq!(paste_file_name("20260702-101112", 0), "paste-20260702-101112.png");
        assert_eq!(paste_file_name("20260702-101112", 2), "paste-20260702-101112-2.png");
    }

    #[test]
    fn stale_only_past_the_max_age() {
        let now = SystemTime::UNIX_EPOCH + Duration::from_secs(100 * 24 * 60 * 60);
        let six_days = now - Duration::from_secs(6 * 24 * 60 * 60);
        let eight_days = now - Duration::from_secs(8 * 24 * 60 * 60);
        let future = now + Duration::from_secs(60);
        assert!(!is_stale(six_days, now));
        assert!(is_stale(eight_days, now));
        assert!(!is_stale(future, now), "clock skew must never delete");
    }

    #[test]
    fn save_png_writes_0600_and_never_overwrites() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("rune-paste-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();

        let first = save_png_in(&dir, "20260702-101112", b"PNG1").unwrap();
        assert_eq!(first.file_name().unwrap(), "paste-20260702-101112.png");
        assert_eq!(std::fs::read(&first).unwrap(), b"PNG1");
        let mode = std::fs::metadata(&first).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o600, "paste must be owner-only");

        // Same second again → suffixed, first file untouched.
        let second = save_png_in(&dir, "20260702-101112", b"PNG2").unwrap();
        assert_eq!(second.file_name().unwrap(), "paste-20260702-101112-2.png");
        assert_eq!(std::fs::read(&first).unwrap(), b"PNG1");
        assert_eq!(std::fs::read(&second).unwrap(), b"PNG2");

        std::fs::remove_dir_all(&dir).unwrap();
    }
}
