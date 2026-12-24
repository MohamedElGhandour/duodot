//! The phones allowed to carry this Mac's traffic.
//!
//! Any USB gadget can present an RNDIS function, and whichever one we accept
//! gets the default route and DNS. So a device is used only once an admin has
//! approved it (`duodot trust <id>`). The serial number is what tells phones
//! apart; a gadget that already knows an approved phone's serial can copy it.

use std::io::Write;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::Path;

use anyhow::{bail, Context, Result};

use crate::service::root_owned_dir;
use crate::usb::DeviceInfo;

const TRUST_PATH: &str = "/Library/Application Support/Duodot/phones";
/// Longer serials than any real phone's are refused.
const MAX_SERIAL: usize = 64;

/// `vendor-serial`, all hex: the serial is device-controlled, and this string
/// reaches a shell through the app's admin prompt. `None` without a usable
/// serial, because such a device can't be told apart from another.
pub fn id(info: &DeviceInfo) -> Option<String> {
    let serial = info.serial.as_deref()?;
    if serial.is_empty() || serial.len() > MAX_SERIAL {
        return None;
    }
    let hex: String = serial.bytes().map(|b| format!("{b:02x}")).collect();
    Some(format!("{:04x}-{hex}", info.vendor_id))
}

fn is_id(s: &str) -> bool {
    let hex = |s: &str| s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'));
    s.split_once('-').is_some_and(|(vendor, serial)| {
        vendor.len() == 4
            && hex(vendor)
            && !serial.is_empty()
            && serial.len() <= MAX_SERIAL * 2
            && hex(serial)
    })
}

/// The approved ids. Unreadable, or writable by anyone but root, means none.
pub fn load() -> Vec<String> {
    load_from(Path::new(TRUST_PATH), 0)
}

fn load_from(path: &Path, owner: u32) -> Vec<String> {
    match std::fs::symlink_metadata(path) {
        Ok(m) if m.is_file() && m.uid() == owner && m.mode() & 0o022 == 0 => {}
        _ => return Vec::new(),
    }
    std::fs::read_to_string(path)
        .unwrap_or_default()
        .lines()
        .filter(|l| is_id(l))
        .map(str::to_owned)
        .collect()
}

/// Approve one phone. The daemon reads the list on every scan.
pub fn add(id: &str) -> Result<()> {
    if !is_id(id) {
        bail!("not a phone id");
    }
    let path = Path::new(TRUST_PATH);
    root_owned_dir(path.parent().expect("trust path has a folder"))?;
    let mut ids = load();
    if !ids.iter().any(|i| i == id) {
        ids.push(id.to_owned());
    }
    // Write then rename, so a failure can't lose the phones already approved.
    let tmp = path.with_extension("tmp");
    let _ = std::fs::remove_file(&tmp);
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&tmp)
        .with_context(|| format!("writing {}", tmp.display()))?;
    file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    file.write_all((ids.join("\n") + "\n").as_bytes())?;
    std::fs::rename(&tmp, path).with_context(|| format!("saving {}", path.display()))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::usb::DeviceId;

    fn phone(serial: Option<&str>) -> DeviceInfo {
        DeviceInfo {
            id: DeviceId(1),
            vendor_id: 0x04e8,
            product_id: 0x6864,
            manufacturer: None,
            product: None,
            serial: serial.map(str::to_owned),
        }
    }

    #[test]
    fn a_hostile_serial_cannot_reach_the_shell() {
        let id = id(&phone(Some("'; rm -rf / #\n"))).expect("id");
        assert!(id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-'));
        assert!(is_id(&id));
    }

    #[test]
    fn phones_without_a_usable_serial_have_no_id() {
        assert_eq!(id(&phone(None)), None);
        assert_eq!(id(&phone(Some(""))), None);
        assert_eq!(id(&phone(Some(&"a".repeat(65)))), None);
    }

    #[test]
    fn rejects_malformed_ids() {
        for bad in [
            "",
            "04e8",
            "04e8-",
            "4e8-61",
            "04e8-6 1",
            "04e8-61;id",
            "04E8-61",
        ] {
            assert!(!is_id(bad), "{bad}");
        }
    }

    #[test]
    fn a_list_others_could_have_written_is_ignored() {
        let path = std::env::temp_dir().join(format!("duodot-trust-{}", std::process::id()));
        std::fs::write(&path, "04e8-61\nnonsense\n").unwrap();
        let me = std::fs::metadata(&path).unwrap().uid();
        let mode = |m| std::fs::set_permissions(&path, std::fs::Permissions::from_mode(m)).unwrap();

        mode(0o600);
        assert_eq!(load_from(&path, me), ["04e8-61"]);
        assert!(load_from(&path, me + 1).is_empty());
        mode(0o666);
        assert!(load_from(&path, me).is_empty());
        std::fs::remove_file(&path).unwrap();
        assert!(load_from(&path, me).is_empty());
    }
}
