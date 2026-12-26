//! The server imports its own vault. Callers never supply a database or
//! read a saved token. An explicit sign-in is the only credential input.
use super::{ServerState, api, bool_of, encode, opt_u32, platform, string, typed};
use serde_json::{Map, Value};

const REJECTED: &str = "tracking.rejected";

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let get = |key| string(params, key).map_err(|_| REJECTED);
    let tracker = || typed(params, "tracker").map_err(|_| REJECTED);
    let db = state.db_path();
    match method {
        "tracking_origin" => return encode(api::tracking_origin(get("address")?)?),
        "tracking_cancel" => return encode(api::tracking_cancel(db, get("attemptId")?)?),
        "tracking_record" | "tracking_record_network"
            if bool_of(params, "incognito").map_err(|_| REJECTED)? =>
        {
            return Ok(Value::Null);
        }
        _ => {}
    }
    if method == "tracking_sync_reviewed" {
        return encode(api::tracking_sync_reviewed(
            db,
            get("action")?,
            typed(params, "expected").map_err(|_| REJECTED)?,
            bool_of(params, "enabled").map_err(|_| REJECTED)?,
            typed(params, "minutes").map_err(|_| REJECTED)?,
            bool_of(params, "wifi").map_err(|_| REJECTED)?,
        )?);
    }
    if method == "tracking_sync_policy" {
        return encode(api::tracking_sync_policy(
            db,
            get("action")?,
            bool_of(params, "enabled").map_err(|_| REJECTED)?,
            typed(params, "minutes").map_err(|_| REJECTED)?,
            bool_of(params, "wifi").map_err(|_| REJECTED)?,
        )?);
    }
    platform::prepare_tracking_service(state)?;
    match method {
        "tracking_review_progress" => encode(api::tracking_review_progress(
            db,
            tracker()?,
            get("revision")?,
            typed(params, "bookIds").map_err(|_| REJECTED)?,
        )?),
        "tracking_send_progress" => encode(api::tracking_send_progress(
            db,
            tracker()?,
            get("revision")?,
            typed(params, "item").map_err(|_| REJECTED)?,
        )?),
        "tracking_linked" => encode(api::tracking_linked(db, tracker()?, get("revision")?)?),
        // A browser cannot attest the server's outbound network.
        "tracking_record_network" if bool_of(params, "wifiConnected").map_err(|_| REJECTED)? => {
            Err(REJECTED.into())
        }
        "tracking_record_network" => encode(api::tracking_record_network(
            db,
            typed(params, "bookId").map_err(|_| REJECTED)?,
            typed(params, "chapter").map_err(|_| REJECTED)?,
            typed(params, "total").map_err(|_| REJECTED)?,
            false,
            false,
        )?),
        "tracking_accounts" => encode(api::tracking_accounts(
            db,
            opt_u32(params, "bookId").map_err(|_| REJECTED)?,
        )?),
        "tracking_connect" => encode(api::tracking_connect(
            db,
            typed(params, "input").map_err(|_| REJECTED)?,
        )?),
        "tracking_authorize" => encode(api::tracking_authorize(
            db,
            tracker()?,
            get("clientId")?,
            get("reply")?,
        )?),
        "tracking_finish" => encode(api::tracking_finish(db, get("attemptId")?)?),
        "tracking_search" => encode(api::tracking_search(
            db,
            tracker()?,
            get("revision")?,
            get("query")?,
        )?),
        "tracking_change" => encode(api::tracking_change(
            db,
            typed(params, "change").map_err(|_| REJECTED)?,
        )?),
        "tracking_record" => encode(api::tracking_record(
            db,
            typed(params, "bookId").map_err(|_| REJECTED)?,
            typed(params, "chapter").map_err(|_| REJECTED)?,
            typed(params, "total").map_err(|_| REJECTED)?,
            false,
        )?),
        _ => Err(REJECTED.into()),
    }
}
