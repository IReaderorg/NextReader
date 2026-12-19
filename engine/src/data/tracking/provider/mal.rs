use super::*;
use ReadingStatus::{Complete, Dropped, Hold, Planned, Reading as Current, Repeating};

const STATES: Statuses = &[
    (Current, "reading"),
    (Complete, "completed"),
    (Hold, "on_hold"),
    (Dropped, "dropped"),
    (Planned, "plan_to_read"),
    (Repeating, "reading"),
];

pub(super) fn account(client: &Client<'_>) -> Result<(String, String)> {
    let row = client.request("GET", "/v2/users/@me")?.send()?;
    Ok((identifier(&row["id"])?, label(&row["name"])?))
}

pub(super) fn search(client: &Client<'_>, text: &str) -> Result<Vec<TrackerTitle>> {
    let data = client
        .request("GET", "/v2/manga")?
        .query(&[("q", text), ("limit", "20"), ("fields", "num_chapters")])
        .send()?;
    rows(&data["data"])?
        .iter()
        .map(|item| {
            let row = &item["node"];
            title(&row["id"], &row["title"], &row["num_chapters"])
        })
        .collect()
}

pub(super) fn lookup(client: &Client<'_>, id: &str) -> Result<Option<Entry>> {
    let id = numeric(id)?;
    let data = client
        .request("GET", &format!("/v2/manga/{id}"))?
        .query(&[(
            "fields",
            "my_list_status{status,score,num_chapters_read,is_rereading}",
        )])
        .send()?;
    if numeric(&identifier(&data["id"])?)? != id {
        return Err(InvalidResponse);
    }
    let row = &data["my_list_status"];
    if row.is_null() {
        return Ok(None);
    }
    Ok(Some(Entry::new(Reading {
        chapter: count(&row["num_chapters_read"])?,
        status: if row["is_rereading"] == true {
            Repeating
        } else {
            decode(STATES, &row["status"])?
        },
        score: score(&row["score"], 1.0),
    })))
}

pub(super) fn push(client: &Client<'_>, id: &str, reading: Reading) -> Result<()> {
    let status = encode(STATES, reading.status)?;
    let chapter = reading.chapter.to_string();
    let rereading = (reading.status == Repeating).to_string();
    let points = reading.score.map(|v| v.to_string());
    let mut form = vec![
        ("status", status),
        ("num_chapters_read", chapter.as_str()),
        ("is_rereading", rereading.as_str()),
    ];
    if let Some(score) = points.as_deref() {
        form.push(("score", score))
    }
    let reply = client
        .request(
            "PATCH",
            &format!("/v2/manga/{}/my_list_status", numeric(id)?),
        )?
        .form(&form)?;
    if reply["num_chapters_read"] != reading.chapter || reply["status"] != status {
        return Err(Rejected);
    }
    Ok(())
}
