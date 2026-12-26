//! Offline differences are computed on typed host responses. The report
//! deliberately excludes response bytes, keys, request data and settings.
use super::Outcome;
use serde_json::{Value, json};

// The first present collection is the row count shown for that operation.
const COLLECTIONS: &[(&str, &str, &str)] = &[
    ("/page/books", "key", "workKeys"),
    ("/page/chapters", "key", "chapterKeys"),
    ("/chapters", "key", "chapterKeys"),
    ("/chapters", "url", "chapterKeys"),
    ("/work/parts", "key", "partKeys"),
    ("/work/collections", "key", "collectionKeys"),
    ("/page/items", "key", "discoveryKeys"),
    ("/items", "key", "itemKeys"),
    ("/listings", "id", "listingIds"),
    ("/filters", "id", "filterIds"),
    ("/schema/sections", "key", "sectionKeys"),
];

pub(super) fn summary(outcome: &Outcome) -> Value {
    let mut report = json!({
        "requests":outcome.state.trace.len(),
        "unused":outcome.state.unused(),
        "settingCount":outcome.settings.len(),
    });
    if let Some(reason) = outcome.issue {
        report["failure"] = reason.into();
    }
    match &outcome.result {
        Err(code) => report["error"] = (*code).into(),
        Ok(value) => {
            if value["kind"] == "reader_catalog" {
                report["pageCount"] = value["pageCount"].clone();
                report["chapterCount"] = value["chapterCount"].clone();
            } else if value["kind"] == "reader_chapter" {
                report["imageCount"] = rows(value, "/images").len().into();
            }
            let count = COLLECTIONS
                .iter()
                .map(|(path, _, _)| *path)
                .chain(["/pages", "/page/suggestions"])
                .find_map(|path| value.pointer(path)?.as_array().map(Vec::len));
            if let Some(count) = count {
                report["items"] = count.into();
            }
        }
    }
    report
}

fn rows<'a>(value: &'a Value, path: &str) -> &'a [Value] {
    value
        .pointer(path)
        .and_then(Value::as_array)
        .map_or(&[], Vec::as_slice)
}

fn keys<'a>(rows: &'a [Value], id: &str) -> Vec<&'a str> {
    rows.iter().filter_map(|row| row[id].as_str()).collect()
}

fn stable_ids(
    previous: &[Value],
    proposed: &[Value],
    field: &str,
    flag: &'static str,
    changes: &mut Vec<&'static str>,
) {
    let mut a = keys(previous, field);
    let mut b = keys(proposed, field);
    if a == b {
        return;
    }
    // Count duplicate keys as well. A set could hide a dropped chapter.
    a.sort_unstable();
    b.sort_unstable();
    let change = if a == b { "order" } else { flag };
    if !changes.contains(&change) {
        changes.push(change);
    }
}

fn response(a: &mut Value, b: &mut Value, changes: &mut Vec<&'static str>) {
    // Module release versions normally change on upgrade. Explicit fixture
    // assertions still run on the original, unmodified manifest.
    for value in [&mut *a, &mut *b] {
        if let Some(manifest) = value.get_mut("manifest").and_then(Value::as_object_mut) {
            manifest.remove("version");
        }
    }
    if a == b {
        return;
    }
    changes.push("response");
    if ["/details/key", "/info/key", "/work/key", "/work_key"]
        .iter()
        .any(|p| a.pointer(p) != b.pointer(p))
    {
        changes.push("workKey");
    }
    if [
        "/page/has_next_page",
        "/page/next_cursor",
        "/next_cursor",
        "/has_more",
        "/cursor",
        "/pageCount",
    ]
    .iter()
    .any(|p| a.pointer(p) != b.pointer(p))
    {
        changes.push("pagination");
    }
    if a["pages"] != b["pages"] || a["text"] != b["text"] || a["images"] != b["images"] {
        changes.push("chapterContent");
    }
    if a["publicationStatus"] != b["publicationStatus"] {
        changes.push("publicationStatus");
    }
    if a["selected"] != b["selected"] {
        changes.push("selectedFilters");
    }
    for &(path, id, flag) in COLLECTIONS {
        stable_ids(rows(a, path), rows(b, path), id, flag, changes);
    }
    // Compare segment IDs only under matching parents. Reordering two parts
    // alone should not be presented as replacing all their assets.
    for (old, new) in rows(a, "/work/parts").iter().zip(rows(b, "/work/parts")) {
        if old["key"] != new["key"] {
            continue;
        }
        let left = rows(old, "/segments");
        let right = rows(new, "/segments");
        stable_ids(left, right, "key", "segmentKeys", changes);
        for (x, y) in left.iter().zip(right) {
            if x["key"] == y["key"] {
                stable_ids(
                    rows(x, "/tracks"),
                    rows(y, "/tracks"),
                    "key",
                    "trackKeys",
                    changes,
                );
            }
        }
    }
}

pub(super) fn changes(a: &mut Outcome, b: &mut Outcome) -> Vec<&'static str> {
    let mut result = Vec::new();
    if a.issue != b.issue {
        result.push("caseOutcome");
    }
    if a.state.request_ids != b.state.request_ids {
        result.push("requests");
    }
    if a.settings != b.settings {
        result.push("settings");
    }
    match (&mut a.result, &mut b.result) {
        (Ok(left), Ok(right)) => response(left, right, &mut result),
        (Err(left), Err(right)) if left == right => {}
        _ => result.push("error"),
    }
    result
}
