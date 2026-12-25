use super::*;

fn reading_stats(conn: &Connection) -> Result<Value, String> {
    let today: i64 = conn
        .query_row(
            "SELECT CAST(julianday(date('now','localtime'))-2440587.5 AS INTEGER)",
            [],
            |r| r.get(0),
        )
        .map_err(storage)?;
    let mut statement = conn
        .prepare(include_str!("../../statistics/daily.sql"))
        .map_err(storage)?;
    let mut rows = statement.query([today]).map_err(storage)?;
    let (mut elapsed, mut chapters, mut books) = (0_i64, 0_i64, 0_i64);
    let (mut last, mut streak, mut longest) = (0_i64, 0, 0);
    while let Some(row) = rows.next().map_err(storage)? {
        let day: i64 = row.get(0).map_err(storage)?;
        elapsed += row.get::<_, i64>(1).map_err(storage)?;
        chapters += row.get::<_, i64>(4).map_err(storage)?;
        books += row.get::<_, i64>(5).map_err(storage)?;
        streak = if day == last + 1 { streak + 1 } else { 1 };
        longest = longest.max(streak);
        last = day;
    }
    if last + 1 < today {
        streak = 0;
    }
    Ok(json!({
        "minutes":elapsed / 60_000, "chapters":chapters, "booksCompleted":books,
        "streak":streak, "longestStreak":longest, "lastReadDate":last * 86_400_000
    }))
}

fn metadata(conn: &Connection, book: &Book, budget: &mut Budget) -> Result<Value, String> {
    let mut categories = Vec::new();
    let mut statement = conn
        .prepare_cached(
            "SELECT name FROM membership JOIN categories ON id=category_id
         WHERE book_id=?1 ORDER BY category_id LIMIT ?2",
        )
        .map_err(storage)?;
    let names = statement
        .query_map(params![book.id, BOOKS as u32 + 1], |r| {
            r.get::<_, String>(0)
        })
        .map_err(storage)?;
    for name in names {
        if categories.len() == BOOKS {
            return Err(LIMIT.into());
        }
        let name = name.map_err(storage)?;
        if name.len() > 1024 {
            return Err(LIMIT.into());
        }
        categories.push(name);
    }
    let item = conn.prepare_cached(
        "SELECT title,author,favorite,publication_status,coalesce(l.synopsis,''),l.genres_json,
            CAST(round(coalesce(last_updated,0)*1000) AS INTEGER),
            (SELECT count(*) FROM chapters WHERE book_id=b.id AND available=1 AND l.book_id IS NOT NULL)
         FROM books b LEFT JOIN linked_books l ON l.book_id=b.id WHERE b.id=?1"
    ).map_err(storage)?.query_row([book.id], |r| {
        let genres = crate::data::similar_titles::decode(r.get(5)?)?.unwrap_or_default();
        Ok(json!({
            "globalId":book.global, "sourceId":book.source, "key":book.key,
            "title":r.get::<_,String>(0)?, "author":r.get::<_,String>(1)?,
            "favorite":r.get::<_,bool>(2)?, "status":r.get::<_,i64>(3)?,
            "description":r.get::<_,String>(4)?, "genres":genres,
            "lastModified":r.get::<_,i64>(6)?, "categories":categories,
            "downloadedChapterCount":r.get::<_,i64>(7)?
        }))
    }).map_err(storage)?;
    budget.charge(&item)?;
    Ok(item)
}

