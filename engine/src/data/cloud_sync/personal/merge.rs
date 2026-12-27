//! Merge only selected fields. Never replace a whole IReader document,
//! resurrect a deleted key, or publish a local deletion as a tombstone.
use super::*;
use std::collections::{HashMap, HashSet};

fn string<'a>(item: &'a Value, field: &str) -> Result<&'a str, String> {
    item[field]
        .as_str()
        .filter(|value| !value.is_empty() && value.len() <= 4096)
        .ok_or_else(|| INVALID.into())
}

fn key(group: &str, item: &Value) -> Result<String, String> {
    Ok(match group {
        "books" | "chapters" => string(item, "globalId")?.to_owned(),
        "progress" => {
            let book = string(item, "bookGlobalId")?;
            // v1 can hold one history row per chapter. Older clients supplied
            // just the chapter key, whose namespace is the book's source ID.
            let chapter = match item.get("chapterGlobalId") {
                None | Some(Value::Null) => None,
                Some(Value::String(id)) if id.trim().is_empty() => None,
                _ => Some(string(item, "chapterGlobalId")?),
            };
            let fallback;
            let id = match chapter {
                Some(id) => id,
                None => {
                    let source = book.split_once('|').map_or(book, |(id, _)| id);
                    let key = match item.get("chapterKey") {
                        None => "",
                        Some(Value::String(key)) if key.len() <= 4096 => key.as_str(),
                        _ => return Err(INVALID.into()),
                    };
                    fallback = format!("{source}|{key}");
                    &fallback
                }
            };
            format!("{}:{book}{id}", book.len())
        }
        "categories" => string(item, "name")?.to_owned(),
        "tracking" => format!(
            "{}:{}",
            item["siteId"].as_i64().ok_or(INVALID)?,
            string(item, "bookGlobalId")?
        ),
        _ => return Err(INVALID.into()),
    })
}

fn number(item: &Value, field: &str) -> i64 {
    item[field].as_i64().unwrap_or_default()
}

fn merge_item(group: &str, saved: &mut Value, mut item: Value) -> Result<(), String> {
    match group {
        "chapters" => {
            if saved["bookGlobalId"] != item["bookGlobalId"] || saved["key"] != item["key"] {
                return Err(CONFLICT.into());
            }
            for field in ["read", "bookmark"] {
                if item[field] == true {
                    saved[field] = Value::Bool(true);
                }
            }
            if saved["content"].as_str().unwrap_or_default().is_empty()
                && item["content"].is_string()
            {
                saved["content"] = item["content"].take();
            }
            if number(saved, "lastPageRead") < number(&item, "lastPageRead") {
                saved["lastPageRead"] = item["lastPageRead"].take();
            }
        }
        "progress"
            if [saved.get("chapterKey"), item.get("chapterKey")]
                .iter()
                .all(|v| v.is_some_and(|k| k.as_str().is_some_and(|s| !s.is_empty())))
                && saved["chapterKey"] != item["chapterKey"] =>
        {
            return Err(CONFLICT.into());
        }
        "progress" if number(&item, "lastRead") > number(saved, "lastRead") => {
            for field in [
                "chapterKey",
                "chapterGlobalId",
                "progress",
                "lastRead",
                "lastModified",
            ] {
                if item.get(field).is_some() {
                    saved[field] = item[field].take();
                }
            }
        }
        "books" => {
            if saved["key"] != item["key"] || saved["sourceId"] != item["sourceId"] {
                return Err(CONFLICT.into());
            }
            if item["favorite"] == true {
                saved["favorite"] = Value::Bool(true);
            }
            if let Some(selected) = item.get("categories").and_then(Value::as_array) {
                if saved.get("categories").is_none() {
                    saved["categories"] = json!([]);
                }
                let categories = saved["categories"].as_array_mut().ok_or(INVALID)?;
                if categories.len() > 2000 {
                    return Err(LIMIT.into());
                }
                let mut seen: HashSet<String> = categories
                    .iter()
                    .filter_map(|v| v.as_str().map(str::to_owned))
                    .collect();
                for name in selected {
                    if seen.insert(name.as_str().ok_or(INVALID)?.to_owned()) {
                        categories.push(name.clone());
                        if categories.len() > 2000 {
                            return Err(LIMIT.into());
                        }
                    }
                }
            }
        }
        // A tracking item has no revision. Preserve another device's progress.
        "tracking"
            if saved["mediaId"] == item["mediaId"]
                && item["lastRead"].as_f64().unwrap_or_default()
                    > saved["lastRead"].as_f64().unwrap_or_default() =>
        {
            for field in ["lastRead", "status", "totalChapters", "score"] {
                if item.get(field).is_some() {
                    saved[field] = item[field].take();
                }
            }
        }
        _ => {}
    }
    Ok(())
}

