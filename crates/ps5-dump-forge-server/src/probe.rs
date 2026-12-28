//! Add a device: what answers at an address, each confirmed by its own protocol, never by an
//! open port alone. Every check runs at once, each within `WAIT` to connect and `WAIT` for the
//! exchange (then its socket is shut down, so a server dripping bytes can't hold it).
// ponytail: one pick when several answer (the order above); the others aren't reported. A name
// is probed at one address (IPv4 preferred): a device reachable only at another isn't found.

use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{IpAddr, Shutdown, SocketAddr, SocketAddrV4, TcpStream, ToSocketAddrs};
use std::sync::mpsc;
use std::time::Duration;

use ps5_dump_forge_flink::{Conn, MAX_CONTROL_BODY, Me, introduce};
use serde::{Deserialize, Serialize};

const WAIT: Duration = Duration::from_millis(2500);
const ASK: Duration = Duration::from_millis(1500);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Forge,
    Smb,
    Nfs,
    Ftp,
}

/// What answered: `name` is a Forge's (from its discovery reply or Hello), `None` for a NAS.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Probe {
    pub kind: Kind,
    pub host: String,
    pub port: u16,
    pub name: Option<String>,
}

/// Tests point them at loopback fakes.
pub(crate) struct Ports {
    pub discovery: u16,
    pub flink: u16,
    pub smb: u16,
    pub nfs: u16,
    pub ftp: u16,
}

const PORTS: Ports = Ports {
    discovery: crate::discovery::PORT,
    flink: crate::connect::PORT,
    smb: ps5_dump_forge_smb::DEFAULT_PORT,
    nfs: ps5_dump_forge_nfs::DEFAULT_PORT,
    ftp: crate::nas::FTP_PORT,
};

/// Strips pasted URL scheme (`http://`, `https://`), path, query, or fragment (`/#connect`).
fn normalize_address(raw: &str) -> String {
    let mut s = raw.trim();
    for scheme in ["http://", "https://"] {
        if s.len() >= scheme.len() && s[..scheme.len()].eq_ignore_ascii_case(scheme) {
            s = &s[scheme.len()..];
            break;
        }
    }
    if let Some((before, _)) = s.split_once(['/', '?', '#']) {
        s = before;
    }
    s.trim().to_string()
}

/// What answers at `address`; a Forge must be on a local network, a NAS needn't.
pub fn probe(address: &str, me: &Me) -> io::Result<Probe> {
    probe_on(address, me, &PORTS)
}

