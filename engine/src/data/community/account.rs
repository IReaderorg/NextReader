//! Account operations verify grants against the project and snapshot which
//! initiated the action. Logout commits locally before remote revocation.
use super::{
    remote::{self, AuthAction},
    session::{Session, Vault},
    *,
};
use crate::domain::community::{CloudProfile, CommunityLogin, CommunityProfilePatch, validation};
use zeroize::Zeroizing;

fn auth_client<'db>(db: &'db str, reviewed: Option<(i64, &str)>) -> Result<Client<'db>> {
    let client = Client::new(db)?;
    if let Some((revision, url)) = reviewed
        && (client.config.revision != revision || client.endpoint(Role::Auth, false)?.url != url)
    {
        return Err(STALE.into());
    }
    Ok(client)
}

fn login(
    db: &str,
    mut input: CommunityLogin,
    signup: bool,
    reviewed: Option<(i64, &str)>,
) -> Result<Option<CloudProfile>> {
    let valid = validation::login(&input, signup);
    let password = Zeroizing::new(std::mem::take(&mut input.password));
    valid?;
    let mut client = auth_client(db, reviewed)?;
    let origin = client.endpoint(Role::Auth, false)?.url.clone();
    client.vault = Some(Vault::load(&client)?);
    let action = if signup {
        AuthAction::Signup
    } else {
        AuthAction::Login
    };
    let email = input.email.trim();
    let (_, reply) = client.auth(
        action,
        Some(json!({"email":email,"password":password.as_str()})),
        None,
    )?;
    if signup && reply["access_token"].is_null() {
        // Email confirmation creates a user before a session is granted.
        return match field(&reply, "id").or_else(|| field(&reply["user"], "id")) {
            Some(id) if session::account_id(id) => Ok(None),
            _ => Err(INVALID.into()),
        };
    }
    let accepted = Session::from_grant(&reply, &origin, "")?;
    client.vault = Some(Vault::replace(&client, Some(accepted))?);
    if signup {
        // The hardened schema grants INSERT on the account's own row but
        // forbids updating id, email and privilege flags via an upsert.
        let mut user = json!({"id":client.user()?,"email":email});
        if !input.username.trim().is_empty() {
            user["username"] = json!(input.username.trim());
        }
        let existing = remote::Select::new(remote::USERS)
            .fields("id")
            .eq("id", client.user()?)
            .limit(1)
            .load(&client)
            .map_err(|_| PARTIAL)?;
        if existing.is_empty() {
            client
                .insert(remote::USERS, user, None, false)
                .map_err(|_| PARTIAL)?;
        }
    }
    profile::hydrate(&client).map(Some)
}

pub fn sign_in(db: &str, input: CommunityLogin) -> Result<CloudProfile> {
    login(db, input, false, None)?.ok_or_else(|| CREDENTIALS.into())
}
pub fn sign_up(db: &str, input: CommunityLogin) -> Result<Option<CloudProfile>> {
    login(db, input, true, None)
}
pub fn login_at(
    db: &str,
    input: CommunityLogin,
    signup: bool,
    revision: i64,
    approved_url: &str,
) -> Result<Option<CloudProfile>> {
    login(db, input, signup, Some((revision, approved_url)))
}
pub fn sign_out(db: &str) -> Result<()> {
    let mut client = Client::new(db)?;
    client.vault = Some(Vault::load(&client)?);
    let signed_out = Vault::replace(&client, None)?;
    let previous = client.vault.replace(signed_out);
    if let Some(session) = previous.as_ref().and_then(|state| state.session.as_ref()) {
        let _ = client.auth(AuthAction::Logout, None, Some(&session.access_token));
    }
    Ok(())
}
pub fn reset_password(db: &str, email: String) -> Result<()> {
    recover(db, email, None)
}
pub fn reset_password_at(db: &str, email: String, revision: i64, approved_url: &str) -> Result<()> {
    recover(db, email, Some((revision, approved_url)))
}
fn recover(db: &str, email: String, reviewed: Option<(i64, &str)>) -> Result<()> {
    let email = validation::email(&email)?;
    let client = auth_client(db, reviewed)?;
    client.auth(AuthAction::Recover, Some(json!({"email":email})), None)?;
    Ok(())
}
pub fn change_password(
    db: &str,
    profile_id: &str,
    current_password: String,
    new_password: String,
) -> Result<()> {
    let current = Zeroizing::new(current_password);
    let next = Zeroizing::new(new_password);
    validation::password(&current)?;
    validation::password(&next)?;
    if current.as_str() == next.as_str() {
        return Err(REJECTED.into());
    }
    let client = profile::own_profile(db, profile_id)?;
    let session = client.session().ok_or(SIGNED_OUT)?;
    let (_, user) = client.auth(
        AuthAction::ChangePassword,
        Some(json!({"current_password": current.as_str(), "password": next.as_str()})),
        Some(&session.access_token),
    )?;
    if field(&user, "id") != Some(profile_id) {
        return Err(INVALID.into());
    }
    profile::invalidate(&client);
    Ok(())
}

pub fn update_profile(db: &str, input: CommunityProfilePatch) -> Result<CloudProfile> {
    let mut patch = serde_json::Map::new();
    let edits_images = input.avatar_url.is_some() || input.cover_url.is_some();
    for (column, value) in [
        ("avatar_url", input.avatar_url),
        ("cover_image_url", input.cover_url),
    ] {
        if let Some(value) = value {
            let address = profile::image_address(&value)?;
            patch.insert(
                column.into(),
                if address.is_empty() {
                    Value::Null
                } else {
                    json!(address)
                },
            );
        }
    }
    if let Some(name) = input.username {
        validation::username(&name)?;
        let value = name.trim();
        patch.insert(
            "username".into(),
            if value.is_empty() {
                Value::Null
            } else {
                json!(value)
            },
        );
    }
    if let Some(name) = input.display_name {
        patch.insert("display_name".into(), json!(bounded(&name, 1024)?));
    }
    if let Some(bio) = input.bio {
        patch.insert("bio".into(), json!(bounded(&bio, 64 * 1024)?));
    }
    if let Some(address) = input.eth_wallet_address {
        validation::wallet(&address)?;
        let value = address.trim();
        patch.insert(
            "eth_wallet_address".into(),
            if value.is_empty() {
                Value::Null
            } else {
                json!(value)
            },
        );
    }
    let client = match input.expected_profile_id.as_deref() {
        Some(profile_id) => profile::own_profile(db, profile_id)?,
        None if edits_images => return Err(STALE.into()),
        None => Client::signed(db, Role::Auth)?,
    };
    if patch.is_empty() {
        return profile::hydrate(&client);
    }
    client.patch_profile(Value::Object(patch.clone()))?;
    profile::invalidate(&client);
    profile::hydrate_after_patch(&client, &patch)
}
