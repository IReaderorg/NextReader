use super::*;
use ReadingStatus::{Complete, Dropped, Hold, Planned, Reading as Current, Repeating};

const STATES: Statuses = &[
    (Current, "current"),
    (Complete, "completed"),
    (Hold, "on_hold"),
    (Dropped, "dropped"),
    (Planned, "planned"),
    (Repeating, "current"),
];

fn get(client: &Client<'_>, path: &str, fields: &[(&str, &str)]) -> Result<Value> {
    client
        .request("GET", &format!("/api/edge/{path}"))?
        .json_api()
        .query(fields)
        .send()
}

pub(super) fn account(client: &Client<'_>) -> Result<(String, String)> {
    let reply = get(client, "users", &[("filter[self]", "true")])?;
    let [row] = rows(&reply["data"])? else {
        return Err(Credentials);
    };
    Ok((identifier(&row["id"])?, label(&row["attributes"]["name"])?))
}

pub(super) fn search(client: &Client<'_>, text: &str) -> Result<Vec<TrackerTitle>> {
    let data = get(
        client,
        "manga",
        &[("filter[text]", text), ("page[limit]", "20")],
    )?;
    rows(&data["data"])?
        .iter()
        .map(|item| {
            let row = &item["attributes"];
            title(&item["id"], &row["canonicalTitle"], &row["chapterCount"])
        })
        .collect()
}

pub(super) fn lookup(client: &Client<'_>, id: &str) -> Result<Option<Entry>> {
    let data = get(
        client,
        "library-entries",
        &[("filter[userId]", client.user), ("filter[mangaId]", id)],
    )?;
    let item = match rows(&data["data"])? {
        [] => return Ok(None),
        [item] => item,
        _ => return Err(InvalidResponse),
    };
    let row = &item["attributes"];
    Ok(Some(Entry {
        id: Some(identifier(&item["id"])?),
        reading: Reading {
            chapter: count(&row["progress"])?,
            status: if row["reconsuming"] == true {
                Repeating
            } else {
                decode(STATES, &row["status"])?
            },
            score: score(&row["ratingTwenty"], 2.0),
        },
    }))
}

pub(super) fn push(
    client: &Client<'_>,
    id: &str,
    reading: Reading,
    previous: Option<&Entry>,
) -> Result<()> {
    let mut entry = json!({"type":"libraryEntries","attributes":{
        "status":encode(STATES,reading.status)?,"progress":reading.chapter,"reconsuming":reading.status==Repeating
    }});
    if let Some(points) = reading.score {
        entry["attributes"]["ratingTwenty"] = json!(points * 2)
    }
    let base = "/api/edge/library-entries";
    let request = if let Some(row) = previous {
        let key = row.id.as_deref().ok_or(InvalidResponse)?;
        entry["id"] = json!(key);
        client.request("PATCH", &format!("{base}/{key}"))?
    } else {
        entry["relationships"] = json!({
            "manga":{"data":{"type":"manga","id":id}},
            "user":{"data":{"type":"users","id":client.user}}
        });
        client.request("POST", base)?
    };
    let data = request.json_api().json(json!({"data":entry}))?;
    let saved = identifier(&data["data"]["id"])?;
    if previous.is_some_and(|p| p.id.as_deref() != Some(&saved)) {
        return Err(Rejected);
    }
    Ok(())
}
