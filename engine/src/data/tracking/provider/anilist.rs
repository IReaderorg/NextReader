use super::*;
use ReadingStatus::{Complete, Dropped, Hold, Planned, Reading as Current, Repeating};

const STATES: Statuses = &[
    (Current, "CURRENT"),
    (Complete, "COMPLETED"),
    (Hold, "PAUSED"),
    (Dropped, "DROPPED"),
    (Planned, "PLANNING"),
    (Repeating, "REPEATING"),
];

fn query(client: &Client<'_>, text: &str, variables: Value) -> Result<Value> {
    let mut reply = client
        .request("POST", "/")?
        .json(json!({"query":text,"variables":variables}))?;
    if !reply["errors"].is_null() {
        return Err(Rejected);
    }
    if !reply["data"].is_object() {
        return Err(InvalidResponse);
    }
    Ok(reply["data"].take())
}

pub(super) fn account(client: &Client<'_>) -> Result<(String, String)> {
    let data = query(client, "query { Viewer { id name } }", json!({}))?;
    let row = &data["Viewer"];
    Ok((identifier(&row["id"])?, label(&row["name"])?))
}

pub(super) fn search(client: &Client<'_>, text: &str) -> Result<Vec<TrackerTitle>> {
    let data = query(
        client,
        "query($search:String!){Page(perPage:20){media(search:$search,type:MANGA){id chapters title{userPreferred romaji native}}}}",
        json!({"search":text}),
    )?;
    rows(&data["Page"]["media"])?
        .iter()
        .map(|row| {
            let names = &row["title"];
            let name = ["userPreferred", "romaji", "native"]
                .iter()
                .map(|k| &names[*k])
                .find(|name| !name.is_null())
                .ok_or(InvalidResponse)?;
            title(&row["id"], name, &row["chapters"])
        })
        .collect()
}

pub(super) fn lookup(client: &Client<'_>, id: &str) -> Result<Option<Entry>> {
    let data = query(
        client,
        "query($id:Int!){Media(id:$id,type:MANGA){mediaListEntry{status progress score(format:POINT_100)}}}",
        json!({"id":numeric(id)?}),
    )?;
    let row = data["Media"].get("mediaListEntry").ok_or(InvalidResponse)?;
    if row.is_null() {
        return Ok(None);
    }
    Ok(Some(Entry::new(Reading {
        chapter: count(&row["progress"])?,
        status: decode(STATES, &row["status"])?,
        score: score(&row["score"], 10.0),
    })))
}

pub(super) fn push(client: &Client<'_>, id: &str, reading: Reading) -> Result<()> {
    let mut variables = json!({"mediaId":numeric(id)?,"status":encode(STATES,reading.status)?,"progress":reading.chapter});
    if let Some(points) = reading.score {
        variables["score"] = json!(points * 10)
    }
    let data = query(
        client,
        "mutation($mediaId:Int!,$status:MediaListStatus!,$progress:Int!,$score:Int){SaveMediaListEntry(mediaId:$mediaId,status:$status,progress:$progress,scoreRaw:$score){id}}",
        variables,
    )?;
    identifier(&data["SaveMediaListEntry"]["id"])?;
    Ok(())
}
