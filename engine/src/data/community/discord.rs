//! Public sharing follows the IReader Worker / Auth Edge Function contract.
//! Never forward a user session, the vault, or webhook URLs through the UI.
use super::{Client, INVALID, LIMIT, ORIGIN, PARTIAL, REJECTED, Result, Role, STALE, remote};
use crate::{
    data::{cover, service_http},
    domain::community::{DiscordDestination, DiscordPost},
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::time::Duration;
use zeroize::Zeroizing;

fn destination(client: &Client<'_>) -> Result<DiscordDestination> {
    let proxy = client.config.community_proxy_url.trim_end_matches('/');
    let url = if proxy.is_empty() {
        let auth = client.endpoint(Role::Auth, true)?;
        format!("{}/functions/v1/discord-webhook", auth.url)
    } else {
        format!("{proxy}/v1/webhooks/discord")
    };
    nextreader_source_host::policy::validate_public_https_url(&url).map_err(|_| ORIGIN)?;
    Ok(DiscordDestination {
        url,
        revision: client.config.revision,
        proxy: !proxy.is_empty(),
    })
}

pub fn discord_destination(db: &str) -> Result<DiscordDestination> {
    destination(&Client::new(db)?)
}

fn raster_error(error: cover::ImageFailure) -> String {
    match error {
        cover::ImageFailure::Limit | cover::ImageFailure::Input => LIMIT,
        cover::ImageFailure::Invalid => INVALID,
        cover::ImageFailure::Unavailable => super::UNAVAILABLE,
    }
    .into()
}

/// Re-encode pixels instead of forwarding arbitrary files or location metadata.
pub fn discord_image(image: &[u8]) -> Result<Vec<u8>> {
    cover::with_artwork(image, |decoded| {
        let reduced = if decoded.width().max(decoded.height()) > 960 {
            decoded.thumbnail(960, 960)
        } else {
            decoded
        };
        cover::bounded_png(reduced.to_rgba8(), cover::MAX_RASTER_BYTES)
    })
    .map_err(raster_error)
}

fn picture(image: &[u8], quote: bool) -> Result<Vec<u8>> {
    if quote {
        return discord_image(image);
    }
    cover::with_raster(image, true, |decoded| {
        let reduced = if decoded.width().max(decoded.height()) > 960 {
            decoded.thumbnail(960, 960)
        } else {
            decoded
        };
        let mut bytes = Vec::new();
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut bytes, 90)
            .encode_image(&reduced.into_rgb8())
            .map_err(|_| cover::ImageFailure::Invalid)?;
        Ok(bytes)
    })
    .map_err(raster_error)
}

fn field(text: &str, max: usize) -> Result<String> {
    let cleaned = text.trim();
    if cleaned
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
    {
        return Err(REJECTED.into());
    }
    // Older Edge Functions ignore allowed_mentions. Neutralize mentions here too.
    let safe = cleaned.replace('@', "@\u{200b}");
    if safe.encode_utf16().count() > max {
        return Err(LIMIT.into());
    }
    Ok(safe)
}

const SHARE_LIMIT: usize = 1900;

fn share_line(raw: &str, limit: usize) -> Result<String> {
    if raw.len() > 32 * 1024 {
        return Err(LIMIT.into());
    }
    let mut budget = limit;
    let text: String = raw
        .trim()
        .chars()
        .take_while(|c| {
            if c.len_utf16() > budget {
                return false;
            }
            budget -= c.len_utf16();
            true
        })
        .map(|c| match c {
            '@' => '＠',
            '<' => '‹',
            '>' => '›',
            '[' => '［',
            ']' => '］',
            '*' => '＊',
            '|' => '｜',
            '\u{0060}' => 'ʼ',
            '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{200b}' => ' ',
            c if c.is_control() || c.is_whitespace() => ' ',
            c => c,
        })
        .collect();
    if text.trim().is_empty() {
        return Err(REJECTED.into());
    }
    Ok(text.trim().to_owned())
}

/// One local preview for IReader's text-only webhook. Do not query profile
/// services, derive an alias from an email or transmit hidden profile fields.
pub fn message(
    kind: &str,
    username: &str,
    title: &str,
    detail: &str,
    number: i32,
    titles: &[String],
) -> Result<String> {
    if username.len() > 128
        || username.contains('@')
        || username.contains("://")
        || username
            .chars()
            .any(|c| c.is_control() || c.is_whitespace())
        || titles.len() > 12
    {
        return Err(REJECTED.into());
    }
    let who = format!("**@\u{200b}{}**", share_line(username, 128)?);
    let content = match kind {
        "achievement" => format!(
            "🏅 {who} unlocked the **{}** ({}) achievement on NextReader!",
            share_line(title, 256)?,
            share_line(detail, 64)?
        ),
        "level" if number > 0 => format!(
            "⭐ {who} reached **Level {number} — {}** on NextReader!",
            share_line(title, 128)?
        ),
        "streak" if number > 0 => {
            format!("🔥 {who} is on a **{number}-day** reading streak on NextReader!")
        }
        "review" if (1..=5).contains(&number) => format!(
            "📝 {who} reviewed **{}** {}{}\n> {}",
            share_line(title, 512)?,
            "★".repeat(number as usize),
            "☆".repeat((5 - number) as usize),
            share_line(detail, 280)?,
        ),
        "favorites" if !titles.is_empty() => {
            let mut list = format!("📚 {who}'s bookshelf on NextReader:");
            for name in titles.iter().take(5) {
                list.push_str("\n• ");
                list.push_str(&share_line(name, 320)?);
            }
            list
        }
        _ => return Err(REJECTED.into()),
    };
    if content.encode_utf16().count() > SHARE_LIMIT {
        return Err(LIMIT.into());
    }
    Ok(content)
}

