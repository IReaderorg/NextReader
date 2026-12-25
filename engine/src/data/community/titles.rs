//! IReader title ownership. A title can be earned independently of the shop.
//! Only the optional atomic purchase RPC may debit the account.
use super::{
    remote::{self, Select},
    *,
};
use crate::domain::{
    community::{OwnedTitle, TitleShelf},
    hex_digest,
};
use sha2::{Digest, Sha256};
use std::sync::atomic::{AtomicBool, Ordering};

#[cfg(test)]
mod tests;

const MAX_TITLES: usize = 128;
static WRITING: AtomicBool = AtomicBool::new(false);

// Overlapping confirmations must not interleave the legacy two-step equip.
struct Edit;
impl Edit {
    fn claim() -> Result<Self> {
        WRITING
            .compare_exchange(false, true, Ordering::Acquire, Ordering::Relaxed)
            .map(|_| Self)
            .map_err(|_| BUSY.into())
    }
}
impl Drop for Edit {
    fn drop(&mut self) {
        WRITING.store(false, Ordering::Release);
    }
}

fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 160
        && id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_' | b'.' | b':'))
}

fn decode(user: &str, rows: Vec<Value>) -> Result<Vec<OwnedTitle>> {
    if rows.len() > MAX_TITLES {
        return Err(LIMIT.into());
    }
    let mut owned = Vec::with_capacity(rows.len());
    for row in rows {
        if field(&row, "user_id") != Some(user) {
            return Err(INVALID.into());
        }
        let id = field(&row, "title_id")
            .filter(|id| valid_id(id))
            .ok_or(INVALID)?;
        let name = field(&row, "title_name").ok_or(INVALID)?;
        let rarity = field(&row, "rarity").ok_or(INVALID)?;
        if name.len() > 512
            || name.trim().is_empty()
            || name.chars().any(char::is_control)
            || !valid_id(rarity)
        {
            return Err(INVALID.into());
        }
        let active = match row.get("is_active") {
            Some(Value::Bool(value)) => *value,
            Some(Value::Null) => false,
            _ => return Err(INVALID.into()),
        };
        owned.push(OwnedTitle {
            id: id.to_owned(),
            name: name.to_owned(),
            rarity: rarity.to_owned(),
            active,
        });
    }
    owned.sort_unstable_by(|a, b| a.id.cmp(&b.id));
    if owned.windows(2).any(|pair| pair[0].id == pair[1].id)
        || owned.iter().filter(|item| item.active).count() > 1
    {
        return Err("community.conflict".into());
    }
    Ok(owned)
}

fn title_rows(client: &Client<'_>, active_only: bool) -> Result<Vec<OwnedTitle>> {
    let user = client.user()?;
    let query = Select::new(remote::USER_TITLES)
        .fields("user_id,title_id,title_name,rarity,is_active")
        .eq("user_id", user);
    let query = if active_only {
        query.eq("is_active", "true").limit(2)
    } else {
        query.order("title_id.asc").limit(MAX_TITLES + 1)
    };
    decode(user, query.load(client)?)
}

fn ownership(client: &Client<'_>) -> Result<Vec<OwnedTitle>> {
    title_rows(client, false)
}

pub(super) fn equipped(client: &Client<'_>, legacy: Option<&str>) -> Result<(String, String)> {
    display_title(title_rows(client, true), legacy)
}

fn display_title(rows: Result<Vec<OwnedTitle>>, legacy: Option<&str>) -> Result<(String, String)> {
    match rows {
        Ok(items) => Ok(items
            .into_iter()
            .find(|item| item.active)
            .map(|item| (item.id, item.name))
            .unwrap_or_default()),
        // IReader updates user_titles alone. Only projects without that table
        // can use the legacy users field, never an empty or ambiguous result.
        Err(error) if error == ABSENT => {
            let Some(id) = legacy.filter(|id| valid_id(id)) else {
                return Ok(Default::default());
            };
            let name = id
                .strip_prefix("title_")
                .unwrap_or(id)
                .split('_')
                .filter(|word| !word.is_empty())
                .map(|word| word[..1].to_ascii_uppercase() + &word[1..])
                .collect::<Vec<_>>()
                .join(" ");
            Ok((id.into(), name))
        }
        Err(error) if matches!(error.as_str(), STALE | STORAGE | SIGNED_OUT) => Err(error),
        Err(_) => Ok(Default::default()),
    }
}

fn scope(
    user: &str,
    origin: &str,
    revision: i64,
    owned: &[OwnedTitle],
    enabled: bool,
) -> Result<String> {
    let bytes =
        serde_json::to_vec(&(user, origin, revision, owned, enabled)).map_err(|_| INVALID)?;
    Ok(hex_digest(
        &Sha256::new()
            .chain_update(b"nextreader/title-shelf/v1\0")
            .chain_update(bytes)
            .finalize(),
    ))
}

