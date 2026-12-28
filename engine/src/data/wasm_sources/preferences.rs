use super::{
    NetworkPolicy, SourceContext, SourceInstaller, WasmSourceSelection, host, playback_services,
    sha256_hex, source_guard, source_write_guard,
};
use crate::domain::source_preferences::{
    SourcePreference, SourcePreferenceChoice, SourcePreferences,
};
use omnira_source_host::{
    capabilities::PLAYBACK_SERVICES,
    preferences::{INVALID, Schema},
};
use std::collections::BTreeMap;
use std::sync::Arc;

const STALE: &str = "source.preference.stale";
const UNAVAILABLE: &str = "source.preference.unavailable";

struct Stored {
    schema: Arc<Schema>,
    data: BTreeMap<String, String>,
    services: Option<Vec<playback_services::Service>>,
}

impl Stored {
    fn open(
        installer: &SourceInstaller,
        dir: &str,
        selection: &WasmSourceSelection,
    ) -> Result<Option<Self>, String> {
        let id = &selection.source_id;
        installer
            .installed_source_bounded(id, 8 * 1024 * 1024)
            .map_err(|_| STALE)?
            .filter(|m| {
                m.enabled
                    && m.sha256 == selection.expected_sha256
                    && m.approved_origins == selection.expected_origins
                    && m.cover_origins == selection.expected_cover_origins
            })
            .ok_or(STALE)?;
        let wasm = installer.read_wasm(id).map_err(|_| STALE)?;
        let ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
        let runtime = host().for_source(id)?;
        let Some(schema) = runtime.preferences(&wasm, &ctx)? else {
            return Ok(None);
        };
        // A schema is returned only for negotiated source.preferences.
        // Never derive playback support from a field name, value or default.
        let (review, features) = runtime.inspect_contract(&wasm, &ctx)?;
        if review.manifest.id != id.as_str() {
            return Err(STALE.into());
        }
        let data = installer.checked_settings(id).map_err(|_| UNAVAILABLE)?;
        let services = if features
            .enabled
            .iter()
            .any(|feature| feature.id == PLAYBACK_SERVICES && feature.version == 1)
        {
            Some(playback_services::configured(&data, dir, selection))
        } else {
            None
        };
        Ok(Some(Self {
            schema,
            data,
            services,
        }))
    }

    fn revision(&self, dir: &str, selection: &WasmSourceSelection) -> Result<String, String> {
        if self.services.is_some() {
            // A review opened against another profile or grant set cannot
            // authorize an edit, even when both sets of controls are blank.
            let stamp = (
                "playback/v1",
                dir,
                selection,
                self.schema.version,
                &self.data,
            );
            return Ok(sha256_hex(
                &serde_json::to_vec(&stamp).map_err(|_| INVALID)?,
            ));
        }
        let stamp = (
            &selection.source_id,
            &selection.expected_sha256,
            self.schema.version,
            &self.data,
        );
        Ok(sha256_hex(
            &serde_json::to_vec(&stamp).map_err(|_| INVALID)?,
        ))
    }

    fn view(
        &self,
        dir: &str,
        selection: &WasmSourceSelection,
    ) -> Result<SourcePreferences, String> {
        let values = self.schema.fields(&self.data);
        let mut items: Vec<_> = self
            .schema
            .items
            .iter()
            .zip(values)
            .map(|(item, (values, visible))| {
                let origin = item
                    .origin
                    .as_ref()
                    .filter(|address| selection.expected_origins.contains(address))
                    .cloned();
                SourcePreference {
                    key: item.key.clone(),
                    kind: item.kind.clone(),
                    label: item.label.clone(),
                    hint: item.hint.clone(),
                    values,
                    choices: item
                        .choices
                        .iter()
                        .map(|choice| SourcePreferenceChoice {
                            key: choice.key.clone(),
                            label: choice.label.clone(),
                        })
                        .collect(),
                    min: item.min,
                    max: item.max,
                    step: item.step,
                    limit: item.limit,
                    required_value: item.required,
                    visible,
                    origin,
                }
            })
            .collect();
        if let Some(services) = &self.services {
            playback_services::append_fields(&mut items, services);
        }
        Ok(SourcePreferences {
            version: self.schema.version,
            revision: self.revision(dir, selection)?,
            items,
        })
    }
}

/// Called under the caller's source guard. An old UI may still have the raw
/// settings page open after a source gained a versioned preferences schema.
pub(super) fn legacy(
    installer: &SourceInstaller,
    id: &str,
) -> Result<BTreeMap<String, String>, String> {
    let source = installer
        .installed_source_bounded(id, 8 * 1024 * 1024)
        .map_err(|_| UNAVAILABLE)?
        .ok_or(STALE)?;
    let wasm = installer.read_wasm(id).map_err(|_| STALE)?;
    if sha256_hex(&wasm) != source.sha256 {
        return Err(STALE.into());
    }
    let ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    if host().for_source(id)?.preferences(&wasm, &ctx)?.is_some() {
        return Err(STALE.into());
    }
    installer
        .checked_settings(id)
        .map_err(|_| UNAVAILABLE.into())
}

pub fn read(
    dir: &str,
    selection: &WasmSourceSelection,
) -> Result<Option<SourcePreferences>, String> {
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    Stored::open(&installer, dir, selection)?
        .map(|s| s.view(dir, selection))
        .transpose()
}

pub fn edit(
    dir: &str,
    selection: &WasmSourceSelection,
    revision: &str,
    key: &str,
    values: Vec<String>,
) -> Result<SourcePreferences, String> {
    if values.len() > 64 || values.iter().any(|s| s.len() > 4096) {
        return Err(INVALID.into());
    }
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    let mut stored = Stored::open(&installer, dir, selection)?.ok_or(STALE)?;
    if stored.revision(dir, selection)? != revision {
        return Err(STALE.into());
    }
    if omnira_source_host::preferences::reserved(key) {
        let services = stored.services.as_mut().ok_or(INVALID)?;
        playback_services::edit(&mut stored.data, dir, selection, services, key, &values)?;
    } else {
        stored.schema.edit(&mut stored.data, key, &values)?;
    }
    let snapshot = stored.view(dir, selection)?;
    if snapshot.revision != revision {
        // Never publish a map that checked_settings would reject on reopen.
        if serde_json::to_vec(&stored.data).map_err(|_| INVALID)?.len() > 4 * 1024 * 1024 {
            return Err("source.limit".into());
        }
        installer
            .save_settings(&selection.source_id, &stored.data)
            .map_err(|_| UNAVAILABLE)?;
        super::access::revoke(dir, Some(&selection.source_id));
        super::cover_preview::invalidate(dir, &selection.source_id);
    }
    Ok(snapshot)
}
