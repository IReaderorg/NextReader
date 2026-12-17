# Reviewed IReader reading rules

NextReader recognizes 38 of the 165 native package editions in the [published snapshot](https://github.com/IReaderorg/IReader-extensions/tree/13c305b18d6061dd185095f1d468b28d2ab76f1e). [MyDramaNovel and NovelDeGlace](extension-compatibility.md#reviewed-editions) have individual rules. The 36 text sources below share a Madara adapter. The other 127 entries, including all 12 flagged adult editions, stay in preview. The separate JavaScript catalogs use a different runtime.

The installed rules ship with NextReader. A catalog entry must match the package, exact decimal ID, name, language, version, numeric code, file names and adult flag. Catalog metadata cannot add a host, header, form or selector. NextReader never downloads or runs the APK or JAR. The published ID is authoritative. 21 of the 36 Madara source declarations use a different internal number.

## Shared behavior

- Browse the latest titles in the archive below. The first request uses the archive directory. Later requests append `page/<number>/`.
- Search the site with an encoded title and the upstream WordPress filters. Read the title, author's display name and synopsis on the details page.
- When a numeric book ID is present, send the fixed `manga_get_chapters` form to `/wp-admin/admin-ajax.php`. An empty chapter list permits one retry at `/ajax/chapters/`. Use inline entries if the ID is missing or both responses have no entries. A rejected HTTP request stops the operation.
- Deduplicate chapter links, reject cross-origin URLs and reverse the newest-first list. Extract visible paragraphs from left-to-right and right-to-left chapter containers and retain the chapter heading.
- The transport accepts the approved HTTPS origin only, with an 18-second timeout per request and a 2 MiB limit per HTML response. The chapter form never follows redirects or forwards credentials. Native requests use the reviewed user agent and site origin as the referrer.
- Reviewed image fields can provide an optional cover URL. Discovery only returns same-origin candidates and leaves downloading to the caller. The transport checks the declared JPEG or PNG type, matching signature and 4 MiB streamed size before the native image decoder validates the file.
- These rules cover public text. Login, paid chapters, comics and site-specific settings remain outside this adapter. Pages requiring JavaScript or a browser challenge can fail.

## Madara editions

| Package | Version | Published ID | HTTPS host | Archive |
| --- | --- | --- | --- | --- |
| `ireader.armtl.ar` | 2.2 | `2849828800266938903` | `ar-mtl.club` | `/novel/` |
| `ireader.bonnovel.en` | 2.1 | `2333798197559718091` | `bonnovel.com` | `/novel/` |
| `ireader.boxnovel.en` | 2.2 | `7944537582591806060` | `boxnovel.com` | `/novel/` |
| `ireader.clicknovel.en` | 2.3 | `54364737947706668` | `clicknovel.net` | `/novel/` |
| `ireader.cratenovel.en` | 2.3 | `7189516452515805356` | `cratenovel.com` | `/novel/` |
| `ireader.fantasyworldonline.en` | 2.1 | `8647163629065721427` | `www.f-w-o.com` | `/novel/` |
| `ireader.fenrirtranslations.en` | 2.1 | `1327181612556208781` | `fenrirtranslations.com` | `/novel/` |
| `ireader.firstkissnovel.en` | 2.2 | `9156701735617666710` | `1stkissnovel.love` | `/novel/` |
| `ireader.foxaholic.multi` | 2.1 | `6724672701508730673` | `foxaholic.com` | `/novel/` |
| `ireader.freefullnovel.en` | 2.1 | `527839248443933967` | `freefullnovel.com` | `/novel/` |
| `ireader.freenovel.en` | 2.2 | `2254821738872597124` | `freenovel.me` | `/novel/` |
| `ireader.lightnovelheaven.en` | 2.2 | `325496543424009435` | `lightnovelheaven.com` | `/series/` |
| `ireader.lnmtlfr.fr` | 2.1 | `1123819821847037987` | `lnmtlfr.com` | `/novel/` |
| `ireader.lunarletters.en` | 2.2 | `456874262407358433` | `www.lunarletters.com` | `/series/` |
| `ireader.massnovel.fr` | 2.1 | `8287940850852350427` | `massnovel.fr` | `/novel/` |
| `ireader.meionovel.in` | 2.3 | `8515552738858372359` | `meionovel.id` | `/novel/` |
| `ireader.mixednovelnet.en` | 2.1 | `869193328628467512` | `mixednovel.net` | `/novel/` |
| `ireader.morenovel.in` | 2.3 | `1593827716174730771` | `morenovel.net` | `/novel/` |
| `ireader.mtlnovelclub.en` | 2.3 | `1237722447688444845` | `mtlnovel.club` | `/novel/` |
| `ireader.myboxnovel.en` | 2.1 | `5790249646776885579` | `myboxnovel.com` | `/novel/` |
| `ireader.mysticalseries.en` | 2.3 | `107236148391477817` | `mysticalseries.com` | `/novel/` |
| `ireader.neosekaitranslations.en` | 2.2 | `3148538527760704097` | `www.neosekaitranslations.com` | `/novel/` |
| `ireader.newnovelorg.en` | 2.1 | `6248476999710063148` | `newnovel.org` | `/novel/` |
| `ireader.novel4up.ar` | 2.3 | `2811323081963026244` | `novel4up.com` | `/novel/` |
| `ireader.novelmultiverse.en` | 2.2 | `7362702157956218287` | `www.novelmultiverse.com` | `/novel/` |
| `ireader.noveltranslate.en` | 2.2 | `7757870478899123755` | `noveltranslate.com` | `/novel/` |
| `ireader.onekissnovel.en` | 2.1 | `3356054362536333166` | `1stkissnovel.org` | `/novel/` |
| `ireader.randomnovel.en` | 2.1 | `8863216505293688826` | `randomnovel.com` | `/novel/` |
| `ireader.readwebnovels.en` | 2.3 | `9174866830202346832` | `readwebnovels.net` | `/novel/` |
| `ireader.sleepytranslations.en` | 2.2 | `4241748576174736976` | `sleepytranslations.com` | `/series/` |
| `ireader.sonicmtl.en` | 2.3 | `6617238382094245814` | `www.sonicmtl.com` | `/novel/` |
| `ireader.turkcelightnovels.tu` | 2.3 | `6268824866070402479` | `turkcelightnovels.com` | `/light-novel/` |
| `ireader.usefulnovel.en` | 2.1 | `1660609925621122556` | `usefulnovel.com` | `/novel/` |
| `ireader.webnovelover.en` | 2.3 | `1868935542606851810` | `www.webnovelover.com` | `/novel/` |
| `ireader.zetrotranslation.en` | 2.1 | `2826105369931651814` | `zetrotranslation.com` | `/novel/` |
| `ireader.zinnovel.en` | 2.2 | `6099353536715341961` | `zinnovel.com` | `/manga/` |

## Verification

The [upstream Madara template](https://github.com/IReaderorg/IReader-extensions/blob/758284b5800ddfc1e03d328786596d6c969a7171/sources/multisrc/madara/main/src/ireader/madara/Madara.kt), source declarations and generator inputs are pinned by Git blob ID in `tool/sources/check_ports.dart`. Run the [offline checks](extension-compatibility.md#attribution-and-verification) from `app`. They compare the published index to the exact allowlist and exercise browse, search, details, chapter forms and text extraction against synthetic responses for every entry. No live site availability is implied.
