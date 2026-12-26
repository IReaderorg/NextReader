use super::{EPOCH, Error, Preset, Recipe, checkpoint};
use crate::{
    data::{
        linked::{INSERT_CHAPTER_LINK, INSERT_LINK, linked_digest},
        restore::INSERT_CHAPTER,
    },
    domain::book_digest,
};
use rusqlite::{Connection, params};

// Inert identifiers for linked rows. No executable source or approval is installed.
pub(super) const SOURCE: &str = "fixture.synthetic";

fn title(preset: Preset, id: u32, linked: bool) -> String {
    match preset {
        Preset::Rtl if id % 2 == 1 => format!("سفر به دریا {id}"),
        Preset::Rtl => format!("رحلة إلى البحر {id}"),
        Preset::Accessibility => format!(
            "A mariner's guide to the coasts, lighthouses and quiet harbors of the northern islands, volume {id}"
        ),
        _ if linked => format!("Lantern {id:05}"),
        _ => format!("Chronicle {id:05}"),
    }
}

fn passage(recipe: Recipe, id: u32, ordinal: u32) -> String {
    let n = ordinal + 1;
    let mut body = match recipe.preset {
        Preset::Rtl if ordinal.is_multiple_of(2) => {
            format!("فصل {n} — قایقی کوچک در سپیده‌دم از بندر گذشت.\nچراغ هنوز روشن بود.")
        }
        Preset::Rtl => format!("الفصل {n} — عبر قارب صغير الميناء قبل الفجر.\nكان المصباح مضاءً."),
        Preset::Reader => match ordinal {
            0 => "Dawn.".to_owned(),
            1 => "“Where now?”\n\n灯台へ。\n\nبه سوی فانوس دریایی.\n\n⚓".to_owned(),
            _ => "The tide had turned. A gull skimmed the water and flew out to sea.\n\n"
                .repeat(1_024),
        },
        Preset::Translation => format!("Chapter {n}. The boat reached the harbor.\n\n海辺の灯り。"),
        Preset::Speech => format!(
            "Passage {n}. Are we there yet?\n\nListen. The bell rings twice, then the fog lifts."
        ),
        _ => format!("Volume {id}, chapter {n}. A small boat crossed the harbor before dawn."),
    };
    if recipe.seed != 0 {
        // Vary the whole corpus reproducibly while keeping the selective title
        // search and book/chapter IDs stable across benchmark configurations.
        let variant = recipe
            .seed
            .wrapping_mul(2_654_435_761)
            .wrapping_add(id.rotate_left(11))
            ^ n;
        body.push_str(&format!("\n\nLog entry {variant:08x}."));
    }
    body
}

pub(super) fn insert(
    conn: &Connection,
    recipe: Recipe,
    cancelled: &mut impl FnMut() -> bool,
) -> Result<(), Error> {
    let mut category = conn.prepare("INSERT INTO categories(id,name) VALUES(?1,?2)")?;
    for id in 1..=recipe.categories {
        if id % 128 == 1 {
            checkpoint(cancelled)?;
        }
        category.execute(params![id, format!("Collection {id:05}")])?;
    }
    let mut membership =
        conn.prepare("INSERT INTO membership(book_id,category_id) VALUES(?1,?2)")?;
    let mut book = conn.prepare(
        "INSERT INTO books(id,digest,title,author,chapter_count) VALUES(?1,?2,?3,?4,?5)",
    )?;
    let mut link = conn.prepare(INSERT_LINK)?;
    let mut chapter = conn.prepare(INSERT_CHAPTER)?;
    let mut chapter_link = conn.prepare(INSERT_CHAPTER_LINK)?;
    for id in 1..=recipe.books {
        checkpoint(cancelled)?;
        let linked = id % 10 == 1 && recipe.preset != Preset::Offline;
        let name = title(recipe.preset, id, linked);
        let author = format!("Author {:03}", id % 128);
        let url = format!("https://fixture.invalid/book/{id}");
        let count =
            recipe.chapters / recipe.books + u32::from(id <= recipe.chapters % recipe.books);
        // Keep only one bounded manuscript in memory for the canonical digest.
        let mut rows = Vec::with_capacity(count as usize);
        for ordinal in 0..count {
            let body = if linked && ordinal + 1 == count {
                String::new()
            } else {
                passage(recipe, id, ordinal)
            };
            rows.push((format!("Chapter {}", ordinal + 1), body));
        }
        let digest = if linked {
            linked_digest(SOURCE, &url)
        } else {
            book_digest(
                &name,
                &author,
                rows.iter().map(|(h, b)| (h.as_str(), b.as_str())),
            )
            .map_err(|_| Error::Contract)?
        };
        book.execute(params![id, &digest[..], name, author, count])?;
        if linked {
            link.execute(params![id, SOURCE, url, ""])?;
        }
        if recipe.categories > 0 {
            membership.execute(params![id, 1 + (id - 1) % recipe.categories])?;
        }
        for (index, (heading, body)) in (0..count).zip(rows) {
            if index.is_multiple_of(128) {
                checkpoint(cancelled)?;
            }
            let added = EPOCH + i64::from(id) * 10 + i64::from(index);
            chapter.execute(params![
                id,
                index,
                heading,
                body,
                false,
                !body.is_empty(),
                false,
                added,
                0,
                None::<i64>,
            ])?;
            if linked {
                chapter_link.execute(params![
                    id,
                    index,
                    format!("{url}/{}", index + 1),
                    None::<i64>
                ])?;
            }
        }
    }
    Ok(())
}
