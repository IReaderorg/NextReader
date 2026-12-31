//! A root is the only saved repository. Child bytes are trusted only under
//! their exact parent declaration, never as independent subscriptions.
use super::{CatalogPage, Flight, INVALID, Index, NETWORK, RawHttpResponse, STALE, Saved};
use omnira_source_host::repository::{
    index_groups::{self, IndexGroup},
    releases,
};
use std::{
    collections::BTreeSet,
    sync::{Arc, atomic::Ordering},
};

#[derive(Clone)]
struct Page {
    url: String,
    bytes: Arc<[u8]>,
    ids: BTreeSet<String>,
}

#[derive(Clone, Default)]
pub(super) struct Groups {
    pub expected: usize,
    current: Vec<Page>,
    cached: Vec<Page>,
}

impl Groups {
    pub fn snapshot(&self) -> Vec<(String, Arc<[u8]>)> {
        self.current
            .iter()
            .map(|page| (page.url.clone(), Arc::clone(&page.bytes)))
            .collect()
    }

    pub fn restore(
        expected: usize,
        pages: Vec<(String, Vec<u8>)>,
        primary: &str,
    ) -> Result<Self, String> {
        let mut current = Vec::with_capacity(pages.len());
        for (url, bytes) in pages {
            let page_ids = ids(&bytes, primary)?;
            current.push(Page {
                url,
                ids: page_ids,
                bytes: bytes.into(),
            });
        }
        Ok(Self {
            expected,
            current,
            cached: Vec::new(),
        })
    }

    pub fn partial(&self) -> bool {
        self.current.len() != self.expected
    }

    pub fn pages(&self) -> impl Iterator<Item = CatalogPage<'_>> {
        self.current
            .iter()
            .chain(&self.cached)
            .enumerate()
            .map(|(i, page)| CatalogPage {
                raw: &page.bytes,
                child_url: Some(&page.url),
                cached_only: i >= self.current.len(),
            })
    }

    pub fn protected(&self) -> Result<Vec<Vec<String>>, String> {
        if self.partial() {
            return Err(STALE.into());
        }
        Ok(self
            .current
            .iter()
            .map(|page| page.ids.iter().cloned().collect())
            .collect())
    }

    pub fn load(
        saved: &Saved,
        root: &[u8],
        previous: Option<&Index>,
        flight: &Flight,
        mut send: impl FnMut(&str) -> Result<RawHttpResponse, String>,
    ) -> Result<Self, String> {
        let declared = index_groups::declared(root)?;
        if declared.is_empty() {
            return Ok(Self::default());
        }
        let mut seen: BTreeSet<_> = ids(root, &saved.url)?
            .into_iter()
            .map(|id| id.to_ascii_lowercase())
            .collect();
        let parent = saved.policy.mirror_url.as_deref().unwrap_or(&saved.url);
        let mut groups = Self {
            expected: declared.len(),
            ..Self::default()
        };
        for descriptor in declared {
            if flight.cancelled.load(Ordering::Acquire) {
                return Err(STALE.into());
            }
            // Validate both the registered address and the transport mirror.
            let original = descriptor.url(&saved.url)?;
            let target = if parent == saved.url {
                original.clone()
            } else {
                descriptor.url(parent)?
            };
            let old = previous.and_then(|index| {
                index
                    .groups
                    .current
                    .iter()
                    .chain(&index.groups.cached)
                    .find(|page| page.url == original)
            });
            let next = read_page(&descriptor, old, &saved.url, || send(&target)).and_then(|page| {
                if page
                    .ids
                    .iter()
                    .any(|id| seen.contains(&id.to_ascii_lowercase()))
                {
                    return Err(INVALID.into());
                }
                Ok(page)
            });
            if flight.cancelled.load(Ordering::Acquire) {
                return Err(STALE.into());
            }
            match next {
                Ok(page) => {
                    seen.extend(page.ids.iter().map(|id| id.to_ascii_lowercase()));
                    groups.current.push(page);
                }
                Err(error) if saved.policy.public_key.is_some() => return Err(error),
                Err(_) => {
                    if let Some(page) = old {
                        groups.cached.push(page.clone());
                    }
                }
            }
        }
        Ok(groups)
    }
}

fn ids(raw: &[u8], primary: &str) -> Result<BTreeSet<String>, String> {
    Ok(releases::parse(raw, primary)?
        .rows
        .into_iter()
        .map(|row| row.entry.id)
        .collect())
}

fn read_page(
    declaration: &IndexGroup,
    old: Option<&Page>,
    primary: &str,
    get: impl FnOnce() -> Result<RawHttpResponse, String>,
) -> Result<Page, String> {
    if let Some(page) = old
        && declaration.check(&page.bytes).is_ok()
    {
        return Ok(page.clone());
    }
    let response = get()?;
    if response.status != 200 {
        return Err(NETWORK.into());
    }
    declaration.check(&response.body)?;
    Ok(Page {
        url: declaration.url(primary)?,
        ids: ids(&response.body, primary)?,
        bytes: response.body.into(),
    })
}
