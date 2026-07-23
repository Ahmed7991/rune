// rune — a native (GTK4 + VTE, no webview) Linux control cockpit for Claude
// Code sessions. Independent project; not affiliated with Anthropic. Reads
// files written by the official `claude` CLI and spawns it as a subprocess.

mod claude;
mod config;
mod cost;
mod git;
mod hooks;
mod palette;
mod paste;
mod queue;
mod sessions;
mod statusline;
mod status;
mod terminal;
mod ui;

use gtk4::prelude::*;
use gtk4::{glib, Application};

pub const APP_ID: &str = "io.github.ahmed7991.rune";

fn main() -> glib::ExitCode {
    // `rune statusline` — the statusLine cost-HUD entry point, invoked by the
    // generated wrapper script with claude's status JSON on stdin. Prints the
    // cost segment (or nothing) and exits WITHOUT touching GTK — this runs
    // headless inside claude every status refresh.
    if std::env::args().nth(1).as_deref() == Some("statusline") {
        use std::io::Read;
        let mut payload = String::new();
        // Cap stdin defensively (a status payload is ~1KB; 1MB is generous).
        let _ = std::io::stdin().take(1_000_000).read_to_string(&mut payload);
        if let Some(segment) = statusline::segment_from_status_json(&payload) {
            print!("{segment}");
        }
        return glib::ExitCode::SUCCESS;
    }

    // Headless maintenance CLI: the same opt-in installers the Settings toggles
    // call, for scripted setup (the toggle in the GUI reflects the result).
    // Invoking these IS the consent, exactly like flipping the toggle.
    if let Some(cmd) = std::env::args().nth(1) {
        let outcome = match cmd.as_str() {
            "enable-hooks" => Some(("hooks", hooks::install().map(|_| ()))),
            "disable-hooks" => Some(("hooks", hooks::uninstall())),
            "enable-costline" => Some(("costline", statusline::install())),
            "disable-costline" => Some(("costline", statusline::uninstall())),
            _ => None, // unknown args fall through to the GUI (GTK gets none anyway)
        };
        if let Some((what, result)) = outcome {
            return match result {
                Ok(()) => {
                    println!("rune: {what} {}", if cmd.starts_with("enable") { "enabled" } else { "disabled" });
                    glib::ExitCode::SUCCESS
                }
                Err(e) => {
                    eprintln!("rune: {e}");
                    glib::ExitCode::FAILURE
                }
            };
        }
    }

    // Pick the GSK renderer before GTK initializes (GSK reads GSK_RENDERER when
    // the first surface is realized). Default to `ngl`: GTK 4.16+ otherwise
    // auto-selects Vulkan, which crashes on Wayland + NVIDIA. A saved preference
    // overrides the default; an explicit `GSK_RENDERER=… rune` overrides both.
    if std::env::var_os("GSK_RENDERER").is_none() {
        // Only an allowlisted value reaches the env — a hand-edited/synced config
        // can't push an arbitrary string into GSK_RENDERER (it's the same set the
        // Settings UI offers; anything else falls back to the safe default).
        const RENDERERS: [&str; 4] = ["ngl", "gl", "vulkan", "cairo"];
        let renderer = config::Config::load()
            .settings
            .gsk_renderer
            .filter(|r| RENDERERS.contains(&r.as_str()))
            .unwrap_or_else(|| "ngl".to_string());
        std::env::set_var("GSK_RENDERER", renderer);
    }

    // Sweep week-old pasted screenshots (~/.cache/rune/pastes) off the main thread.
    std::thread::spawn(paste::prune_stale);

    let app = Application::builder().application_id(APP_ID).build();
    app.connect_activate(ui::build_ui);
    // Pass no args to GTK — we don't expose any GTK command-line options, and
    // this keeps cargo's args from being parsed as app options.
    app.run_with_args::<&str>(&[])
}
