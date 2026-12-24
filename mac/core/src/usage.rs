//! Data used through the phone, added up per calendar month.
//!
//! The daemon owns the totals because it runs the whole time the phone is
//! connected, while the app may be closed. One line per month,
//! `YYYY-MM <bytes in> <bytes out>`, in a root-written, world-readable file the
//! app reads directly.

use std::fs;
use std::io::Write;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

use anyhow::{Context, Result};

pub const USAGE_PATH: &str = "/Library/Application Support/Duodot/usage";

/// Add bytes to the current month's line and save the file.
pub fn add(bytes_in: u64, bytes_out: u64) -> Result<()> {
    if bytes_in == 0 && bytes_out == 0 {
        return Ok(());
    }
    let path = Path::new(USAGE_PATH);
    let dir = path.parent().expect("usage path has a folder");
    fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
    let old = fs::read_to_string(path).unwrap_or_default();
    let new = add_to(&old, &month_key(), bytes_in, bytes_out);

    // Write then rename, so the app never reads a half-written file.
    let tmp = path.with_extension("tmp");
    let mut file = fs::File::create(&tmp).with_context(|| format!("writing {}", tmp.display()))?;
    file.write_all(new.as_bytes())?;
    file.set_permissions(fs::Permissions::from_mode(0o644))?;
    fs::rename(&tmp, path).with_context(|| format!("saving {}", path.display()))?;
    Ok(())
}

/// The local month as `YYYY-MM`.
fn month_key() -> String {
    // SAFETY: localtime_r fills the zeroed struct we own; time(NULL) has no preconditions.
    let tm = unsafe {
        let now = libc::time(std::ptr::null_mut());
        let mut tm: libc::tm = std::mem::zeroed();
        libc::localtime_r(&now, &mut tm);
        tm
    };
    format!("{:04}-{:02}", tm.tm_year + 1900, tm.tm_mon + 1)
}

/// `text` with `month`'s totals raised by the given bytes. Lines that do not
/// parse are dropped rather than failing the count.
fn add_to(text: &str, month: &str, bytes_in: u64, bytes_out: u64) -> String {
    let mut found = false;
    let mut out = String::new();
    for line in text.lines() {
        let mut parts = line.split_whitespace();
        let (Some(key), Some(i), Some(o)) = (parts.next(), parts.next(), parts.next()) else {
            continue;
        };
        let (Ok(mut i), Ok(mut o)) = (i.parse::<u64>(), o.parse::<u64>()) else {
            continue;
        };
        if key == month {
            i = i.saturating_add(bytes_in);
            o = o.saturating_add(bytes_out);
            found = true;
        }
        out.push_str(&format!("{key} {i} {o}\n"));
    }
    if !found {
        out.push_str(&format!("{month} {bytes_in} {bytes_out}\n"));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn starts_a_new_month() {
        assert_eq!(add_to("", "2026-12", 5, 7), "2026-12 5 7\n");
        assert_eq!(
            add_to("2026-11 1 2\n", "2026-12", 5, 7),
            "2026-11 1 2\n2026-12 5 7\n"
        );
    }

    #[test]
    fn adds_to_the_current_month_and_keeps_others() {
        assert_eq!(
            add_to("2026-11 1 2\n2026-12 10 20\n", "2026-12", 5, 7),
            "2026-11 1 2\n2026-12 15 27\n"
        );
    }

    #[test]
    fn drops_garbage_lines() {
        assert_eq!(add_to("junk\n2026-12 x 1\n", "2026-12", 1, 1), "2026-12 1 1\n");
    }

    #[test]
    fn month_key_is_year_dash_month() {
        let key = month_key();
        assert_eq!(key.len(), 7);
        assert_eq!(&key[4..5], "-");
    }
}
