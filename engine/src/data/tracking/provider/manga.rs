use super::*;
use ReadingStatus::{Complete, Dropped, Hold, Planned, Reading as Current};

const LISTS: [ReadingStatus; 5] = [Current, Planned, Complete, Dropped, Hold];

pub(super) fn account(client: &Client<'_>) -> Result<(String, String)> {
    let data = client.request("GET", "/v1/lists")?.send()?;
    if rows(&data["items"])?.is_empty() {
        return Err(Credentials);
    }
    Ok(("session".into(), "MangaUpdates".into()))
}

pub(super) fn search(client: &Client<'_>, text: &str) -> Result<Vec<TrackerTitle>> {
    let data = Request::new("POST", &client.origin, "/v1/series/search")?
        .json(json!({"search":text,"perpage":20}))?;
    rows(&data["results"])?
        .iter()
        .map(|item| {
            let row = &item["record"];
            title(&row["series_id"], &row["title"], &row["latest_chapter"])
        })
        .collect()
}

pub(super) fn lookup(client: &Client<'_>, id: &str) -> Result<Option<Entry>> {
    let id = numeric(id)?;
    let data = client
        .request("GET", &format!("/v1/lists/series/{id}"))?
        .allow_missing()
        .send()?;
    if data.as_object().is_some_and(|v| v.is_empty()) {
        return Ok(None);
    }
    if numeric(&identifier(&data["series"]["id"])?)? != id {
        return Err(InvalidResponse);
    }
    let state = &data["status"];
    if !state.is_null() && !state.is_object() {
        return Err(InvalidResponse);
    }
    let index = data["list_id"]
        .as_u64()
        .and_then(|v| usize::try_from(v).ok())
        .ok_or(InvalidResponse)?;
    Ok(Some(Entry::new(Reading {
        chapter: count(&state["chapter"])?,
        status: *LISTS.get(index).ok_or(InvalidResponse)?,
        score: None,
    })))
}

pub(super) fn push(client: &Client<'_>, id: &str, reading: Reading, exists: bool) -> Result<()> {
    let list = LISTS
        .iter()
        .position(|v| *v == reading.status)
        .ok_or(Rejected)?;
    let path = if exists {
        "/v1/lists/series/update"
    } else {
        "/v1/lists/series"
    };
    let data = client.request("POST", path)?.json(json!([{
        "series":{"id":numeric(id)?},"list_id":list,"status":{"chapter":reading.chapter}
    }]))?;
    if data["status"] != "success" {
        return Err(Rejected);
    }
    Ok(())
}
