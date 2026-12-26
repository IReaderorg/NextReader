//! Only the MediaRenderer AVTransport service in an explicitly supplied
//! description. No broadcast discovery, subscriptions or arbitrary actions.
use super::{EXPIRED, INVALID, PERMISSION, UNSUPPORTED};
use roxmltree::{Document, Node, ParsingOptions};
use std::net::{Ipv4Addr, SocketAddrV4};
use url::Url;

mod wire;

const DEVICE: &str = "urn:schemas-upnp-org:device-1-0";
const TRANSPORT: &str = "urn:schemas-upnp-org:service:AVTransport:";
const RENDERER: &str = "urn:schemas-upnp-org:device:MediaRenderer:";
const SOAP: &str = "http://schemas.xmlsoap.org/soap/envelope/";

pub(super) struct Renderer {
    pub local: Ipv4Addr,
    address: SocketAddrV4,
    control: String,
    service: String,
}

fn xml(text: &str) -> Result<Document<'_>, String> {
    Document::parse_with_options(
        text,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit: 2048,
            ..Default::default()
        },
    )
    .map_err(|_| INVALID.into())
}

fn optional<'a, 'b>(parent: Node<'a, 'b>, name: &str) -> Result<Option<Node<'a, 'b>>, String> {
    let mut nodes = parent
        .children()
        .filter(|n| n.is_element() && n.tag_name().name() == name);
    let first = nodes.next();
    if nodes.next().is_some() {
        return Err(INVALID.into());
    }
    Ok(first)
}

fn child<'a, 'b>(parent: Node<'a, 'b>, name: &str) -> Result<Node<'a, 'b>, String> {
    optional(parent, name)?.ok_or_else(|| INVALID.into())
}

fn text<'a, 'b>(parent: Node<'a, 'b>, name: &str) -> Result<&'a str, String> {
    let node = child(parent, name)?;
    if node.children().count() != 1 {
        return Err(INVALID.into());
    }
    node.text().map(str::trim).ok_or_else(|| INVALID.into())
}

fn path(raw: &str) -> bool {
    raw.len() <= 512
        && !raw.contains("//")
        && raw
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'/' | b'-' | b'_' | b'.' | b'~'))
        && !raw.split('/').any(|s| matches!(s, "." | ".."))
}

fn endpoint(raw: &str) -> Result<(Url, SocketAddrV4), String> {
    let (authority, route) = raw
        .strip_prefix("http://")
        .and_then(|s| s.split_once('/'))
        .ok_or(PERMISSION)?;
    if authority.len() > 21 || !path(route) || route.starts_with('/') {
        return Err(PERMISSION.into());
    }
    let (host, port) = match authority.split_once(':') {
        Some((host, value)) => {
            let port = value.parse::<u16>().map_err(|_| PERMISSION)?;
            if (port != 80 && port < 1024) || value != port.to_string() {
                return Err(PERMISSION.into());
            }
            (host, port)
        }
        None => (authority, 80),
    };
    let ip = host.parse::<Ipv4Addr>().map_err(|_| PERMISSION)?;
    if host != ip.to_string() || !ip.is_private() || matches!(ip.octets()[3], 0 | 255) {
        return Err(PERMISSION.into());
    }
    Ok((
        Url::parse(raw).map_err(|_| INVALID)?,
        SocketAddrV4::new(ip, port),
    ))
}

fn linked(base: &Url, raw: &str) -> Result<Url, String> {
    let target = if raw.starts_with("http://") {
        endpoint(raw)?.0
    } else if !raw.is_empty() && path(raw) {
        base.join(raw).map_err(|_| INVALID)?
    } else {
        return Err(PERMISSION.into());
    };
    if target.origin() != base.origin() || !path(target.path()) {
        return Err(PERMISSION.into());
    }
    Ok(target)
}

fn version(value: &str, prefix: &str) -> bool {
    matches!(value.strip_prefix(prefix), Some("1" | "2" | "3"))
}

