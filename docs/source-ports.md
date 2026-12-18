# Reviewed IReader reading rules

NextReader recognizes 108 of the 165 native package editions in the [published snapshot](https://github.com/IReaderorg/IReader-extensions/tree/13c305b18d6061dd185095f1d468b28d2ab76f1e). [MyDramaNovel and NovelDeGlace](extension-compatibility.md#reviewed-editions) have individual rules. Another 36 use a shared Madara adapter and 70 use the [additional text rules](#additional-text-editions) below. Six reviewed editions carry the publisher's adult flag and require an explicit opt-in. The other 57 entries, including six flagged editions, stay in preview. The separate JavaScript catalogs use a different runtime.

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
| `ireader.allnovelfull.en` | 2.4 | `3273374795580060030` | `novgo.net` | AllNovelFull |
| `ireader.arnovel.ar` | 2.6 | `3293873882157672578` | `ar-no.com` | ArNovel |
| `ireader.jaomix.ru` | 2.1 | `6614572977670855607` | `jaomix.ru` | Jaomix |
| `ireader.leafstudio.en` | 2.1 | `1363176977577976580` | `leafstudio.site` | LeafStudio |
| `ireader.novelfull.en` | 2.9 | `1811616907726599068` | `novelfull.com` | NovelFull |
| `ireader.novelhall.en` | 2.1 | `8288303759567562418` | `novelhall.com` | NovelHall |
| `ireader.rewayahfans.ar` | 2.5 | `3980836936578107254` | `rewayahfans.net` | Rewayahfans |
| `ireader.rewayatfans.ar` | 2.3 | `3083109954792853783` | `rewayatfans.com` | Rewayatfans |
| `ireader.translatinotaku.en` | 2.1 | `7147657071576330951` | `translatinotaku.net` | TranslatinOtaku |
| `ireader.brightnovels.en` | 2.1 | `5063535590230494450` | `brightnovels.com` | BrightNovels |
| `ireader.wattpad.en` | 2.1 | `4553407678232489809` | `www.wattpad.com` | Wattpad |
| `ireader.wuxiaclick.en` | 2.2 | `8205328871368913707` | `wuxia.click` | WuxiaClick |
| `ireader.novebo.tu` | 2.2 | `33619062789468770` | `novebo.com` | Novebo |
| `ireader.novelgecesi.tu` | 2.2 | `525740147206608797` | `www.novelgecesi.com` | NovelGecesi |
| `ireader.realmnovel.ar` | 2.6 | `9155405429017944360` | `realmnovel.com` | Realmnovel |
| `ireader.kakuyomu.jp` | 2.2 | `1867775413125979803` | `kakuyomu.jp` | Kakuyomu |
| `ireader.novelbin.en` | 2.4 | `1876355330276701201` | `novelbin.com` | NovelBin |
| `ireader.readnovelfull.en` | 2.4 | `2528364313208007455` | `readnovelfull.com` | ReadNovelFull |
| `ireader.tsundoku.pt` | 2.1 | `4543668598314739675` | `tsundoku.com.br` | Tsundoku |
| `ireader.tunovelaligera.es` | 2.1 | `948400227371517555` | `tunovelaligera.com` | TuNovelaLigera |
| `ireader.novel543.zh` | 2.1 | `4061570483653548699` | `www.novel543.com` | Novel543 |
| `ireader.quanben.zh` | 2.1 | `4712328156844803272` | `www.quanben.io` | Quanben |
| `ireader.shu69.zh` | 2.1 | `3737326052029995756` | `www.69shu.xyz` | Shu69 |
| `ireader.sunovels.ar` | 2.5 | `4644508340445345656` | `sunovels.com` | Sunovels |
| `ireader.fenrir.en` | 2.11 | `1971001510155696709` | `fenrirealm.com` | Fenrir |
| `ireader.fenrirrealm.en` | 2.1 | `5570959485715163161` | `fenrirealm.com` | FenrirRealm |
| `ireader.fenrirscans.tu` | 2.1 | `3038477531460102180` | `fenrirscans.com` | FenrirScans |
| `ireader.novelokur.tu` | 2.1 | `7538357009551148185` | `novelokur.com.tr` | NovelOkur |
| `ireader.webnovel.en` | 2.2 | `2969574715769350777` | `www.webnovel.com` | Webnovel |
| `ireader.webnovelcom.en` | 2.9 | `1917247548522700447` | `www.webnovel.com` | WebNovelCom |
| `ireader.novelsonline.en` | 2.1 | `3828938891924570401` | `novelsonline.org` | NovelsOnline |
| `ireader.lightnovelsme.en` | 2.7 | `6348192593570527696` | `lightnovels.me` | LightNovelsMe |
| `ireader.ranobes.en` | 2.12 | `7992304614005451099` | `ranobes.top` | Ranobes |
| `ireader.ranobes.ru` | 2.3 | `2142278276308964093` | `ranobes.com` | Ranobes |
| `ireader.novelarab.ar` | 2.3 | `3940288497625517554` | `novelarab.com` | NovelArab |
| `ireader.wuxiaworldsite.en` | 2.11 | `2450173456282426491` | `wuxiaworld.site` | WuxiaWorldSite |
| `ireader.wuxiaworldsiteco.en` | 2.9 | `1109443794350718243` | `wuxiaworldsite.co` | WuxiaWorldSiteco |
| `ireader.kaystranslations.en` | 2.1 | `6907172317408571137` | `kaystls.site` | KaysTranslations |
| `ireader.seanovel.ar` | 2.3 | `7953088418839296694` | `seanovel.org` | SeaNovel |
| `ireader.arabnovels.ar` | 2.2 | `7557029473695664746` | `arabnovels.com` | ArabNovels |
| `ireader.novelfire.en` | 2.23 | `7165539527173321330` | `novelfire.net` | Novelfire |
| `ireader.wuxiaworld.en` | 2.4 | `6540843430852844328` | `www.wuxiaworld.com` | Wuxiaworld |
| `ireader.novelonline.en` | 2.2 | `8534783734268209516` | `novelsonline.net` | NovelOnline |
| `ireader.kolnovel.ar` | 2.7 | `1070515268391361388` | `kolnovel.com` | KolNovel |
| `ireader.mtlarabic.ar` | 2.3 | `773701570674721233` | `mtlarabic.com` | MtlArabic |
| `ireader.galaxynovels.ar` | 2.11 | `764266148474396018` | `galaxynovels.com` | GalaxyNovels |
| `ireader.noveltime.ar` | 2.3 | `5671794839356442001` | `novltime.com` | NovelTime |

- **ReadWN** uses the trending archive. Its search sends a single title of at most 512 UTF-16 units and fixed fields. Only a 302 or 303 response on that form can change the request to a same-origin GET. The upstream reader builds numbered links from the book URL and a count. NextReader requires a `.html` URL and a count from 1 through 10,000. The site can still remove a numbered chapter.
- **FreeWebNovel** uses the latest listing, paged title search and the site's JSON chapter archive, up to 32 pages of 200 entries each. The native edition shares an ID with the publisher's one JavaScript entry in this snapshot. Choosing the native edition uses local reading rules and requires no downloaded script.
- **MTL** uses the selected language host for the latest listing, title suggestions and the separate chapter directory. Search reads the first results group, capped at 250 rows. The site supplies chapter listings newest first, so the reader reverses them.
- **AllNovel** uses a numeric book ID to retrieve chapter options. When the ID is missing or a successful response has no options, it uses the inline list. A failed network request surfaces a source error.
- **WbNovel** reads the latest archive and title search, and reverses the inline chapter list using the publisher's default chapter sort.

- **Chireads**, **IndoWebNovel**, **CoolNovel** and **RoyalRoad** read inline chapter lists. The RoyalRoad reader extracts text. Inline illustrations remain unavailable.
- **Pawread** reads a literal root-relative link from a chapter item. It never executes an event handler.
- **NovelTop1Net** uses the page's numeric ID to load chapter links. **ScribbleHub** submits a fixed releases form for a numeric series ID. **WebNovelSite** posts only to the chapter-list endpoint under a validated novel, book or series slug. Neither form follows redirects.

- **LeafStudio** selects public chapters. **Jaomix** and **NovelHall** extract bylines in the source language. **Rewayatfans** and **Rewayahfans** use separate Arabic archive rules and preserve links in document order.
- **AllNovelFull** follows the next link only when it points to the same book's next page. **NovelFull** reads the site's zero-based final page number. Both stop after 32 chapter pages.
- **ArNovel** and **TranslatinOtaku** load the book's own chapter endpoint. Their POST path accepts only reviewed route names and a single book slug. The parser skips rows marked as locked or premium. TranslatinOtaku also requires each chapter link to be inside the book's URL.

- **BrightNovels** reads the page's inert JSON data and requests the free chapter list. It skips premium rows and refuses a locked chapter response.
- **Wattpad** uses the public story API. Story links and part IDs must match. Its own rules exclude paid, mature and locked entries. Chapter reads use visible story paragraphs.
- **WuxiaClick** parses the JSON data block without executing scripts. It checks the requested novel and page against each response, accepts up to 32 pages and sorts by chapter number. Covers on another host remain unavailable.

- **Novebo** pages the zero-based Turkish catalog and verifies the two-part cursor before fetching each chapter page. It excludes rows marked for purchase.
- **NovelGecesi** follows consecutive chapter pages under the selected series, rejects empty or repeated pages and filters by title. Its public listings stop at page 50.
- **Realmnovel** keeps open Arabic chapter links in document order. It rejects other books, suppresses navigation labels and uses the chapter number from each approved URL.

- **Kakuyomu** reads the default all-time ranking, title search and episode references in the embedded Apollo data without running scripts. The text reader preserves headings and the base characters of Japanese ruby annotations. Inline images and vocalization hints are omitted.

- **NovelBin** and **ReadNovelFull** require the mature-source preference. They validate book-specific chapter paths and sort public chapters by number. ReadNovelFull uses a numeric ID for its archive. Browser challenges and script-dependent pages can prevent reading.
- **Tsundoku** restricts search to novels. **TuNovelaLigera** reads numbered archive pages in sequence. Both retain the site's chapter order and require the same preference.
- The decoder checks the publisher flag against separate allowlists for regular and opt-in editions. Changing or omitting the flag on a reviewed opt-in entry cannot activate it through the regular rules. The optional live verifier skips flagged editions entirely.

- **Novel543** supports title or numeric work lookup and honors the directory's chapter sort. **Quanben** normalizes AMP links and sorts numeric chapter files within the selected work. Both remove navigation and advertising text before reading.
- **Shu69** sends a single title field to its public search form. It refuses redirects from that form and follows same-origin chapter indexes only.

- **Sunovels** supports Arabic title lookup, the default library and completed or new lists. It fetches at most 32 public chapter pages. It uses the site's visible text and metadata fields. Script-derived cover fallbacks are unavailable.

- **Fenrir** and **FenrirRealm** share a public host. Their identities and search parameters stay distinct. Both exclude chapters marked locked, retain the volume path and sort by numeric volume and chapter. This corrects the older edition's alphabetical ordering of numbered chapters.

- **FenrirScans** and **NovelOkur** require the mature-source preference. Their public archive forms are confined to the reviewed WordPress endpoint. The parser reads a short-lived form value on each request, never evaluates scripts and never persists that value. It stops on login pages, missing fields, mismatched page numbers or repeated chapter pages. The form client refuses redirects, credentials and cookies.

- **Webnovel** and **WebNovelCom** share the same website and preserve separate IDs, title searches, metadata and default lists. Both read the public catalog in volume order and skip locked rows. WebNovelCom supports the publisher's `fanfic` search prefix. Paid chapters, account features and images from third-party hosts remain unavailable.

- **NovelsOnline** uses the top novels list and its same-origin public search form. It keeps the publisher's chapter order and joins the author list without including illustrators. This rule is specific to `novelsonline.org`. The `novelsonline.net` edition uses a different catalog contract.

- **LightNovelsMe** uses 20-item listing offsets and the single title-search endpoint. It parses the embedded public JSON without running the page. It checks the novel slug and rejects incomplete or repeated chapter lists. The publisher requests up to 5,000 rows. Response, JSON and collection limits also apply.

- **Ranobes** has separate Russian and English adapters. The Russian edition reads public HTML, excluding navigation links. The English edition reads up to 32 numbered chapter pages, checking each book ID, page count and chapter ID before reversing the complete list. Both editions require readable text in the response.

- **NovelArab** reads public text chapters within the selected book. The site also offers comics. When a response contains publisher-marked image pages, the adapter explains that it requires an image reader.

- **WuxiaWorldSite** uses the Madara chapter parser and its own latest and popular lists. It submits an empty form to the selected novel's chapter endpoint. If the publisher returns an empty list, the fallback is restricted to the same checked novel path.

- **WuxiaWorldSiteco** uses a separate website. A read-only listing form requests six books by update time or views. Search and the full chapter directory use GET. The directory ID must be numeric, and the duplicated title paragraph is dropped from the reader.

- **KaysTranslations** offers popular and recently updated public titles. Each additional listing request uses a fresh value from the public browse page. The title form sends at least two characters. Book details contain an inert JSON chapter list. The adapter orders rows by time and ID before excluding the locked tail. Invalid lock counts stop the import.

- **SeaNovel** filters the Arabic and original titles locally on each 50-book page. It retrieves up to 32 numbered offsets of 100 chapters, validating the reported continuation and rejecting repeated IDs. Its reader accepts visible text inside the public reader or chapter container. Pages requiring browser rendering or sign-in remain unavailable.

- **ArabNovels** filters the public catalog locally. It reads the publisher's public chapter index and chapter-body text records from the server-rendered page without executing scripts. A returned index replaces fallback links, including any entries marked locked. UTF-8 byte lengths are checked before rendering the text.

- **Novelfire** uses public ranking, latest and keyword pages. The adapter requests up to 32 pages of 100 chapters per book, rejects repeated or missing pages and stops on a verification challenge. Browser-based sign-in, retries requiring cookies and the publisher-specific chapter cache are unavailable.

- **Wuxiaworld** uses its official catalog and title search. Only active titles marked free enter the public reader. Details and chapters use the publisher's HTML selectors. A chapter list requiring sign-in or browser rendering will fail. This edition does not use the similarly named websites' chapter forms.

- **NovelOnline** on `novelsonline.net` uses top-rated and most-viewed lists. Its published search URL has no query slot, so NextReader filters the names returned by that page locally. This can miss titles outside the returned list.

- **KolNovel** supports public listings, search and the all-volumes HTML directory. It uses the public paginated fallback of the publisher's adapter. If the first page has no directory, a book's inline rows can still be read. Repeated or missing subsequent pages stop the request.

- **MtlArabic** sorts the bounded catalogue locally, joins search IDs to titles in hit order, and reads 24 books per page. The adapter checks declared chapter totals and orders numbered entries from the public JSON index. A non-secret `X-App-Request` marker applies only to the three reviewed API route patterns. Redirects are checked again. Only text already present in the chapter HTML is readable.

- **GalaxyNovels** resolves an embedded novel ID or a matching entry in the publisher’s public search index, restricted to JSON files below its fixed cache path. The offline list admits `access=public` chapters belonging to the selected novel. Chapters that need JavaScript to reveal the text remain unavailable.

- **NovelTime** keeps up to 64 continuation tokens for each of eight recent lists per installation in memory. Tokens are query values on fixed public routes. Search, sort orders and separate installations have independent page sequences. Published chapters are read from the public content API by ID, or from the HTML reading page for entries without an ID. The optional profile-page author and genre filtering remain unavailable.

All HTML and JSON requests keep the 2 MiB transport limit and same-origin HTTPS policy. The JSON adapters also bound nesting and collection sizes before decoding. Every result passes through the same link validation and cover policy. Category and region filters remain unavailable.

## Listing choices

76 native editions expose multiple lists. Title search uses the publisher's separate search path. Changing a list leaves the approved installation, source ID and origin intact.

| Rules | Default | Other lists |
| --- | --- | --- |
| Madara and ArNovel | Latest | Alphabetical, trending, most viewed |
| FreeWebNovel | Latest | Popular, new novels |
| MTL | Latest | Popular |
| WbNovel and WebNovelSite | Latest | Trending, new, most viewed, rating |
| CoolNovel | Latest | Popular, new |
| RoyalRoad | Latest updates | Trending, best rated, popular, complete, weekly popular, new releases, rising stars, Writathon |
| ScribbleHub and AllNovelFull | Popular | Latest |
| NovelFull | Latest | Popular |
| Jaomix | Weekly popular | Alphabetical, latest, new, most viewed |
| Rewayatfans and Rewayahfans | Latest | Completed |
| WuxiaClick | Popular | Latest, rating |
| NovelGecesi | Popular | New, rating |
| NovelBin | Latest | Popular, rating, alphabetical |
| ReadNovelFull | Latest | Trending, completed, popular |
| Tsundoku | Latest | Alphabetical, popular |
| Shu69 | Popular | Weekly popular, new, latest |
| Sunovels | Latest | Completed, new |
| Fenrir and FenrirRealm | Popular | Latest |
| Webnovel | Popular | Rating, latest |
| WebNovelCom | Latest | Popular |
| LightNovelsMe | Latest | Popular, completed |
| Ranobes (English) | Latest | Popular |
| NovelArab | Latest | Popular |
| WuxiaWorldSite | Latest | Popular |
| WuxiaWorldSiteco | Latest | Popular |
| KaysTranslations | Popular | Latest free chapters |
| ArabNovels | All novels | Popular |
| Novelfire | Popular | Latest |
| NovelOnline | Top rated | Most viewed |
| KolNovel | Latest | Popular |
| MtlArabic | Popular | Completed, latest |
| GalaxyNovels | Popular | Newest, latest chapters |
| NovelTime | Latest | Popular, rating |

The upstream Madara template maps New back to Latest and spells its rating value `raing`. Both choices are withheld until the upstream behavior can be verified.

## Verification

The [upstream Madara template](https://github.com/IReaderorg/IReader-extensions/blob/758284b5800ddfc1e03d328786596d6c969a7171/sources/multisrc/madara/main/src/ireader/madara/Madara.kt), source declarations and generator inputs are pinned by Git blob ID in `tool/sources/check_ports.dart`. Run the [offline checks](extension-compatibility.md#attribution-and-verification) from `app`. They compare the published index to the exact allowlist and exercise browse, search, details, chapter forms and text extraction against synthetic responses for every entry. No live site availability is implied.

## Native inventory after the 61-edition milestone

The table follows the 104 remaining editions at commit `16d48e0`. The group records the review work identified then. The status follows the current code and is checked against the publisher index by the offline verifier.

| Review group | Editions | Work involved |
| --- | --- | --- |
| Text | 11 | Implement site-specific public text rules, paged chapter lists and JSON decoding. |
| Opt-in | 12 | Preserve the publisher's explicit-content marker. Check user settings before installation, discovery or refresh. Each edition also requires a separate adapter review. |
| Media | 21 | Check manga-oriented and mixed-media variants for a usable text path. Image-only material needs a reader that preserves the original sequence. |
| Origin | 2 | The full chapter list requires a second API host outside the original site grant. |
| Protected | 1 | Verify a publisher-supported delivery path for public chapters. Protected delivery is outside the text adapter. |
| Books | 3 | Implement catalog-specific browsing, authorized file downloads and import into the local reader. |
| Individual | 54 | Review each site's custom listing, pagination, reader commands and response format. Some need sign-in, illustrations, additional origins or a browser. The inventory alone does not establish availability. |

<!-- native-inventory -->
| Package | Version | Published ID | Review group | Current status |
| --- | --- | --- | --- | --- |
| `ireader.gutenberg.en` | 2.4 | `8923715634821007` | Books | Preview |
| `ireader.internetarchive.en` | 2.1 | `6705451448575376165` | Books | Preview |
| `ireader.standardebooks.en` | 2.1 | `3721845692038715349` | Books | Preview |
| `ireader.arabnovels.ar` | 2.2 | `7557029473695664746` | Individual | Reviewed |
| `ireader.azorafly.ar` | 2.2 | `3640178312467147131` | Individual | Preview |
| `ireader.fenrir.en` | 2.11 | `1971001510155696709` | Individual | Reviewed |
| `ireader.fenrirrealm.en` | 2.1 | `5570959485715163161` | Individual | Reviewed |
| `ireader.fictionzone.en` | 2.3 | `6938628683888032691` | Individual | Preview |
| `ireader.galaxynovels.ar` | 2.11 | `764266148474396018` | Individual | Reviewed |
| `ireader.genesisstudio.en` | 2.2 | `8503963922947879196` | Individual | Preview |
| `ireader.golden.ar` | 2.3 | `8229659245461031498` | Individual | Preview |
| `ireader.ixdzs8.zh` | 2.1 | `4971005133293838533` | Individual | Preview |
| `ireader.kakuyomu.jp` | 2.2 | `1867775413125979803` | Individual | Reviewed |
| `ireader.kaystranslations.en` | 2.1 | `6907172317408571137` | Individual | Reviewed |
| `ireader.kolnovel.ar` | 2.7 | `1070515268391361388` | Individual | Reviewed |
| `ireader.lightnovelsme.en` | 2.7 | `6348192593570527696` | Individual | Reviewed |
| `ireader.linovels.ar` | 2.2 | `7135525296328281035` | Individual | Preview |
| `ireader.lnmtl.en` | 2.2 | `5475081638229100683` | Individual | Preview |
| `ireader.lunox.en` | 2.1 | `6459012212363382280` | Individual | Preview |
| `ireader.markazriwayat.ar` | 2.7 | `1441955874798897327` | Individual | Preview |
| `ireader.mknov.ar` | 2.2 | `6954602463131438295` | Individual | Preview |
| `ireader.mtlarabic.ar` | 2.3 | `773701570674721233` | Individual | Reviewed |
| `ireader.mvlempyr.en` | 2.1 | `1545118809145757900` | Individual | Preview |
| `ireader.neobook.ru` | 2.1 | `6785142598411740077` | Individual | Preview |
| `ireader.novebo.tu` | 2.2 | `33619062789468770` | Individual | Reviewed |
| `ireader.novel543.zh` | 2.1 | `4061570483653548699` | Individual | Reviewed |
| `ireader.novelarab.ar` | 2.3 | `3940288497625517554` | Individual | Reviewed |
| `ireader.novelfire.en` | 2.23 | `7165539527173321330` | Individual | Reviewed |
| `ireader.novelgecesi.tu` | 2.2 | `525740147206608797` | Individual | Reviewed |
| `ireader.novelight.en` | 2.1 | `4811723336535255643` | Individual | Preview |
| `ireader.novelonline.en` | 2.2 | `8534783734268209516` | Individual | Reviewed |
| `ireader.novelparadise.ar` | 2.11 | `7351326936191662005` | Individual | Preview |
| `ireader.novelsonline.en` | 2.1 | `3828938891924570401` | Individual | Reviewed |
| `ireader.noveltime.ar` | 2.3 | `5671794839356442001` | Individual | Reviewed |
| `ireader.novelupdates.en` | 2.5 | `1332093254752367666` | Individual | Preview |
| `ireader.procomicpro.ar` | 2.1 | `4864989315006513282` | Individual | Preview |
| `ireader.quanben.zh` | 2.1 | `4712328156844803272` | Individual | Reviewed |
| `ireader.ranobes.en` | 2.12 | `7992304614005451099` | Individual | Reviewed |
| `ireader.ranobes.ru` | 2.3 | `2142278276308964093` | Individual | Reviewed |
| `ireader.realmnovel.ar` | 2.6 | `9155405429017944360` | Individual | Reviewed |
| `ireader.rewayatclub.ar` | 2.4 | `4602960474598733624` | Individual | Preview |
| `ireader.riwyat.ar` | 2.14 | `3911602848528027929` | Individual | Preview |
| `ireader.riwyatarab.ar` | 2.2 | `1682990838750578678` | Individual | Preview |
| `ireader.seanovel.ar` | 2.3 | `7953088418839296694` | Individual | Reviewed |
| `ireader.shu69.zh` | 2.1 | `3737326052029995756` | Individual | Reviewed |
| `ireader.storyseedling.en` | 2.3 | `1923878708529299131` | Individual | Preview |
| `ireader.sunovels.ar` | 2.5 | `4644508340445345656` | Individual | Reviewed |
| `ireader.syosetu.jp` | 2.3 | `1623191477460641191` | Individual | Preview |
| `ireader.uaranobeclub.uk` | 2.1 | `5998737044107821420` | Individual | Preview |
| `ireader.webnovel.en` | 2.2 | `2969574715769350777` | Individual | Reviewed |
| `ireader.webnovelcom.en` | 2.9 | `1917247548522700447` | Individual | Reviewed |
| `ireader.wnmtl.en` | 2.6 | `4763782515108004706` | Individual | Preview |
| `ireader.wtrlab.en` | 2.3 | `7279785898999559336` | Individual | Preview |
| `ireader.wuxiaclick.en` | 2.2 | `8205328871368913707` | Individual | Reviewed |
| `ireader.wuxiaworld.en` | 2.4 | `6540843430852844328` | Individual | Reviewed |
| `ireader.wuxiaworldsite.en` | 2.11 | `2450173456282426491` | Individual | Reviewed |
| `ireader.wuxiaworldsiteco.en` | 2.9 | `1109443794350718243` | Individual | Reviewed |
| `ireader.aquamanga.en` | 2.1 | `7096257385081747430` | Media | Preview |
| `ireader.beautymanga.en` | 2.1 | `4579929140463516569` | Media | Preview |
| `ireader.bestmanga.ru` | 2.1 | `6233473423796565229` | Media | Preview |
| `ireader.coffeemanga.en` | 2.1 | `2150231233849325841` | Media | Preview |
| `ireader.freemanga.en` | 2.1 | `3301001850560585422` | Media | Preview |
| `ireader.harimanga.en` | 2.1 | `4088566215115473619` | Media | Preview |
| `ireader.hizomanga.ar` | 2.5 | `3299958336217533379` | Media | Preview |
| `ireader.isekaiscan.en` | 2.1 | `8770617315736214500` | Media | Preview |
| `ireader.isekaiscaneu.en` | 2.1 | `2976569478403619124` | Media | Preview |
| `ireader.kingmanga.en` | 2.1 | `399125517012908249` | Media | Preview |
| `ireader.kissmanga.en` | 2.1 | `6198485597827155087` | Media | Preview |
| `ireader.mangaread.en` | 2.1 | `8869272433642887003` | Media | Preview |
| `ireader.mangarockteam.en` | 2.1 | `2124041555315976431` | Media | Preview |
| `ireader.mangarosie.en` | 2.1 | `4327493825260308651` | Media | Preview |
| `ireader.mangatx.en` | 2.1 | `3274683761704614629` | Media | Preview |
| `ireader.mangaweebs.en` | 2.1 | `9068601967331760813` | Media | Preview |
| `ireader.manhwachilllove.en` | 2.1 | `3710336805327480363` | Media | Preview |
| `ireader.noobchan.en` | 2.1 | `8944393533938007909` | Media | Preview |
| `ireader.pianmanga.en` | 2.1 | `3867197648922517218` | Media | Preview |
| `ireader.toonily.en` | 2.1 | `5190569675461947007` | Media | Preview |
| `ireader.zinmanga.en` | 2.1 | `5990114708086767078` | Media | Preview |
| `ireader.archiveofourown.en` | 2.8 | `4202601623907093252` | Opt-in | Preview |
| `ireader.fenrirscans.tu` | 2.1 | `3038477531460102180` | Opt-in | Reviewed |
| `ireader.libgen.en` | 2.6 | `8146321774592308271` | Opt-in | Preview |
| `ireader.lnmakineceviri.tu` | 2.1 | `3506103318696633667` | Opt-in | Preview |
| `ireader.novelbin.en` | 2.4 | `1876355330276701201` | Opt-in | Reviewed |
| `ireader.novelokur.tu` | 2.1 | `7538357009551148185` | Opt-in | Reviewed |
| `ireader.novelshub.en` | 2.3 | `7287878848577420054` | Opt-in | Preview |
| `ireader.readnovelfull.en` | 2.4 | `2528364313208007455` | Opt-in | Reviewed |
| `ireader.tsundoku.pt` | 2.1 | `4543668598314739675` | Opt-in | Reviewed |
| `ireader.tunovelaligera.es` | 2.1 | `948400227371517555` | Opt-in | Reviewed |
| `ireader.turkcenoveloku.tu` | 2.1 | `6453212616850156491` | Opt-in | Preview |
| `ireader.zelluloza.ru` | 2.1 | `7207524452353150991` | Opt-in | Preview |
| `ireader.novelbuddy.en` | 2.12 | `1260875580122894435` | Origin | Preview |
| `ireader.novelfullme.en` | 2.4 | `7539536711637595421` | Origin | Preview |
| `ireader.noveldex.en` | 2.15 | `7550046916586684998` | Protected | Preview |
| `ireader.allnovelfull.en` | 2.4 | `3273374795580060030` | Text | Reviewed |
| `ireader.arnovel.ar` | 2.6 | `3293873882157672578` | Text | Reviewed |
| `ireader.brightnovels.en` | 2.1 | `5063535590230494450` | Text | Reviewed |
| `ireader.jaomix.ru` | 2.1 | `6614572977670855607` | Text | Reviewed |
| `ireader.leafstudio.en` | 2.1 | `1363176977577976580` | Text | Reviewed |
| `ireader.novelfull.en` | 2.9 | `1811616907726599068` | Text | Reviewed |
| `ireader.novelhall.en` | 2.1 | `8288303759567562418` | Text | Reviewed |
| `ireader.rewayahfans.ar` | 2.5 | `3980836936578107254` | Text | Reviewed |
| `ireader.rewayatfans.ar` | 2.3 | `3083109954792853783` | Text | Reviewed |
| `ireader.translatinotaku.en` | 2.1 | `7147657071576330951` | Text | Reviewed |
| `ireader.wattpad.en` | 2.1 | `4553407678232489809` | Text | Reviewed |
<!-- end-native-inventory -->
