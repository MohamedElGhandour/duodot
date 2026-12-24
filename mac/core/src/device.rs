//! Opening a phone's RNDIS function and bringing the link up.

use crate::rndis::{Rndis, Session};
use crate::usb::{
    find_rndis, DeviceInfo, InEndpoint, OutEndpoint, RndisFunction, TransferType, UsbBackend,
    UsbDevice,
};
use anyhow::{anyhow, Context, Result};
use log::{debug, info, warn};

use crate::transport::UsbControlTransport;

/// An open, initialized RNDIS link.
pub struct RndisDevice {
    pub session: Session,
    pub control: Rndis<UsbControlTransport>,
    pub bulk_in: Box<dyn InEndpoint>,
    pub bulk_out: Box<dyn OutEndpoint>,
    /// Held so the device handle outlives the claimed interfaces.
    _device: Box<dyn UsbDevice>,
}

/// What one scan for a phone turned up.
pub struct Scan {
    /// The first trusted device exposing an RNDIS function, with that function.
    pub rndis: Option<(DeviceInfo, RndisFunction)>,
    /// A device exposing one that nobody has approved. It is never claimed.
    pub blocked: Option<DeviceInfo>,
    /// Devices we could inspect that exposed none, complete only when `rndis`
    /// is `None`, since the search stops at the first match. A phone lands here
    /// whenever USB tethering is off: macOS leaves it unclaimed either way.
    pub idle: Vec<String>,
}

/// Look for an attached, trusted device exposing an RNDIS function.
pub fn find(backend: &impl UsbBackend, trusted: impl Fn(&DeviceInfo) -> bool) -> Result<Scan> {
    let mut idle = Vec::new();
    let mut blocked = None;
    for info in backend.list().context("listing USB devices")? {
        let device = match backend.open(info.id) {
            Ok(d) => d,
            // Devices claimed by other drivers are simply not ours.
            Err(e) => {
                debug!("skipping {}: {e}", info.label());
                continue;
            }
        };
        let configs = match device.configurations() {
            Ok(c) => c,
            Err(e) => {
                debug!("skipping {}: {e}", info.label());
                continue;
            }
        };
        if let Some(function) = find_rndis(&configs) {
            if !trusted(&info) {
                // Keep looking: it must not hide the user's own phone.
                blocked.get_or_insert(info);
                continue;
            }
            return Ok(Scan {
                blocked: None,
                rndis: Some((info, function)),
                idle,
            });
        }
        idle.push(info.label());
    }
    Ok(Scan {
        rndis: None,
        blocked,
        idle,
    })
}

/// Claim the interfaces and run the RNDIS bring-up sequence.
pub fn open(
    backend: &impl UsbBackend,
    info: DeviceInfo,
    function: RndisFunction,
) -> Result<RndisDevice> {
    let device = backend
        .open(info.id)
        .with_context(|| format!("opening {}", info.label()))?;

    match device.active_configuration() {
        Ok(active) if active == function.config_value => {}
        Ok(active) => {
            info!(
                "switching from configuration {active} to {}",
                function.config_value
            );
            device
                .set_configuration(function.config_value)
                .context("selecting the RNDIS configuration")?;
        }
        // Some devices report no active configuration until one is selected.
        Err(e) => {
            warn!("cannot read active configuration ({e}); selecting the RNDIS one");
            device
                .set_configuration(function.config_value)
                .context("selecting the RNDIS configuration")?;
        }
    }

    let control_interface = device
        .claim_interface(function.control_interface)
        .with_context(|| format!("claiming control interface {}", function.control_interface))?;
    let data_interface = device
        .claim_interface(function.data_interface)
        .with_context(|| format!("claiming data interface {}", function.data_interface))?;

    if function.data_alt_setting != 0 {
        data_interface
            .set_alt_setting(function.data_alt_setting)
            .context("selecting the data interface alt setting")?;
    }

    let transport = UsbControlTransport::new(
        control_interface,
        function.control_interface,
        function.interrupt_in,
    )
    .map_err(|e| anyhow!("opening the control transport: {e}"))?;

    let mut control = Rndis::new(transport);
    let session = control
        .bring_up()
        .map_err(|e| anyhow!("RNDIS bring-up: {e}"))?;

    let bulk_in = data_interface
        .open_in(function.bulk_in, TransferType::Bulk)
        .context("opening the bulk IN endpoint")?;
    let bulk_out = data_interface
        .open_out(function.bulk_out, TransferType::Bulk)
        .context("opening the bulk OUT endpoint")?;

    Ok(RndisDevice {
        session,
        control,
        bulk_in,
        bulk_out,
        _device: device,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::usb::descriptor::{ConfigDescriptor, EndpointDescriptor, InterfaceDescriptor};
    use crate::usb::error::Result as UsbResult;
    use crate::usb::{DeviceId, HotplugWatch, UsbInterface};

    /// Attached devices, every one of them exposing RNDIS.
    struct Attached(Vec<&'static str>);
    struct RndisGadget;

    impl UsbBackend for Attached {
        fn list(&self) -> UsbResult<Vec<DeviceInfo>> {
            Ok(self
                .0
                .iter()
                .enumerate()
                .map(|(i, serial)| DeviceInfo {
                    id: DeviceId(i as u64),
                    vendor_id: 0x04e8,
                    product_id: 0x6864,
                    manufacturer: None,
                    product: None,
                    serial: Some(serial.to_string()),
                })
                .collect())
        }
        fn open(&self, _: DeviceId) -> UsbResult<Box<dyn UsbDevice>> {
            Ok(Box::new(RndisGadget))
        }
        fn watch(&self) -> UsbResult<Box<dyn HotplugWatch>> {
            unimplemented!()
        }
    }

    impl UsbDevice for RndisGadget {
        fn configurations(&self) -> UsbResult<Vec<ConfigDescriptor>> {
            let interface =
                |number, (class, subclass, protocol), addresses: &[u8]| InterfaceDescriptor {
                    number,
                    alt_setting: 0,
                    class,
                    subclass,
                    protocol,
                    endpoints: addresses
                        .iter()
                        .map(|&address| EndpointDescriptor {
                            address,
                            transfer_type: TransferType::Bulk,
                            max_packet_size: 512,
                        })
                        .collect(),
                    extra: vec![],
                };
            Ok(vec![ConfigDescriptor {
                value: 1,
                interfaces: vec![
                    interface(0, (0xE0, 0x01, 0x03), &[]),
                    interface(1, (0x0A, 0, 0), &[0x82, 0x02]),
                ],
            }])
        }
        fn active_configuration(&self) -> UsbResult<u8> {
            unimplemented!()
        }
        fn set_configuration(&self, _: u8) -> UsbResult<()> {
            unimplemented!()
        }
        fn claim_interface(&self, _: u8) -> UsbResult<Box<dyn UsbInterface>> {
            unimplemented!()
        }
    }

    fn scan(attached: &[&'static str]) -> (Option<String>, Option<String>) {
        let s = find(&Attached(attached.to_vec()), |i| {
            i.serial.as_deref() == Some("mine")
        })
        .expect("scan");
        (
            s.rndis.and_then(|(i, _)| i.serial),
            s.blocked.and_then(|i| i.serial),
        )
    }

    #[test]
    fn an_unapproved_device_is_never_used() {
        assert_eq!(scan(&["stranger"]), (None, Some("stranger".into())));
    }

    #[test]
    fn an_unapproved_device_does_not_hide_the_approved_phone() {
        assert_eq!(scan(&["stranger", "mine"]), (Some("mine".into()), None));
    }
}
