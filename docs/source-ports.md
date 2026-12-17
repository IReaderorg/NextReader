# Reviewed IReader reading rules

NextReader recognizes 61 of the 165 native package editions in the [published snapshot](https://github.com/IReaderorg/IReader-extensions/tree/13c305b18d6061dd185095f1d468b28d2ab76f1e). [MyDramaNovel and NovelDeGlace](extension-compatibility.md#reviewed-editions) have individual rules. Another 36 use a shared Madara adapter and 23 use the [additional text rules](#additional-text-editions) below. The other 104 entries, including all 12 flagged adult editions, stay in preview. The separate JavaScript catalogs use a different runtime.

The installed rules ship with NextReader. A catalog entry must match the package, exact decimal ID, name, language, version, numeric code, file names and adult flag. Catalog metadata cannot add a host, header, form or selector. NextReader never downloads or runs the APK or JAR. The published ID is authoritative. 21 of the 36 Madara source declarations use a different internal number.

## Madara behavior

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

## Additional text editions

| Package | Version | Published ID | HTTPS host | Rules |
| --- | --- | --- | --- | --- |
| `ireader.freewebnovel.en` | 2.21 | `3970612267773145070` | `freewebnovel.com` | FreeWebNovel |
| `ireader.mtlnovelen.en` | 2.2 | `8534701682490653111` | `www.mtlnovel.com` | MTL |
| `ireader.mtlnoveles.es` | 2.2 | `1239644387367325472` | `es.mtlnovel.com` | MTL |
| `ireader.mtlnovelfr.fr` | 2.2 | `8224812544459805883` | `fr.mtlnovel.com` | MTL |
| `ireader.mtlnovelin.in` | 2.2 | `1158147437730880777` | `id.mtlnovel.com` | MTL |
| `ireader.allnovel.en` | 2.1 | `4368737766418014452` | `allnovel.org` | AllNovel |
| `ireader.fanmtl.en` | 2.3 | `8296136693518469991` | `www.fanmtl.com` | ReadWN |
| `ireader.ltnovel.en` | 2.3 | `9215118415900410639` | `www.ltnovel.com` | ReadWN |
| `ireader.novelmt.en` | 2.3 | `8917153280498398435` | `www.novelmt.com` | ReadWN |
| `ireader.readwn.en` | 2.3 | `360679230228192343` | `www.readwn.com` | ReadWN |
| `ireader.wuxiabox.en` | 2.2 | `476516676913011994` | `www.wuxiabox.com` | ReadWN |
| `ireader.wuxiafox.en` | 2.2 | `9058184096799034760` | `www.wuxiafox.com` | ReadWN |
| `ireader.wuxiaspot.en` | 2.2 | `2105100932086724288` | `www.wuxiaspot.com` | ReadWN |
| `ireader.wuxiav.en` | 2.2 | `496739870442277884` | `www.wuxiav.com` | ReadWN |
| `ireader.wbnovel.in` | 2.2 | `6480076862656966258` | `wbnovel.com` | WbNovel |
| `ireader.chireads.fr` | 2.2 | `1419695535768666529` | `chireads.com` | Chireads |
| `ireader.coolnovel.en` | 2.2 | `6155709955353490564` | `www.novelcool.com` | CoolNovel |
| `ireader.indowebnovel.in` | 2.2 | `971142529064073327` | `indowebnovel.id` | IndoWebNovel |
| `ireader.noveltop1net.en` | 2.3 | `1838324541872303334` | `novelbin.com` | NovelTop1Net |
| `ireader.pawread.en` | 2.2 | `8494608835809223663` | `m.pawread.com` | Pawread |
| `ireader.royalroad.en` | 2.3 | `7901266723452589635` | `www.royalroad.com` | RoyalRoad |
| `ireader.scribblehub.en` | 2.4 | `1532879115917586894` | `www.scribblehub.com` | ScribbleHub |
| `ireader.webnovelsite.en` | 2.2 | `9209566972422369682` | `webnovel.site` | WebNovelSite |

- **ReadWN** uses the trending archive. Its search sends a single title of at most 512 UTF-16 units and fixed fields. Only a 302 or 303 response on that form can change the request to a same-origin GET. The upstream reader builds numbered links from the book URL and a count. NextReader requires a `.html` URL and a count from 1 through 10,000. The site can still remove a numbered chapter.
- **FreeWebNovel** uses the latest listing, paged title search and the site's JSON chapter archive, up to 32 pages of 200 entries each. The native edition shares an ID with the publisher's one JavaScript entry in this snapshot. Choosing the native edition uses local reading rules and requires no downloaded script.
- **MTL** uses the selected language host for the latest listing, title suggestions and the separate chapter directory. Search reads the first results group, capped at 250 rows. The site supplies chapter listings newest first, so the reader reverses them.
- **AllNovel** uses a numeric book ID to retrieve chapter options. When the ID is missing or a successful response has no options, it uses the inline list. A failed network request surfaces a source error.
- **WbNovel** reads the latest archive and title search, and reverses the inline chapter list using the publisher's default chapter sort.

- **Chireads**, **IndoWebNovel**, **CoolNovel** and **RoyalRoad** read inline chapter lists. The RoyalRoad reader extracts text. Inline illustrations remain unavailable.
- **Pawread** reads a literal root-relative link from a chapter item. It never executes an event handler.
- **NovelTop1Net** uses the page's numeric ID to load chapter links. **ScribbleHub** submits a fixed releases form for a numeric series ID. **WebNovelSite** posts only to the chapter-list endpoint under a validated novel, book or series slug. Neither form follows redirects.

All HTML and JSON requests keep the 2 MiB transport limit and same-origin HTTPS policy. The JSON adapters also bound nesting and collection sizes before decoding. Every result passes through the same link validation and cover policy. Category and region filters remain unavailable.

## Listing choices

46 native editions expose multiple lists. Title search uses the publisher's separate search path. Changing a list leaves the approved installation, source ID and origin intact.

| Rules | Default | Other lists |
| --- | --- | --- |
| Madara | Latest | Alphabetical, trending, most viewed |
| FreeWebNovel | Latest | Popular, new novels |
| MTL | Latest | Popular |
| WbNovel and WebNovelSite | Latest | Trending, new, most viewed, rating |
| CoolNovel | Latest | Popular, new |
| RoyalRoad | Latest updates | Trending, best rated, popular, complete, weekly popular, new releases, rising stars, Writathon |
| ScribbleHub | Popular | Latest |

The upstream Madara template maps New back to Latest and spells its rating value `raing`. Both choices are withheld until the upstream behavior can be verified.

## Verification

The [upstream Madara template](https://github.com/IReaderorg/IReader-extensions/blob/758284b5800ddfc1e03d328786596d6c969a7171/sources/multisrc/madara/main/src/ireader/madara/Madara.kt), source declarations and generator inputs are pinned by Git blob ID in `tool/sources/check_ports.dart`. Run the [offline checks](extension-compatibility.md#attribution-and-verification) from `app`. They compare the published index to the exact allowlist and exercise browse, search, details, chapter forms and text extraction against synthetic responses for every entry. No live site availability is implied.