fn payload(post: &DiscordPost, image: &[u8]) -> Result<Value> {
    let book = field(&post.title, 512)?;
    let author = field(&post.author, 256)?;
    let mut body =
        json!({"username":"NextReader","type":post.kind,"allowed_mentions":{"parse":[]}});
    let quote = match post.kind.as_str() {
        "share" => {
            // Proxies can discard allowed_mentions. Require the exact safe
            // preview here instead of rewriting approved content after consent.
            if !image.is_empty()
                || post.text.trim().is_empty()
                || post.text.encode_utf16().count() > SHARE_LIMIT
                || post
                    .text
                    .split('@')
                    .skip(1)
                    .any(|s| !s.starts_with('\u{200b}'))
                || post.text.chars().any(|c| c.is_control() && c != '\n')
                || [
                    &post.title,
                    &post.author,
                    &post.character,
                    &post.model,
                    &post.prompt,
                ]
                .iter()
                .any(|s| !s.is_empty())
            {
                return Err(REJECTED.into());
            }
            body["content"] = json!(post.text);
            return Ok(body);
        }
        "character_art" => {
            let name = field(&post.character, 256)?;
            if name.is_empty() || book.is_empty() {
                return Err("community.character".into());
            }
            let mut caption = format!(
                "**New Character Art Generated!**\n\n📖 **Character:** {name}\n📚 **From:** {book}"
            );
            if !author.is_empty() {
                caption.push_str(&format!(" by {author}"));
            }
            if !post.model.is_empty() {
                caption.push_str(&format!("\n🤖 **AI Model:** {}", field(&post.model, 128)?));
            }
            if !post.prompt.is_empty() {
                caption.push_str(&format!("\n💭 **Prompt:** {}", field(&post.prompt, 500)?));
            }
            body["content"] = json!(field(&caption, 2000)?);
            body["fileName"] = json!("character.jpg");
            body["fileMimeType"] = json!("image/jpeg");
            false
        }
        "quote" => {
            if post.text.trim().is_empty() {
                return Err(REJECTED.into());
            }
            let mut fields = Vec::new();
            if !book.is_empty() {
                fields.push(json!({"name":"Book","value":book,"inline":true}));
            }
            if !author.is_empty() {
                fields.push(json!({"name":"Author","value":author,"inline":true}));
            }
            let excerpt = post.text.chars().take(2000).collect::<String>();
            let embed = json!({
                "title":"📚 New Quote Shared",
                "description":format!("\"{}\"",field(&excerpt,4094)?),
                "color":5814783,"fields":fields,
            });
            if post.destination.proxy {
                body["embeds"] = json!([embed]);
            } else if let Some(map) = embed.as_object() {
                body.as_object_mut().ok_or(INVALID)?.extend(map.clone());
            }
            body["fileName"] = json!("quote.png");
            body["fileMimeType"] = json!("image/png");
            true
        }
        _ => return Err(REJECTED.into()),
    };
    let bytes = picture(image, quote)?;
    body["fileBase64"] = json!(STANDARD.encode(bytes));
    Ok(body)
}

pub fn discord_post(db: &str, post: DiscordPost, image: &[u8]) -> Result<()> {
    if !post.approved {
        return Err("community.consent".into());
    }
    let client = Client::new(db)?;
    let target = destination(&client)?;
    if target.revision != post.destination.revision
        || target.url != post.destination.url
        || target.proxy != post.destination.proxy
    {
        return Err(STALE.into());
    }
    let bytes = serde_json::to_vec(&payload(&post, image)?).map_err(|_| INVALID)?;
    let mut headers = vec![
        ("Content-Type", "application/json"),
        ("Accept", "application/json"),
    ];
    let authorization;
    if !target.proxy {
        let key = &client.endpoint(Role::Auth, true)?.anon_key;
        authorization = Zeroizing::new(format!("Bearer {key}"));
        headers.push(("apikey", key.as_str()));
        headers.push(("Authorization", authorization.as_str()));
    }
    client.current()?;
    // One POST only. Ambiguous failures may already have reached Discord.
    let (status, _) = service_http::send_bytes_timeout(
        "POST",
        &target.url,
        &headers,
        Some(bytes),
        32 * 1024,
        Duration::from_secs(30),
    )
    .map_err(|_| PARTIAL)?;
    if status >= 500 || status == 408 {
        return Err(PARTIAL.into());
    }
    remote::success(status)?;
    client.current().map_err(|_| PARTIAL.into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn public_message_is_exact_bounded_and_attachment_free() {
        let names = (1..=6).map(|i| format!("Story {i}")).collect::<Vec<_>>();
        let text = message("favorites", "reader", "", "", 0, &names).expect("favorites");
        assert!(text.contains("Story 5"));
        assert!(!text.contains("Story 6"));
        let mut post = DiscordPost {
            kind: "share".into(),
            destination: DiscordDestination::default(),
            approved: true,
            text,
            title: String::new(),
            character: String::new(),
            author: String::new(),
            model: String::new(),
            prompt: String::new(),
        };
        let body = payload(&post, &[]).expect("text");
        assert_eq!(body["content"], post.text);
        assert!(body.get("fileBase64").is_none());
        assert!(payload(&post, &[1]).is_err());
        post.text = "@everyone".into();
        assert!(payload(&post, &[]).is_err());
        assert!(message("level", "address@example.test", "Reader", "", 1, &[]).is_err());
        let review =
            message("review", "reader", "<@123>", &"😀".repeat(150), 4, &[]).expect("review");
        assert!(review.contains("★★★★☆"));
        assert!(!review.contains("<@"));
        assert_eq!(review.matches('😀').count(), 140);
    }
}