pub(super) fn project(conn: &Connection, options: &PersonalSelection) -> Result<Value, String> {
    let mut manifest = json!({});
    if !options.books && !options.chapters && !options.progress {
        return Ok(manifest);
    }
    let mut budget = Budget(BYTES);
    if options.books {
        let mut categories = Vec::new();
        let sort =
            crate::data::category_rules::order::sort(conn).map_err(|_| "personal.storage")?;
        let mut statement = conn
            .prepare(&format!(
                "SELECT c.id,c.name FROM categories c ORDER BY {sort} LIMIT ?1"
            ))
            .map_err(storage)?;
        let mut rows = statement.query([BOOKS as u32 + 1]).map_err(storage)?;
        while let Some(row) = rows.next().map_err(storage)? {
            if categories.len() == BOOKS {
                return Err(LIMIT.into());
            }
            let item = json!({
                "categoryId":row.get::<_,i64>(0).map_err(storage)?,
                "name":row.get::<_,String>(1).map_err(storage)?, "order":categories.len()
            });
            budget.charge(&item)?;
            categories.push(item);
        }
        manifest["categories"] = Value::Array(categories);
    }
    let (mut books, mut chapters, mut progress) = (Vec::new(), Vec::new(), Vec::new());
    let mut seen = HashSet::new();
    let (chapter_key, legacy) = chapter_sql(conn)?;
    let mut select = conn
        .prepare(&format!(
            "SELECT c.ordinal,{chapter_key},c.title,c.was_read,c.bookmarked,l.uploaded_at_ms,
                CAST(round(c.added_at*1000) AS INTEGER), c.available,
                CASE WHEN ?2 AND c.available AND l.chapter_url IS NOT NULL
                     AND NOT EXISTS(SELECT 1 FROM chapter_image_sets i
                           WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal)
                     THEN c.body END
         FROM chapters c LEFT JOIN linked_chapters l USING(book_id,ordinal) {legacy}
         WHERE c.book_id=?1 AND (?3 OR c.ordinal=?4) ORDER BY c.ordinal LIMIT ?5"
        ))
        .map_err(storage)?;
    for book in library(conn)? {
        if options.books {
            books.push(metadata(conn, &book, &mut budget)?);
        }
        if !options.chapters && !(options.progress && book.stamp > 0) {
            continue;
        }
        let mut rows = select
            .query(params![
                book.id,
                options.chapters && options.content,
                options.chapters,
                book.chapter,
                (CHAPTERS - chapters.len() + 1) as u32
            ])
            .map_err(storage)?;
        while let Some(row) = rows.next().map_err(storage)? {
            if chapters.len() == CHAPTERS {
                return Err(LIMIT.into());
            }
            let ordinal: u32 = row.get(0).map_err(storage)?;
            let link: Option<String> = row.get(1).map_err(storage)?;
            let key = book.chapter_key(ordinal, link.as_deref());
            let global = format!("{}|{key}", book.source);
            if !seen.insert(global.clone()) {
                return Err(CONFLICT.into());
            }
            if options.progress
                && book.stamp > 0
                && book.chapter == ordinal
                && row.get::<_, bool>(7).map_err(storage)?
            {
                let item = json!({
                    "bookGlobalId":book.global, "chapterKey":key, "chapterGlobalId":global,
                    "progress":book.progress, "lastRead":book.stamp, "lastModified":book.stamp
                });
                budget.charge(&item)?;
                progress.push(item);
            }
            if !options.chapters {
                continue;
            }
            let name: String = row.get(2).map_err(storage)?;
            if name.trim().is_empty() {
                return Err(INVALID.into());
            }
            let mut item = json!({
                "globalId":global, "bookGlobalId":book.global, "key":key, "name":name,
                "sourceOrder":ordinal, "read":row.get::<_,bool>(3).map_err(storage)?,
                "bookmark":row.get::<_,bool>(4).map_err(storage)?,
                "dateUpload":row.get::<_,Option<i64>>(5).map_err(storage)?.unwrap_or(0).max(0),
                "dateFetch":row.get::<_,i64>(6).map_err(storage)?.max(0)
            });
            if let Some(text) = row.get::<_, Option<String>>(8).map_err(storage)?
                && !text.trim().is_empty()
            {
                if text.len() > budget.0 {
                    return Err(LIMIT.into());
                }
                crate::domain::linked::validate_text(&text).map_err(|_| INVALID)?;
                item["content"] = Value::String(json!([{"type":TEXT,"text":text}]).to_string());
            }
            budget.charge(&item)?;
            chapters.push(item);
        }
    }
    if options.books {
        manifest["books"] = Value::Array(books);
    }
    if options.chapters {
        manifest["chapters"] = Value::Array(chapters);
    }
    if options.progress {
        manifest["progress"] = Value::Array(progress);
        manifest["readingStats"] = reading_stats(conn)?;
    }
    Budget(BYTES).charge(&manifest)?;
    Ok(manifest)
}
