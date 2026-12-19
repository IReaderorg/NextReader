use super::*;
use ReadingStatus::{Complete, Dropped, Hold, Planned, Reading as Current};

const STATES: Statuses = &[
    (Current, "reading"),
    (Complete, "completed"),
    (Hold, "on_hold"),
    (Dropped, "dropped"),
    (Planned, "planning"),
];
const BASE: &str = "/api/v1/novels";

fn novels(data: &Value) -> Result<&[Value]> {
    let object = data.get("data").filter(|v| !v.is_null()).unwrap_or(data);
    rows(&object["novels"])
}

pub(super) fn account(client: &Client<'_>) -> Result<(String, String)> {
    let data = client
        .request("GET", BASE)?
        .query(&[("per_page", "1")])
        .send()?;
    novels(&data)?;
    Ok((
        "session".into(),
        client
            .origin
            .strip_prefix("https://")
            .ok_or(Rejected)?
            .to_string(),
    ))
}

pub(super) fn search(client: &Client<'_>, text: &str) -> Result<Vec<TrackerTitle>> {
    let data = client
        .request("GET", &format!("{BASE}/search"))?
        .query(&[("q", text), ("limit", "20")])
        .send()?;
    novels(&data)?
        .iter()
        .map(|row| title(&row["id"], &row["title"], &row["total_chapters"]))
        .collect()
}

pub(super) fn lookup(client: &Client<'_>, id: &str) -> Result<Option<Entry>> {
    let data = client
        .request("GET", &format!("{BASE}/{id}"))?
        .allow_missing()
        .send()?;
    if data.as_object().is_some_and(|v| v.is_empty()) {
        return Ok(None);
    }
    let item = &data["data"];
    if identifier(&item["id"])? != id {
        return Err(InvalidResponse);
    }
    let row = &item["progress"];
    if row.is_null() {
        return Ok(None);
    }
    Ok(Some(Entry::new(Reading {
        chapter: count(&row["current_chapter"])?,
        status: decode(STATES, &row["status"])?,
        score: score(&row["score"], 10.0),
    })))
}

pub(super) fn push(client: &Client<'_>, id: &str, reading: Reading, exists: bool) -> Result<()> {
    let mut changes =
        json!({"status":encode(STATES,reading.status)?,"current_chapter":reading.chapter});
    if let Some(points) = reading.score {
        changes["score"] = json!(points * 10)
    }
    let method = if exists { "PUT" } else { "POST" };
    let data = client
        .request(method, &format!("{BASE}/{id}/progress"))?
        .json(changes)?;
    if data["success"] == false {
        return Err(Rejected);
    }
    Ok(())
}