// Source IDs and URLs can coincide across record types. A book deletion
// covers its children, while a chapter deletion only covers that chapter.
#[derive(Default)]
pub(super) struct Tombstones<'a> {
    pub(super) books: HashSet<&'a str>,
    pub(super) chapters: HashSet<&'a str>,
    other: HashSet<&'a str>,
}

pub(super) fn tombstones(remote: &Value) -> Result<Tombstones<'_>, String> {
    let mut removed = Tombstones::default();
    if let Some(values) = remote.get("tombstones") {
        let tombstones = values.as_array().ok_or(INVALID)?;
        if tombstones.len() > 10_000 {
            return Err(LIMIT.into());
        }
        for item in tombstones {
            let group = match string(item, "itemType")? {
                "BOOK" => &mut removed.books,
                "CHAPTER" => &mut removed.chapters,
                _ => &mut removed.other,
            };
            group.insert(string(item, "globalId")?);
        }
    }
    Ok(removed)
}

pub(super) fn combine(
    remote: &Value,
    mut local: Value,
    reader: Option<PersonalReader>,
    baseline: Option<PersonalReader>,
) -> Result<(Value, Option<PersonalReader>), String> {
    let mut result = remote.clone();
    let removed = tombstones(remote)?;
    for (group, bound) in [
        ("categories", 2000),
        ("books", 2000),
        ("chapters", 10_000),
        ("progress", 10_000),
        ("tracking", 2000),
    ] {
        let Some(Value::Array(additions)) = local.get_mut(group) else {
            continue;
        };
        if result.get(group).is_none() && additions.is_empty() {
            continue;
        }
        if result.get(group).is_none() {
            result[group] = json!([]);
        }
        let existing = result[group].as_array_mut().ok_or(INVALID)?;
        if existing.len() > bound {
            return Err(LIMIT.into());
        }
        let mut by_key = HashMap::with_capacity(existing.len());
        let mut category_ids = HashSet::new();
        for (index, item) in existing.iter().enumerate() {
            if by_key.insert(key(group, item)?, index).is_some() {
                return Err(CONFLICT.into());
            }
            if group == "categories" {
                category_ids.insert(item["categoryId"].as_i64().ok_or(INVALID)?);
            }
        }
        let mut next = category_ids.iter().copied().max().unwrap_or(0);
        for mut item in additions.drain(..) {
            let identity = key(group, &item)?;
            let deleted = match group {
                "books" => &removed.books,
                "chapters" => &removed.chapters,
                _ => &removed.other,
            };
            if deleted.contains(identity.as_str())
                || item["bookGlobalId"]
                    .as_str()
                    .is_some_and(|id| removed.books.contains(id))
                || item["chapterGlobalId"]
                    .as_str()
                    .is_some_and(|id| removed.chapters.contains(id))
            {
                continue;
            }
            if let Some(&index) = by_key.get(&identity) {
                merge_item(group, &mut existing[index], item)?;
            } else {
                if existing.len() >= bound {
                    return Err(LIMIT.into());
                }
                if group == "categories" {
                    let id = item["categoryId"].as_i64().ok_or(INVALID)?;
                    if category_ids.contains(&id) {
                        next = next.checked_add(1).ok_or(LIMIT)?;
                        item["categoryId"] = json!(next);
                        category_ids.insert(next);
                    } else {
                        next = next.max(id);
                        category_ids.insert(id);
                    }
                }
                by_key.insert(identity, existing.len());
                existing.push(item);
            }
        }
    }
    if let Some(stats) = local.get("readingStats") {
        if result["readingStats"].is_null() {
            result["readingStats"] = stats.clone();
        } else {
            if !result["readingStats"].is_object() {
                return Err(INVALID.into());
            }
            for field in ["minutes", "chapters", "booksCompleted", "longestStreak"] {
                if number(stats, field) > number(&result["readingStats"], field) {
                    result["readingStats"][field] = stats[field].clone();
                }
            }
            if number(stats, "lastReadDate") > number(&result["readingStats"], "lastReadDate") {
                for field in ["streak", "lastReadDate"] {
                    result["readingStats"][field] = stats[field].clone();
                }
            }
        }
    }
    let settings = if let Some(current) = reader {
        let mut view = current;
        if !result["readerSettings"].is_null() {
            let old: PersonalReader =
                serde_json::from_value(result["readerSettings"].clone()).map_err(|_| INVALID)?;
            if !old.valid() {
                return Err(INVALID.into());
            }
            view = current.merged(baseline, old);
        } else {
            result["readerSettings"] = json!({});
        }
        let target = result["readerSettings"].as_object_mut().ok_or(INVALID)?;
        let Value::Object(fields) = serde_json::to_value(view).map_err(|_| INVALID)? else {
            return Err(INVALID.into());
        };
        target.extend(fields);
        Some(view)
    } else {
        None
    };
    if serde_json::to_vec(&result).map_err(|_| INVALID)?.len() > MAX - 1024 {
        return Err(LIMIT.into());
    }
    Ok((result, settings))
}