pub(crate) fn probe_on(address: &str, me: &Me, ports: &Ports) -> io::Result<Probe> {
    let cleaned = normalize_address(address);
    // Port 0 = none given (`parse_host` refuses a typed 0).
    let (host, given) = crate::nas::parse_host(&cleaned, None, 0)?;
    let nothing = || {
        io::Error::new(
            io::ErrorKind::NotFound,
            format!("nothing to connect to at {}", address.trim()),
        )
    };
    // The address keeps an IPv6 scope (`fe80::1%en0`) for every check.
    let base = resolve(&host).ok_or_else(nothing)?;
    let ip = base.ip();
    let at = |port| {
        let mut a = base;
        a.set_port(port);
        a
    };
    let found = |kind, port| Probe {
        kind,
        host: host.clone(),
        port,
        name: None,
    };
    let order = if given == 0 {
        [
            (Kind::Smb, ports.smb),
            (Kind::Nfs, ports.nfs),
            (Kind::Ftp, ports.ftp),
        ]
    } else {
        [(Kind::Ftp, given), (Kind::Nfs, given), (Kind::Smb, given)]
    };
    let (forge_res, nas) = std::thread::scope(|s| {
        let forge = s.spawn(|| forge(base, given, me, ports));
        let checks: Vec<_> = order
            .iter()
            .map(|&(kind, port)| s.spawn(move || confirm(kind, at(port))))
            .collect();
        let nas: Vec<bool> = checks
            .into_iter()
            .map(|c| c.join().unwrap_or(false))
            .collect();
        let f = forge.join().unwrap_or(ForgeCheck::None);
        (f, nas)
    });
    let (forge, forge_err) = match forge_res {
        ForgeCheck::Found(p, n) => (Some((p, n)), None),
        ForgeCheck::Err(e) => (None, Some(e)),
        ForgeCheck::None => (None, None),
    };
    let nas = order
        .iter()
        .zip(nas)
        .find(|(_, ok)| *ok)
        .map(|(&(k, p), _)| found(k, p));
    // Pairing is for a local network only: a Forge elsewhere yields to a NAS answering there.
    let far = forge.is_some() && !crate::connect::is_local(ip);
    let forge = forge.filter(|_| !far);
    // No port: a Forge first (its FLINK port is what Pair dials); a port: what answers there.
    let pick = match (given, forge, nas) {
        (0, Some(f), _) | (_, Some(f), None) => Probe {
            kind: Kind::Forge,
            port: f.0,
            name: Some(f.1),
            // The address checked, so pairing can't resolve the name to another one.
            host: if host.contains(':') || host.parse::<IpAddr>().is_ok() {
                host.clone()
            } else {
                ip.to_string()
            },
        },
        (_, _, Some(n)) => n,
        (_, None, None) if far => return Err(crate::connect::not_local(ip)),
        (_, None, None) => {
            if let Some(err) = forge_err {
                return Err(err);
            }
            return Err(nothing());
        }
    };
    Ok(pick)
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Forge => "forge",
            Kind::Smb => "smb",
            Kind::Nfs => "nfs",
            Kind::Ftp => "ftp",
        }
    }
}

/// Which of SMB, NFS and FTP answer on their default ports, leaving out `skip` (mDNS's).
pub fn serves(ip: IpAddr, skip: &[Kind]) -> Vec<(Kind, u16)> {
    serves_on(ip, skip, &PORTS)
}

pub(crate) fn serves_on(ip: IpAddr, skip: &[Kind], ports: &Ports) -> Vec<(Kind, u16)> {
    let checks = [
        (Kind::Smb, ports.smb),
        (Kind::Nfs, ports.nfs),
        (Kind::Ftp, ports.ftp),
    ];
    std::thread::scope(|s| {
        let running: Vec<_> = (checks.into_iter())
            .filter(|(kind, _)| !skip.contains(kind))
            .map(|(kind, port)| {
                let check = s.spawn(move || confirm(kind, SocketAddr::new(ip, port)));
                (kind, port, check)
            })
            .collect();
        (running.into_iter())
            .filter_map(|(kind, port, check)| check.join().unwrap_or(false).then_some((kind, port)))
            .collect()
    })
}

/// The host's first address, IPv4 preferred (discovery answers IPv4 only), within `WAIT`.
// ponytail: a lookup past `WAIT` is left running on its own thread (std has no timeout for it).
fn resolve(host: &str) -> Option<SocketAddr> {
    let (tx, rx) = mpsc::channel();
    let host = host.to_string();
    std::thread::spawn(move || {
        let addrs: Vec<SocketAddr> = (host.as_str(), 0)
            .to_socket_addrs()
            .map(Iterator::collect)
            .unwrap_or_default();
        let _ = tx.send(
            addrs
                .iter()
                .find(|a| a.is_ipv4())
                .or(addrs.first())
                .copied(),
        );
    });
    rx.recv_timeout(WAIT).ok().flatten()
}

/// Connects within `WAIT` and runs `exchange` on a thread of its own, shut down `WAIT` later if
/// still running: per-read timeouts alone let a slow server drip bytes.
// ponytail: there a given-up exchange lives on until its own read limits end it.
fn bounded<T: Send + 'static>(
    addr: SocketAddr,
    exchange: impl FnOnce(TcpStream) -> io::Result<T> + Send + 'static,
) -> io::Result<T> {
    let tcp = TcpStream::connect_timeout(&addr, WAIT)?;
    let watch = tcp.try_clone()?;
    let (done, wait) = mpsc::channel();
    std::thread::spawn(move || {
        let _ = done.send(exchange(tcp));
    });
    wait.recv_timeout(WAIT).unwrap_or_else(|_| {
        let _ = watch.shutdown(Shutdown::Both);
        Err(io::Error::new(io::ErrorKind::TimedOut, "no answer in time"))
    })
}