impl Renderer {
    pub fn connect(raw: &str) -> Result<Self, String> {
        if raw.len() > 560 {
            return Err(INVALID.into());
        }
        let (url, address) = endpoint(raw)?;
        if !url.path().to_ascii_lowercase().ends_with(".xml") {
            return Err(PERMISSION.into());
        }
        let (local, description) = wire::description(address, url.path())?;
        let doc = xml(&description)?;
        let root = doc.root_element();
        if !root.has_tag_name((DEVICE, "root")) {
            return Err(UNSUPPORTED.into());
        }
        let base = if let Some(node) = optional(root, "URLBase")? {
            linked(&url, node.text().ok_or(INVALID)?.trim())?
        } else {
            url
        };
        let device = child(root, "device")?;
        if !version(text(device, "deviceType")?, RENDERER) {
            return Err(UNSUPPORTED.into());
        }
        let mut selected = None;
        for node in child(device, "serviceList")?
            .children()
            .filter(|n| n.has_tag_name((DEVICE, "service")))
        {
            let service = text(node, "serviceType")?;
            if !version(service, TRANSPORT) {
                continue;
            }
            if selected.is_some() {
                return Err(INVALID.into());
            }
            let target = linked(&base, text(node, "controlURL")?)?;
            let control = target.path().to_owned();
            let route = control.to_ascii_lowercase();
            let service_path = route.strip_suffix("/control").unwrap_or(&route);
            if !matches!(
                service_path.rsplit('/').next(),
                Some("avtransport" | "avtransport1" | "avtransport2" | "avtransport3")
            ) {
                return Err(PERMISSION.into());
            }
            selected = Some(Self {
                local,
                address,
                control,
                service: service.to_owned(),
            });
        }
        selected.ok_or_else(|| UNSUPPORTED.into())
    }

    pub fn peer(&self) -> Ipv4Addr {
        *self.address.ip()
    }

    fn action(&self, name: &'static str, arguments: &str) -> Result<String, String> {
        let service = &self.service;
        let body = format!(
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>\
             <s:Envelope xmlns:s=\"{SOAP}\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
             <s:Body><u:{name} xmlns:u=\"{service}\"><InstanceID>0</InstanceID>{arguments}\
             </u:{name}></s:Body></s:Envelope>"
        );
        let response = wire::command(self, name, &body)?;
        let doc = xml(&response)?;
        let envelope = doc.root_element();
        let body = child(envelope, "Body")?;
        let result = child(body, &format!("{name}Response"))?;
        if !envelope.has_tag_name((SOAP, "Envelope"))
            || body.tag_name().namespace() != Some(SOAP)
            || result.tag_name().namespace() != Some(service.as_str())
            || body.children().filter(Node::is_element).count() != 1
        {
            return Err(UNSUPPORTED.into());
        }
        if name == "GetMediaInfo" {
            return Ok(text(result, "CurrentURI")?.to_owned());
        }
        Ok(String::new())
    }

    pub fn select(&self, uri: &str) -> Result<(), String> {
        // This address is minted by the fixed-interface listener in Rust.
        // No provider/user metadata is sent in the XML.
        if uri.contains(['<', '>', '&', '"', '\'']) {
            return Err(INVALID.into());
        }
        self.action(
            "SetAVTransportURI",
            &format!("<CurrentURI>{uri}</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>"),
        )
        .map(drop)
    }

    pub fn ensure_selected(&self, uri: &str) -> Result<(), String> {
        if self.action("GetMediaInfo", "")? == uri {
            Ok(())
        } else {
            Err(EXPIRED.into())
        }
    }

    pub fn play(&self) -> Result<(), String> {
        self.action("Play", "<Speed>1</Speed>").map(drop)
    }

    pub fn pause(&self) -> Result<(), String> {
        self.action("Pause", "").map(drop)
    }

    pub fn stop(&self) -> Result<(), String> {
        self.action("Stop", "").map(drop)
    }

    pub fn seek(&self, position_ms: u32) -> Result<(), String> {
        let seconds = position_ms / 1000;
        let target = format!(
            "{:02}:{:02}:{:02}",
            seconds / 3600,
            seconds / 60 % 60,
            seconds % 60
        );
        self.action(
            "Seek",
            &format!("<Unit>REL_TIME</Unit><Target>{target}</Target>"),
        )
        .map(drop)
    }
}
