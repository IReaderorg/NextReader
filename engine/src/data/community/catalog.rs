//! Public plugin metadata, account badges, balances and developer uploads.
//! This catalog is read-only. Entries are never installed or executed here.
use super::{
    remote::{self, Select},
    values::{self, default_text, safe_url, strings},
    *,
};
use crate::domain::community::{
    BadgeCatalogItem, CommunityPluginDraft, CommunityProofDraft, CommunitySpend,
    DailyCheckinResult, DeveloperPluginItem, FeaturePluginItem, SpiritStoneTransaction, validation,
};

fn plugin(row: &Value) -> Option<FeaturePluginItem> {
    let author = &row["author"];
    let monetization = &row["monetization"];
    let kind = default_text(row, "type", "FEATURE");
    let monetization_type = default_text(monetization, "type", "FREE");
    let price = monetization["price"].as_f64();
    let author_name = if author.is_object() {
        default_text(author, "name", "IReader")
    } else {
        default_text(row, "author", "IReader")
    };
    Some(FeaturePluginItem {
        id: field(row, "id")?.into(),
        name: field(row, "name")?.into(),
        version: default_text(row, "version", "1.0.0"),
        version_code: values::integer(&row["versionCode"]).unwrap_or(1),
        description: text(row, "description"),
        author_name,
        filter_type: kind.to_uppercase(),
        kind,
        download_url: safe_url(&text(row, "downloadUrl")),
        icon_url: safe_url(&text(row, "iconUrl")),
        min_i_reader_version: default_text(row, "minIReaderVersion", "1.0.0"),
        platforms: strings(row, "platforms"),
        is_free: monetization_type.eq_ignore_ascii_case("FREE") || price.unwrap_or_default() <= 0.0,
        monetization_type,
        price,
        currency: default_text(monetization, "currency", "USD"),
        featured: row["featured"] == true,
        tags: strings(row, "tags"),
        file_size: int(row, "fileSize"),
        checksum: text(row, "checksum"),
    })
}

pub fn plugins(db: &str) -> Result<Vec<FeaturePluginItem>> {
    let client = Client::new(db)?;
    let url = client.config.plugin_repo_url.trim();
    if url.is_empty() {
        return Err(UNCONFIGURED.into());
    }
    let mut raw = remote::decode(&client.external(url, MAX_RESPONSE, remote::CATALOG_TIMEOUT)?)?;
    let list = if raw.is_object() {
        raw["plugins"].take()
    } else {
        raw
    };
    if !list.is_array() {
        return Err(INVALID.into());
    }
    Ok(values::rows(list)?.iter().filter_map(plugin).collect())
}

pub fn badges(db: &str) -> Result<Vec<BadgeCatalogItem>> {
    let client = Client::public(db, Role::Badges)?;
    let rows = Select::new(remote::BADGES)
        .eq("is_available", "true")
        .load(&client)?;
    Ok(rows
        .iter()
        .filter_map(|row| {
            let kind = default_text(row, "type", "ACHIEVEMENT");
            let cost_spirit_stones = values::integer(&row["cost_spirit_stones"]);
            Some(BadgeCatalogItem {
                id: field(row, "id")?.into(),
                name: field(row, "name")?.into(),
                description: text(row, "description"),
                icon: text(row, "icon"),
                category: default_text(row, "category", "general"),
                rarity: default_text(row, "rarity", "common"),
                image_url: safe_url(&text(row, "image_url")),
                price: row["price"].as_f64(),
                cost_spirit_stones,
                is_available: row["is_available"] != false,
                is_cosmetic: kind.eq_ignore_ascii_case("COSMETIC")
                    || cost_spirit_stones.is_some_and(|cost| cost > 0),
                is_purchasable: kind.eq_ignore_ascii_case("PURCHASABLE"),
                kind,
            })
        })
        .collect())
}

pub fn transactions(db: &str, limit: i32) -> Result<Vec<SpiritStoneTransaction>> {
    let (limit, _) = page(limit, 0)?;
    let client = Client::signed(db, Role::Auth)?;
    let rows = Select::new(remote::TRANSACTIONS)
        .eq("user_id", client.user()?)
        .order("created_at.desc")
        .limit(limit)
        .load(&client)?;
    Ok(rows
        .iter()
        .filter_map(|row| {
            let amount = values::integer(&row["amount"])?;
            let created_at = text(row, "created_at");
            Some(SpiritStoneTransaction {
                id: default_text(row, "id", &format!("{created_at}-{amount}")),
                amount,
                kind: default_text(row, "type", "TRANSACTION"),
                description: text(row, "description"),
                reference_id: text(row, "reference_id"),
                created_at,
            })
        })
        .collect())
}