fn supported(value: &Value, user: &str) -> bool {
    value["version"].as_i64() == Some(1) && field(value, "user_id") == Some(user)
}

fn shelf(client: &Client<'_>) -> Result<TitleShelf> {
    let owned = ownership(client)?;
    let user = client.user()?;
    let purchase_enabled = client
        .rpc(
            remote::TITLE_PURCHASE,
            json!({"p_title_id":"","p_cost":0,"p_confirm":false}),
        )
        .is_ok_and(|value| supported(&value, user));
    // A project lacking the helper still supports IReader title selection.
    client.current()?;
    let origin = &client.endpoint(Role::Auth, false)?.url;
    let scope = scope(
        user,
        origin,
        client.config.revision,
        &owned,
        purchase_enabled,
    )?;
    Ok(TitleShelf {
        owned,
        purchase_enabled,
        scope,
    })
}

pub fn titles(db: &str) -> Result<TitleShelf> {
    shelf(&Client::signed(db, Role::Auth)?)
}

fn reviewed(client: &Client<'_>, expected: &str) -> Result<TitleShelf> {
    let fresh = shelf(client)?;
    if fresh.scope != expected {
        return Err(STALE.into());
    }
    Ok(fresh)
}

fn patch(client: &Client<'_>, title: &str, active: bool) -> Result<()> {
    let owner = client.user()?;
    let reply = client.patch_title(title, active).map_err(|_| PARTIAL)?;
    let Some([row]) = reply.as_array().map(Vec::as_slice) else {
        return Err(PARTIAL.into());
    };
    if field(row, "user_id") != Some(owner)
        || field(row, "title_id") != Some(title)
        || row["is_active"].as_bool() != Some(active)
    {
        return Err(PARTIAL.into());
    }
    Ok(())
}

pub fn equip_title(db: &str, scope: &str, title_id: Option<String>) -> Result<()> {
    if title_id.as_deref().is_some_and(|id| !valid_id(id)) {
        return Err(REJECTED.into());
    }
    let _edit = Edit::claim()?;
    let client = Client::signed(db, Role::Auth)?;
    let owned = reviewed(&client, scope)?.owned;
    if let Some(id) = &title_id
        && !owned.iter().any(|item| &item.id == id)
    {
        return Err(REJECTED.into());
    }
    if owned.iter().find(|item| item.active).map(|item| &item.id) == title_id.as_ref() {
        return Ok(());
    }
    // Never deactivate an unseen row. Old IReader installations have no
    // transaction RPC, so verify each transition and stop on any ambiguity.
    profile::invalidate(&client);
    let result = apply_selection(&client, owned, title_id);
    profile::invalidate(&client);
    result
}

fn apply_selection(
    client: &Client<'_>,
    mut owned: Vec<OwnedTitle>,
    title_id: Option<String>,
) -> Result<()> {
    if let Some(old) = owned.iter_mut().find(|item| item.active) {
        patch(client, &old.id, false)?;
        old.active = false;
        if ownership(client).map_err(|_| PARTIAL)? != owned {
            return Err(PARTIAL.into());
        }
    }
    if let Some(id) = title_id {
        patch(client, &id, true)?;
        for item in owned.iter_mut() {
            item.active = item.id == id;
        }
        if ownership(client).map_err(|_| PARTIAL)? != owned {
            return Err(PARTIAL.into());
        }
    }
    Ok(())
}

fn balance(reply: &Value) -> Result<i64> {
    match reply["ok"].as_bool() {
        Some(true) => reply["balance"]
            .as_i64()
            .filter(|n| (0..=9_007_199_254_740_991).contains(n))
            .ok_or_else(|| PARTIAL.into()),
        Some(false) => Err(match field(reply, "reason") {
            Some("ALREADY_OWNED") => STALE,
            Some("INVALID_ITEM") => REJECTED,
            _ => "community.spend",
        }
        .into()),
        None => Err(PARTIAL.into()),
    }
}

pub fn purchase_title(db: &str, scope: &str, title_id: &str, cost: i64) -> Result<i64> {
    if OwnedTitle::price(title_id) != Some(cost) {
        return Err(REJECTED.into());
    }
    let _edit = Edit::claim()?;
    let client = Client::signed(db, Role::Auth)?;
    let fresh = reviewed(&client, scope)?;
    if !fresh.purchase_enabled {
        return Err(UNAVAILABLE.into());
    }
    if fresh.owned.iter().any(|item| item.id == title_id) {
        return Err(STALE.into());
    }
    let reply = client.rpc(
        remote::TITLE_PURCHASE,
        json!({"p_title_id":title_id,"p_cost":cost,"p_confirm":true}),
    );
    profile::invalidate(&client);
    let remaining = balance(&reply.map_err(|_| PARTIAL)?)?;
    if !ownership(&client)
        .map_err(|_| PARTIAL)?
        .iter()
        .any(|item| item.id == title_id)
    {
        return Err(PARTIAL.into());
    }
    Ok(remaining)
}
