//! The tunnel's network service, published through SCDynamicStore.
//!
//! Publishing a service beats writing `/etc/resolv.conf`, which macOS
//! regenerates. It also earns the default route and the resolver: macOS gives
//! both to the primary service, and hands them to a VPN when one outranks us,
//! which is what keeps the VPN's traffic inside its tunnel.
//!
//! Duodot: a plain service loses to Wi-Fi, because it is missing from the
//! service order. The user wants the phone first whenever it is plugged in, so
//! the IPv4 entity sets `OverridePrimary`, which IPMonitor turns into the same
//! "First" rank as `PrimaryRank = First`. A VPN that also asserts First still
//! wins the tie on its service-order position, which an unlisted service like
//! this one never has.

use std::net::Ipv4Addr;

use anyhow::{bail, Result};
use core_foundation::array::CFArray;
use core_foundation::base::{CFType, TCFType};
use core_foundation::dictionary::CFDictionary;
use core_foundation::number::CFNumber;
use core_foundation::string::CFString;
use log::{info, warn};
use system_configuration::dynamic_store::{SCDynamicStore, SCDynamicStoreBuilder};

/// Service id under `State:/Network/Service/`, ours alone.
const SERVICE_ID: &str = "duodot";

pub struct Dns {
    store: SCDynamicStore,
    keys: Vec<String>,
}

impl Dns {
    /// Publish the tunnel as a network service with `servers` as its resolver.
    pub fn install(
        interface: &str,
        address: Ipv4Addr,
        router: Ipv4Addr,
        servers: &[Ipv4Addr],
        domain: Option<&str>,
    ) -> Result<Self> {
        // Session keys: macOS deletes them when this process ends, however it
        // ends, so a crash can't leave the Mac on a resolver that is gone.
        let Some(store) = SCDynamicStoreBuilder::new("duodot")
            .session_keys(true)
            .build()
        else {
            bail!("could not open SCDynamicStore (is the daemon running as root?)");
        };

        let mut dns = Dns {
            store,
            keys: Vec::new(),
        };

        let ipv4 = dict(&[
            ("Addresses", array_of(&[address.to_string()])),
            ("SubnetMasks", array_of(&["255.255.255.255".to_string()])),
            ("Router", CFString::new(&router.to_string()).as_CFType()),
            ("InterfaceName", CFString::new(interface).as_CFType()),
            ("OverridePrimary", CFNumber::from(1).as_CFType()),
        ]);
        dns.set(&format!("State:/Network/Service/{SERVICE_ID}/IPv4"), ipv4)?;

        // The service above is what carries the default route, so a lease
        // without resolvers still leaves a usable tunnel.
        if servers.is_empty() {
            warn!("lease carried no DNS servers; leaving the resolver alone");
            return Ok(dns);
        }

        // Plain service resolvers, deliberately not supplemental: a catch-all
        // match domain would keep answering queries while a VPN is up, sending
        // the names being looked up to the phone.
        let mut entries = vec![(
            "ServerAddresses",
            array_of(&servers.iter().map(|s| s.to_string()).collect::<Vec<_>>()),
        )];
        if let Some(domain) = domain {
            entries.push(("DomainName", CFString::new(domain).as_CFType()));
            entries.push(("SearchDomains", array_of(&[domain.to_string()])));
        }
        dns.set(
            &format!("State:/Network/Service/{SERVICE_ID}/DNS"),
            dict(&entries),
        )?;

        info!("DNS via {servers:?} on {interface}");
        Ok(dns)
    }

    fn set(&mut self, key: &str, value: CFDictionary<CFString, CFType>) -> Result<()> {
        if !self.store.set(key, value.to_untyped()) {
            bail!("SCDynamicStore rejected {key}");
        }
        self.keys.push(key.to_string());
        Ok(())
    }

    /// Remove our entries, restoring the previous resolver. Safe to call twice.
    pub fn remove(&mut self) {
        for key in self.keys.drain(..) {
            if !self.store.remove(&key as &str) {
                warn!("could not remove {key} from SCDynamicStore");
            }
        }
    }
}

impl Drop for Dns {
    fn drop(&mut self) {
        self.remove();
    }
}

fn dict(entries: &[(&str, CFType)]) -> CFDictionary<CFString, CFType> {
    CFDictionary::from_CFType_pairs(
        &entries
            .iter()
            .map(|(k, v)| (CFString::new(k), v.clone()))
            .collect::<Vec<_>>(),
    )
}

fn array_of(values: &[String]) -> CFType {
    CFArray::from_CFTypes(&values.iter().map(|v| CFString::new(v)).collect::<Vec<_>>()).as_CFType()
}
