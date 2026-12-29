use super::{
    DENIED, Deserialize, INVALID, LIMIT, NetworkPolicy, RepositoryPolicy, STALE, STORAGE,
    Serialize, SourceContext, SourceInstaller, WasmSourceHost, WasmVerification, address,
    channel_level, fetch, hex, icons, is_valid_source_id, primary, random, source_guard,
    source_write_guard,
};
use crate::data::ownership;
use std::{
    collections::HashSet,
    fs::OpenOptions,
    io::{ErrorKind, Read, Write},
    path::Path,
};

const FILE: &str = "repository-policies-v1.json";
const MAX_BYTES: u64 = 2 * 1024 * 1024;

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Saved {
    pub url: String,
    pub policy: RepositoryPolicy,
    pub sequence: Option<i64>,
    pub digest: Option<String>,
    protected: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    protected_groups: Vec<Vec<String>>,
}

impl Saved {
    fn new(url: &str) -> Self {
        Self {
            url: url.to_string(),
            policy: RepositoryPolicy {
                revision: String::new(),
                channel: "stable".into(),
                public_key: None,
                mirror_url: None,
                packages: Vec::new(),
            },
            sequence: None,
            digest: None,
            protected: Vec::new(),
            protected_groups: Vec::new(),
        }
    }

    pub fn managed(&self) -> bool {
        self.policy.public_key.is_some()
            || self.policy.channel != "stable"
            || !self.policy.packages.is_empty()
    }

    fn validate(&self) -> Result<(), String> {
        let policy = &self.policy;
        if primary(&self.url)? != self.url
            || channel_level(&policy.channel).is_none()
            || hex::<32>(&policy.revision).is_none()
            || policy
                .public_key
                .as_deref()
                .is_some_and(|key| hex::<32>(key).is_none())
            || policy.packages.len() > 500
            || self.protected.len() > 500
            || self.protected.iter().any(|id| !is_valid_source_id(id))
            || self.protected_groups.len()
                > omnira_source_host::repository::index_groups::MAX_CHILDREN
            || self
                .protected_groups
                .iter()
                .any(|group| group.len() > 500 || group.iter().any(|id| !is_valid_source_id(id)))
            || self.sequence.is_some() != self.digest.is_some()
            || self.sequence.is_some_and(|n| n <= 0)
            || self
                .digest
                .as_deref()
                .is_some_and(|s| hex::<32>(s).is_none())
        {
            return Err(INVALID.into());
        }
        if let Some(mirror) = &policy.mirror_url
            && (policy.public_key.is_none() || primary(mirror)? != *mirror || mirror == &self.url)
        {
            return Err(DENIED.into());
        }
        let mut ids = HashSet::new();
        for item in &policy.packages {
            if !is_valid_source_id(&item.id)
                || !ids.insert(item.id.to_ascii_lowercase())
                || !matches!(item.updates.as_str(), "review" | "hold")
                || item
                    .channel
                    .as_deref()
                    .is_some_and(|value| channel_level(value).is_none())
            {
                return Err(INVALID.into());
            }
        }
        Ok(())
    }