fn confirm(kind: Kind, addr: SocketAddr) -> bool {
    match kind {
        Kind::Smb => bounded(addr, |tcp| ps5_dump_forge_smb::probe(tcp, WAIT)).is_ok(),
        Kind::Nfs => bounded(addr, |tcp| ps5_dump_forge_nfs::probe(tcp, WAIT)).is_ok(),
        Kind::Ftp => ftp_banner(addr).is_ok_and(|l| l.starts_with("220")),
        Kind::Forge => false,
    }
}

/// An FTP server's first line (its greeting), at most 512 bytes.
fn ftp_banner(addr: SocketAddr) -> io::Result<String> {
    bounded(addr, |tcp| {
        tcp.set_read_timeout(Some(WAIT))?;
        let mut line = String::new();
        BufReader::new(tcp.take(512)).read_line(&mut line)?;
        Ok(line)
    })
}

enum ForgeCheck {
    Found(u16, String),
    Err(io::Error),
    None,
}

#[derive(Deserialize)]
struct HttpConnectState {
    device: HttpConnectDevice,
}

#[derive(Deserialize)]
struct HttpConnectDevice {
    key_id: String,
    port: u16,
    #[serde(default)]
    listen_error: Option<String>,
}

/// Queries `GET /api/connect/state` on a PS5/host HTTP port (e.g. 8095) when UDP/FLINK probing
/// fails or the user pasted the QR URL (`http://ip:8095/#connect`).
fn probe_http_state(base: SocketAddr, http_port: u16) -> Option<HttpConnectDevice> {
    let mut at = base;
    at.set_port(http_port);
    let host_hdr = base.ip().to_string();
    bounded(at, move |mut tcp| {
        tcp.set_read_timeout(Some(WAIT))?;
        tcp.set_write_timeout(Some(WAIT))?;
        let req = format!(
            "GET /api/connect/state HTTP/1.1\r\nHost: {host_hdr}\r\nConnection: close\r\n\r\n"
        );
        tcp.write_all(req.as_bytes())?;
        let mut resp = Vec::new();
        tcp.take(64 * 1024).read_to_end(&mut resp)?;
        let text = String::from_utf8_lossy(&resp);
        if !text.starts_with("HTTP/1.1 200") && !text.starts_with("HTTP/1.0 200") {
            return Err(io::Error::new(io::ErrorKind::NotFound, "not forge http"));
        }
        let body = text
            .split_once("\r\n\r\n")
            .or_else(|| text.split_once("\n\n"))
            .map(|(_, b)| b.trim())
            .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "no body"))?;
        let state: HttpConnectState = serde_json::from_str(body)
            .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
        Ok(state.device)
    })
    .ok()
}

fn is_perm_denied(e: &io::Error) -> bool {
    e.kind() == io::ErrorKind::PermissionDenied || e.raw_os_error() == Some(1)
}