pub fn check_in(db: &str) -> Result<DailyCheckinResult> {
    submit_check_in(Client::signed(db, Role::Auth)?)
}

pub fn claim_check_in(db: &str, approval: &str) -> Result<DailyCheckinResult> {
    submit_check_in(reviews::submission_client(db, "check_in", Some(approval))?)
}

fn submit_check_in(client: Client<'_>) -> Result<DailyCheckinResult> {
    let result = client.rpc(remote::CHECK_IN, json!({}));
    // A lost acknowledgement can follow a committed claim. Reload the
    // account on either outcome instead of retaining a pre-claim balance.
    profile::invalidate(&client);
    let row = result?;
    if !row.is_object() {
        return Err(INVALID.into());
    }
    Ok(DailyCheckinResult {
        already_claimed: row["already"] == true,
        streak_day: int(&row, "streak_day"),
        reward: int(&row, "reward"),
    })
}

pub fn spend(db: &str, input: CommunitySpend) -> Result<i64> {
    let item_type = id(&input.item_type)?;
    let item_id = id(&input.item_id)?;
    // A badge approval cannot cover another purchase, including a title.
    if !item_type.eq_ignore_ascii_case("badge") || !(1..=i32::MAX as i64).contains(&input.cost) {
        return Err(REJECTED.into());
    }
    let client = reviews::submission_client(db, "badge", input.approval.as_deref())?;
    let row = client.rpc(
        remote::SPEND,
        json!({"p_item_type":item_type,"p_item_id":item_id,"p_cost":input.cost}),
    )?;
    if !row.is_object() {
        return Err(INVALID.into());
    }
    if row["ok"] != true {
        return Err("community.spend".into());
    }
    profile::invalidate(&client);
    values::integer(&row["balance"]).ok_or_else(|| INVALID.into())
}

pub fn submit_proof(db: &str, input: CommunityProofDraft) -> Result<()> {
    let badge = id(&input.badge_id).map_err(|_| "community.proof")?;
    let transaction = id(&input.transaction_id).map_err(|_| "community.proof")?;
    let method = id(&input.payment_method).map_err(|_| "community.proof")?;
    let proof = https(&input.proof_image_url, false)?;
    let client = reviews::submission_client(db, "proof", input.approval.as_deref())?;
    let mut data = json!({
        "user_id":client.user()?,"badge_id":badge,"transaction_id":transaction,
        "payment_method":method,"status":"PENDING",
    });
    if !proof.is_empty() {
        data["proof_image_url"] = json!(proof)
    }
    client.insert(remote::PROOFS, data, None, false)?;
    Ok(())
}

fn developer_plugin(row: &Value) -> Option<DeveloperPluginItem> {
    let plugin_id = field(row, "plugin_id")?;
    Some(DeveloperPluginItem {
        id: default_text(row, "id", plugin_id),
        developer_id: text(row, "developer_id"),
        plugin_id: plugin_id.into(),
        plugin_name: field(row, "plugin_name")?.into(),
        plugin_version: default_text(row, "plugin_version", "1.0.0"),
        description: text(row, "description"),
        monetization_type: default_text(row, "monetization_type", "FREE"),
        price: row["price"].as_f64(),
        currency: default_text(row, "currency", "USD"),
        max_grants: values::integer(&row["max_grants"]).unwrap_or(10),
        is_published: row["is_published"] == true,
        created_at: text(row, "created_at"),
    })
}

pub fn developer_plugins(db: &str) -> Result<Vec<DeveloperPluginItem>> {
    let client = Client::signed(db, Role::Auth)?;
    let rows = Select::new(remote::DEVELOPER)
        .eq("developer_id", client.user()?)
        .order("created_at.desc")
        .load(&client)?;
    Ok(rows.iter().filter_map(developer_plugin).collect())
}

pub fn register_plugin(db: &str, input: CommunityPluginDraft) -> Result<DeveloperPluginItem> {
    validation::plugin(&input)?;
    let description = bounded(&input.description, 64 * 1024)?;
    let monetization = bounded(&input.monetization_type, 64)?.to_uppercase();
    let client = Client::signed(db, Role::Auth)?;
    let profile = profile::hydrate(&client)?;
    if !profile.has_developer_access {
        return Err("community.developerOnly".into());
    }
    let created=client.insert(remote::DEVELOPER,json!({
        "developer_id":client.user()?,"plugin_id":input.plugin_id.trim(),"plugin_name":input.plugin_name.trim(),
        "plugin_version":input.plugin_version.trim(),"description":description,
        "monetization_type":monetization,"is_published":false,
    }),None,true)?;
    developer_plugin(&values::first(created)?).ok_or_else(|| INVALID.into())
}
