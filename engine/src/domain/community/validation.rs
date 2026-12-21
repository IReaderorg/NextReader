//! Input rules shared by account and publication operations. Validate
//! before contact with a provider. Preserve passwords exactly as supplied.
use super::{CommunityLogin, CommunityPluginDraft};

pub(crate) fn email(raw: &str) -> Result<&str, String> {
    let value = raw.trim();
    if value.len() <= 1024
        && !value.chars().any(|c| c.is_whitespace() || c.is_control())
        && let Some((name, host)) = value.split_once('@')
        && !name.is_empty()
        && !host.contains('@')
        && let Some((sub, domain)) = host.rsplit_once('.')
        && !sub.is_empty()
        && !domain.is_empty()
    {
        return Ok(value);
    }
    Err("community.email".into())
}

pub(crate) fn username(value: &str) -> Result<(), String> {
    let value = value.trim();
    if value.len() > 1024 || !value.is_empty() && value.encode_utf16().count() < 3 {
        return Err("community.username".into());
    }
    Ok(())
}

pub(crate) fn wallet(value: &str) -> Result<(), String> {
    let value = value.trim();
    if !value.is_empty()
        && !value
            .strip_prefix("0x")
            .is_some_and(|s| s.len() == 40 && s.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return Err("community.wallet".into());
    }
    Ok(())
}

pub(crate) fn password(value: &str) -> Result<(), String> {
    if value.len() > 8192 || value.encode_utf16().count() < 6 {
        return Err("community.password".into());
    }
    Ok(())
}

pub(crate) fn login(input: &CommunityLogin, signup: bool) -> Result<(), String> {
    email(&input.email)?;
    password(&input.password)?;
    if signup {
        username(&input.username)?
    }
    Ok(())
}

pub(crate) fn plugin(input: &CommunityPluginDraft) -> Result<(), String> {
    let id = input.plugin_id.trim();
    let first = |b: u8| b.is_ascii_lowercase() || b.is_ascii_digit();
    if !(3..=64).contains(&id.len())
        || !first(id.as_bytes()[0])
        || !id
            .bytes()
            .all(|b| first(b) || matches!(b, b'.' | b'-' | b'_'))
    {
        return Err("community.pluginId".into());
    }
    let name = input.plugin_name.trim();
    if name.len() > 1024 || name.encode_utf16().count() < 2 {
        return Err("community.pluginName".into());
    }
    let version = input.plugin_version.trim();
    if version.len() > 128
        || version.split('.').count() != 3
        || !version
            .split('.')
            .all(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
    {
        return Err("community.pluginVersion".into());
    }
    Ok(())
}

pub(crate) fn rating(value: i64) -> Result<(), String> {
    if !(1..=5).contains(&value) {
        return Err("community.rating".into());
    }
    Ok(())
}