/// A Forge as (FLINK port, name): a Hello on the port its discovery reply names, else on `port`
/// or 9883. Also queries the HTTP UI port (8095) as fallback so pasted QR URLs and non-default
/// FLINK ports work, and surfaces real OS/VPN errors instead of hiding them.
fn forge(base: SocketAddr, port: u16, me: &Me, ports: &Ports) -> ForgeCheck {
    let ip = base.ip();
    let asked = match ip {
        IpAddr::V4(v4) => crate::discovery::ask(SocketAddrV4::new(v4, ports.discovery), ASK)
            .ok()
            .flatten()
            .filter(|n| n.key_id != me.key_id && (port == 0 || n.port == port)),
        IpAddr::V6(_) => None,
    };
    if !crate::connect::is_local(ip) {
        return match asked {
            Some(n) => ForgeCheck::Found(n.port, n.name),
            None => ForgeCheck::None,
        };
    }

    // If user typed/pasted the HTTP port (8095), query `/api/connect/state` directly first.
    let mut http_me: Option<(u16, HttpConnectDevice)> = None;
    let try_http_port = if port == crate::DEFAULT_PORT {
        Some(port)
    } else if port == 0 {
        Some(crate::DEFAULT_PORT)
    } else {
        None
    };
    if let Some(hp) = try_http_port
        && asked.is_none()
        && port == crate::DEFAULT_PORT
        && let Some(info) = probe_http_state(base, hp)
    {
        http_me = Some((hp, info));
    }

    let flink_port = if let Some(n) = &asked {
        n.port
    } else if let Some((_, info)) = &http_me {
        if info.port != 0 {
            info.port
        } else {
            ports.flink
        }
    } else if port == 0 || port == crate::DEFAULT_PORT {
        ports.flink
    } else {
        port
    };

    let mut at = base;
    at.set_port(flink_port);
    let me_clone = me.clone();
    let hello = bounded(at, move |tcp| {
        introduce(&mut Conn::new(tcp, MAX_CONTROL_BODY, WAIT)?, &me_clone)
    });
    if let Ok(h) = hello {
        return ForgeCheck::Found(flink_port, h.name);
    }
    let first_err = hello.unwrap_err();

    // If default FLINK probe failed on a plain IP (or no port), check HTTP 8095 fallback to
    // discover a custom FLINK port or produce a clear diagnostic message.
    if http_me.is_none()
        && let Some(hp) = try_http_port
        && let Some(info) = probe_http_state(base, hp)
    {
        if info.key_id != me.key_id && info.port != 0 && info.port != flink_port {
            let mut alt = base;
            alt.set_port(info.port);
            let me_alt = me.clone();
            if let Ok(h) = bounded(alt, move |tcp| {
                introduce(&mut Conn::new(tcp, MAX_CONTROL_BODY, WAIT)?, &me_alt)
            }) {
                return ForgeCheck::Found(info.port, h.name);
            }
        }
        http_me = Some((hp, info));
    }

    if let Some((hp, info)) = http_me {
        let msg = if let Some(le) = info.listen_error {
            format!(
                "PS5 Dump Forge web UI answered at {ip}:{hp}, but Connect is not listening on \
                 the remote device: {le}"
            )
        } else {
            let hint = if is_perm_denied(&first_err) {
                " (a VPN or firewall is blocking local LAN access on this device)"
            } else {
                ""
            };
            format!(
                "PS5 Dump Forge web UI answered at {ip}:{hp}, but Connect port {flink_port} \
                 failed: {first_err}{hint}"
            )
        };
        return ForgeCheck::Err(io::Error::new(first_err.kind(), msg));
    }

    if is_perm_denied(&first_err) {
        return ForgeCheck::Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!(
                "cannot connect to {ip}:{flink_port}: {first_err} (if a VPN is active on this \
                 phone, bypass or pause it for local LAN)"
            ),
        ));
    }
    ForgeCheck::None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::net::{Ipv4Addr, TcpListener};

    fn me() -> Me {
        Me {
            key_id: "a".repeat(32),
            name: "Prober".into(),
            platform: "macos".into(),
            port: 9883,
        }
    }

    #[test]
    fn normalize_address_strips_qr_url() {
        assert_eq!(
            normalize_address("http://10.90.70.183:8095/#connect"),
            "10.90.70.183:8095"
        );
        assert_eq!(
            normalize_address("https://10.90.70.183/"),
            "10.90.70.183"
        );
        assert_eq!(normalize_address(" 10.90.70.183 "), "10.90.70.183");
    }

    #[test]
    fn discovers_http_fallback_error_when_flink_unreachable() {
        let http = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = http.local_addr().unwrap().port();
        let closed_flink = closed();
        let t = std::thread::spawn(move || {
            let (mut s, _) = http.accept().unwrap();
            let mut buf = [0u8; 512];
            let _ = s.read(&mut buf);
            let body = format!(
                "{{\"device\":{{\"key_id\":\"{}\",\"port\":{closed_flink},\"listen_error\":null}}}}",
                "b".repeat(32)
            );
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{body}",
                body.len()
            );
            let _ = s.write_all(resp.as_bytes());
        });
        let info = probe_http_state("127.0.0.1:0".parse().unwrap(), port).unwrap();
        assert_eq!(info.port, closed_flink);
        assert_eq!(info.listen_error, None);
        t.join().unwrap();
    }

    /// A port nothing listens on (TCP and UDP alike, as far as the test goes).
    fn closed() -> u16 {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    }

    fn none_but(ftp: u16, smb: u16, nfs: u16, flink: u16, discovery: u16) -> Ports {
        Ports {
            discovery,
            flink,
            smb,
            nfs,
            ftp,
        }
    }

    #[test]
    fn a_dripping_server_is_cut_off() {
        // One byte every 300 ms: no read ever times out, yet the probe ends on time.
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for mut s in l.incoming().flatten() {
                std::thread::spawn(move || {
                    while s.write_all(b"x").is_ok() {
                        std::thread::sleep(Duration::from_millis(300));
                    }
                });
            }
        });
        let none = none_but(closed(), closed(), closed(), closed(), closed());
        let start = std::time::Instant::now();
        assert!(probe_on(&format!("127.0.0.1:{port}"), &me(), &none).is_err());
        assert!(
            start.elapsed() < Duration::from_secs(5),
            "{:?}",
            start.elapsed()
        );
    }

    #[test]
    fn a_forge_by_its_hello_or_its_discovery_reply() {
        let dir = std::env::temp_dir().join(format!("forge-probe-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let c = crate::connect::Connect::start(&dir, 0).unwrap();
        let port = c.me().port;
        let none = none_but(closed(), closed(), closed(), closed(), closed());
        let p = probe_on(&format!("127.0.0.1:{port}"), &me(), &none).unwrap();
        assert_eq!(p.kind, Kind::Forge);
        assert_eq!(
            (p.port, p.name.as_deref()),
            (port, Some(c.me().name.as_str()))
        );
        // Asking itself: its Hello is refused, nothing else answers.
        assert!(probe_on(&format!("127.0.0.1:{port}"), c.me(), &none).is_err());

        // No port: the discovery reply names the FLINK port, whose Hello confirms the device.
        let mut node = crate::discovery::Node {
            key_id: "b".repeat(32),
            name: "Forge B".into(),
            platform: "ps5".into(),
            port,
        };
        let noop: crate::discovery::OnReply = std::sync::Arc::new(|_, _| {});
        let at = SocketAddrV4::new(Ipv4Addr::LOCALHOST, 0);
        let d = crate::discovery::Discovery::new_on(node.clone(), at, Some(vec![]), noop.clone());
        let udp = d.address().unwrap().port();
        let ports = none_but(closed(), closed(), closed(), closed(), udp);
        let p = probe_on("127.0.0.1", &me(), &ports).unwrap();
        assert_eq!((p.kind, p.port), (Kind::Forge, port));
        assert_eq!(p.name.as_deref(), Some(c.me().name.as_str()));
        assert_eq!(p.host, "127.0.0.1");
        // Another port given: the reply doesn't name it, and no Forge answers there.
        assert!(probe_on(&format!("127.0.0.1:{}", closed()), &me(), &ports).is_err());
        d.shutdown();
        // A reply naming a port no Forge listens on (its FLINK bind failed): not a Forge.
        node.port = closed();
        let d = crate::discovery::Discovery::new_on(node, at, Some(vec![]), noop);
        let ports = none_but(
            closed(),
            closed(),
            closed(),
            closed(),
            d.address().unwrap().port(),
        );
        assert!(probe_on("127.0.0.1", &me(), &ports).is_err());
        d.shutdown();
        c.shutdown();
        let _ = std::fs::remove_dir_all(&dir);
    }
}