    fn covers(&self, id: &str) -> bool {
        self.protected
            .iter()
            .chain(self.protected_groups.iter().flatten())
            .any(|s| s.eq_ignore_ascii_case(id))
            || self
                .policy
                .packages
                .iter()
                .any(|pref| pref.id.eq_ignore_ascii_case(id))
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Profiles {
    version: u32,
    rows: Vec<Saved>,
}

impl Profiles {
    fn read(dir: &str) -> Result<Self, String> {
        let file =
            match ownership::open_single(&Path::new(dir).join(FILE), OpenOptions::new().read(true))
            {
                Ok(file) => file,
                Err(error) if error.kind() == ErrorKind::NotFound => {
                    return Ok(Self {
                        version: 1,
                        rows: vec![],
                    });
                }
                Err(_) => return Err(STORAGE.into()),
            };
        let mut bytes = vec![];
        file.take(MAX_BYTES + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| STORAGE)?;
        if bytes.len() as u64 > MAX_BYTES {
            return Err(LIMIT.into());
        }
        let profiles: Self = serde_json::from_slice(&bytes).map_err(|_| STORAGE)?;
        profiles.validate()?;
        Ok(profiles)
    }

    fn validate(&self) -> Result<(), String> {
        if self.version != 1 || self.rows.len() > 64 {
            return Err(LIMIT.into());
        }
        let mut addresses = HashSet::new();
        for row in &self.rows {
            row.validate()?;
            if !addresses.insert(&row.url)
                || row
                    .policy
                    .mirror_url
                    .as_ref()
                    .is_some_and(|url| !addresses.insert(url))
            {
                return Err(DENIED.into());
            }
        }
        Ok(())
    }

    fn write(&self, dir: &str) -> Result<(), String> {
        self.validate()?;
        let root = Path::new(dir);
        let meta = root.symlink_metadata().map_err(|_| STORAGE)?;
        if !meta.is_dir() || ownership::link(&meta) {
            return Err(STORAGE.into());
        }
        let bytes = serde_json::to_vec(self).map_err(|_| STORAGE)?;
        if bytes.len() as u64 > MAX_BYTES {
            return Err(LIMIT.into());
        }
        let mut temp = tempfile::NamedTempFile::new_in(root).map_err(|_| STORAGE)?;
        temp.write_all(&bytes).map_err(|_| STORAGE)?;
        temp.as_file().sync_all().map_err(|_| STORAGE)?;
        temp.persist(root.join(FILE)).map_err(|_| STORAGE)?;
        Ok(())
    }
}

fn registered(dir: &str, url: &str) -> Result<(), String> {
    if SourceInstaller::new(dir)
        .list_repositories()
        .map_err(|_| STORAGE)?
        .iter()
        .any(|s| s == url)
    {
        Ok(())
    } else {
        Err(DENIED.into())
    }
}

pub(super) fn load(dir: &str, url: &str) -> Result<Saved, String> {
    let profiles = Profiles::read(dir)?;
    let endpoint = url.split_once('?').map_or(url, |(path, _)| path);
    if profiles.rows.iter().any(|row| {
        row.policy.mirror_url.as_deref() == Some(endpoint)
            || (row.managed() && row.url == endpoint && url != endpoint)
    }) {
        return Err(DENIED.into());
    }
    if let Some(saved) = profiles.rows.into_iter().find(|row| row.url == url) {
        if saved.managed() {
            registered(dir, url)?;
        }
        Ok(saved)
    } else {
        Ok(Saved::new(url))
    }
}

pub fn policy(dir: &str, url: &str) -> Result<RepositoryPolicy, String> {
    let _guard = source_guard();
    let primary = primary(url)?;
    let rows = Profiles::read(dir)?.rows;
    Ok(rows
        .into_iter()
        .find(|row| row.url == primary)
        .unwrap_or_else(|| Saved::new(&primary))
        .policy)
}

pub fn configure(
    dir: &str,
    url: &str,
    mut policy: RepositoryPolicy,
    approved: bool,
) -> Result<RepositoryPolicy, String> {
    if !approved {
        return Err(DENIED.into());
    }
    let url = primary(url)?;
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    let saved_urls = installer.list_repositories().map_err(|_| STORAGE)?;
    let mut profiles = Profiles::read(dir)?;
    let mut saved = profiles
        .rows
        .iter()
        .find(|s| s.url == url)
        .cloned()
        .unwrap_or_else(|| Saved::new(&url));
    if saved.policy.revision != policy.revision {
        return Err(STALE.into());
    }
    if let Some(mirror) = &mut policy.mirror_url {
        *mirror = primary(mirror)?;
        if saved_urls.contains(mirror) {
            return Err(DENIED.into());
        }
    }
    if let Some(key) = &mut policy.public_key {
        key.make_ascii_lowercase();
    } else {
        saved.protected.clear();
        saved.protected_groups.clear();
    }
    policy.revision = random()?;
    saved.policy = policy.clone();
    profiles.rows.retain(|row| row.url != url);
    profiles.rows.push(saved);
    profiles.validate()?;
    // Approving a profile policy is also an explicit local registration.
    // Never edit a pre-existing registration when persistence fails.
    let new = !saved_urls.contains(&url);
    if new {
        installer.add_repository(&url).map_err(|_| STORAGE)?;
    }
    if let Err(error) = profiles.write(dir) {
        if new {
            let _ = installer.remove_repository(&url);
        }
        return Err(error);
    }
    fetch::revoke(dir, &url);
    icons::revoke(dir, &url);
    Ok(policy)
}

/// Called under the source write guard. Removing and re-adding a repository
/// cannot silently unpin it, forget its signed sequence or revive a receipt.
pub fn removed(dir: &str, url: &str) -> Result<(), String> {
    let url = address(url)?;
    fetch::revoke(dir, &url);
    let mut profiles = Profiles::read(dir)?;
    if let Some(saved) = profiles.rows.iter_mut().find(|s| s.url == url) {
        saved.policy.revision = random()?;
        profiles.write(dir)?;
    }
    Ok(())
}

/// Only after verifying a detached signature over the exact index bytes.
pub(super) fn accept(
    dir: &str,
    saved: &Saved,
    sequence: i64,
    digest: &str,
    protected: Vec<String>,
    protected_groups: Vec<Vec<String>>,
) -> Result<(), String> {
    let mut profiles = Profiles::read(dir)?;
    let row = profiles
        .rows
        .iter_mut()
        .find(|s| s.url == saved.url)
        .ok_or(STALE)?;
    if row.policy != saved.policy
        || row.sequence.is_some_and(|old| {
            sequence < old || (sequence == old && row.digest.as_deref() != Some(digest))
        })
    {
        return Err(STALE.into());
    }
    if row.sequence != Some(sequence)
        || row.protected != protected
        || row.protected_groups != protected_groups
    {
        row.sequence = Some(sequence);
        row.digest = Some(digest.to_owned());
        row.protected = protected;
        row.protected_groups = protected_groups;
        profiles.write(dir)?;
    }
    Ok(())
}

// Neither omitting the repository field nor using a second repository can
// replace an installation protected by a different signed/held policy.
pub(super) fn check_owner(dir: &str, requested: Option<&str>, id: &str) -> Result<(), String> {
    check_owners(dir, requested, std::iter::once(id))
}

pub(super) fn check_owners<'a>(
    dir: &str,
    requested: Option<&str>,
    ids: impl Iterator<Item = &'a str>,
) -> Result<(), String> {
    let profiles = Profiles::read(dir)?;
    let other: Vec<_> = profiles
        .rows
        .iter()
        .filter(|s| s.managed() && Some(s.url.as_str()) != requested)
        .collect();
    if other.is_empty() {
        return Ok(());
    }
    let installed = SourceInstaller::new(dir)
        .list_sources()
        .map_err(|_| STORAGE)?;
    for id in ids {
        if installed.iter().any(|row| {
            row.id.eq_ignore_ascii_case(id)
                && other
                    .iter()
                    .any(|s| row.repository_url.as_ref() == Some(&s.url))
        }) {
            return Err(DENIED.into());
        }
        let trusted = profiles.rows.iter().any(|s| {
            Some(s.url.as_str()) == requested && s.policy.public_key.is_some() && s.covers(id)
        });
        if !trusted && other.iter().any(|s| s.covers(id)) {
            return Err(DENIED.into());
        }
    }
    Ok(())
}

pub fn allow_legacy(
    dir: &str,
    repo: Option<&str>,
    wasm_url: &str,
    verification: WasmVerification<'_>,
) -> Result<(), String> {
    let profiles = Profiles::read(dir)?;
    if !profiles.rows.iter().any(Saved::managed) {
        return Ok(());
    }
    let repo = repo.map(address).transpose()?;
    let endpoint = repo
        .as_deref()
        .map(|s| s.split_once('?').map_or(s, |(path, _)| path));
    let _ = address(wasm_url)?;
    for saved in profiles.rows.iter().filter(|s| s.managed()) {
        if endpoint == Some(saved.url.as_str())
            || (endpoint.is_some() && endpoint == saved.policy.mirror_url.as_deref())
        {
            return Err(DENIED.into());
        }
    }
    match verification {
        WasmVerification::Repository { source_id, .. } => check_owner(dir, None, source_id),
        // The manifest ID is available only after reading verified bytes.
        // The install owner calls allow_local under its write guard.
        WasmVerification::Digest(_) => Ok(()),
    }
}

pub fn allow_local(dir: &str, runtime: &WasmSourceHost, wasm: &[u8]) -> Result<(), String> {
    if !Profiles::read(dir)?.rows.iter().any(Saved::managed) {
        return Ok(());
    }
    let ctx = SourceContext::new(NetworkPolicy::strict(vec![]));
    let id = runtime
        .inspect_media(wasm, &ctx)
        .map_err(|_| INVALID)?
        .manifest
        .id;
    check_owner(dir, None, &id)
}
