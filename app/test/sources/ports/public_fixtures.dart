// Only published identities and synthetic documents. No publisher code.
const catalogIndex = r'''[
{"pkg":"ireader.indowebnovel.in","id":971142529064073327,"apk":"ireader-in-indowebnovel-v2.2.apk","name":"IndoWebNovel","code":2,"version":"2.2","description":"","nsfw":false,"lang":"in"},
{"pkg":"ireader.chireads.fr","id":1419695535768666529,"apk":"ireader-fr-chireads-v2.2.apk","name":"Chireads","code":2,"version":"2.2","description":"","nsfw":false,"lang":"fr"},
{"pkg":"ireader.coolnovel.en","id":6155709955353490564,"apk":"ireader-en-coolnovel-v2.2.apk","name":"CoolNovel","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.pawread.en","id":8494608835809223663,"apk":"ireader-en-pawread-v2.2.apk","name":"Pawread","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.noveltop1net.en","id":1838324541872303334,"apk":"ireader-en-noveltop1net-v2.3.apk","name":"NovelTop1Net","code":3,"version":"2.3","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.scribblehub.en","id":1532879115917586894,"apk":"ireader-en-scribblehub-v2.4.apk","name":"ScribbleHub","code":4,"version":"2.4","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.royalroad.en","id":7901266723452589635,"apk":"ireader-en-royalroad-v2.3.apk","name":"RoyalRoad","code":3,"version":"2.3","description":"","nsfw":false,"lang":"en"},
{"pkg":"ireader.webnovelsite.en","id":9209566972422369682,"apk":"ireader-en-webnovelsite-v2.2.apk","name":"WebNovelSite","code":2,"version":"2.2","description":"","nsfw":false,"lang":"en"}
]''';

const _search = 'Sea & 雪';
const _link = '<a href="/book/" title="Sea">Sea</a>';
const _chapter = '<a href="/one/" title="One">One</a>';

class Sample {
  const Sample(
    this.listing,
    this.search,
    this.index,
    this.details,
    this.chapter, {
    this.searchIndex,
    this.author = '',
    this.book = '/book/',
    this.first = 'One',
    this.heading = 'One',
    this.archive,
    this.form,
  });
  final String listing,
      search,
      index,
      details,
      chapter,
      author,
      book,
      first,
      heading;
  final String? searchIndex, archive;
  final Map<String, String>? form;
  String get query => _search;
}

const samples = {
  'IndoWebNovel': Sample(
    '/page/3/',
    '/page/1/?s={q}',
    '<div class="flexbox3"><div class="flexbox3-item">$_link</div></div>',
    '<div class="series-title"><h2>Sea</h2></div><div class="series-synops"><p>Blue</p></div><div class="series-chapter"><ul><li><div class="flexch-infoz">$_chapter</div></li></ul></div>',
    '<div class="title-chapter">One</div><div class="readersss"><p>Wave</p></div>',
    searchIndex:
        '<div class="flexbox2"><div class="flexbox2-item">$_link</div></div>',
  ),
  'Chireads': Sample(
    '/category/translatedtales/page/3/',
    '/search?x=0&y=0&name={q}',
    '<ul id="content"><li><div class="news-list-tit"><h5>$_link</h5></div></li></ul>',
    '<div class="inform-title">Sea</div><div class="inform-inform-txt">Blue</div><div class="chapitre-table">$_chapter</div>',
    '<div class="article-title">One</div><div id="content"><p>Wave</p></div>',
  ),
  'CoolNovel': Sample(
    '/latest.html',
    '/search/?wd={q}',
    '<div class="book-item"><div class="book-pic" title="Sea"><a href="/book/">Thumbnail</a></div></div>',
    '<div class="bookinfo-title">Sea</div><div class="bk-summary-txt">Blue</div><div class="chp-item"><a title="Two" href="/two/">T</a></div><div class="chp-item">$_chapter</div>',
    '<p>Wave</p>',
    heading: '',
  ),
  'Pawread': Sample(
    '/list_3/',
    '/search/?keywords={q}',
    '<div class="list-comic"><a class="txtA" href="/book/">Sea</a></div>',
    '''<div id="comicName">Sea</div><div id="full-des">Blue</div><div class="filtr-item"><div class="item-box"><span>One</span><span onclick="choose('/one/')"></span></div><div class="item-box"><span>Bad</span><span onclick="choose('https://other.org/site')"></span></div></div>''',
    '<div class="chapter_name">One</div><div class="content"><p>Wave</p></div>',
    searchIndex: '<div class="UpdateList"><div class="itemBox"><a class="title" href="/book/">Sea</a></div></div>',
  ),
  'NovelTop1Net': Sample(
    '/sort/top-view-novel?page=3',
    '/search?keyword={q}',
    '<div class="list list-novel col-xs-12"><div class="row"><h3 class="novel-title">$_link</h3></div></div>',
    '<meta property="og:novel:novel_name" content="Sea"><meta property="og:novel:author" content="Robin"><div data-novel-id="789"></div><div class="desc-text">Blue</div>',
    '<div id="chr-content"><p>Wave</p></div>',
    heading: '',
    author: 'Robin',
    archive: '<div class="panel-body"><ul><li>$_chapter</li></ul></div>',
  ),
  'ScribbleHub': Sample(
    '/series-ranking/?sort=1&order=4&pg=3',
    '/?s={q}&post_type=fictionposts',
    '<div class="search_main_box"><div class="search_title"><a href="/series/53/sea/">Sea</a></div></div>',
    '<div class="fic_title">Sea</div><span class="auth_name_fic">Robin</span><div class="wi_fic_desc">Blue</div>',
    '<div class="chapter-title">One</div><div class="chp_raw"><p>Wave</p></div>',
    author: 'Robin',
    book: '/series/53/sea/',
    archive:
        '<ol class="toc_ol"><li><a href="/two/">Two</a></li><li>$_chapter</li></ol>',
    form: {
      'action': 'wi_getreleases_pagination',
      'pagenum': '-1',
      'mypostid': '53',
    },
  ),
  'RoyalRoad': Sample(
    '/fictions/latest-updates?page=3',
    '/fictions/search?page=1&title={q}',
    '<div class="fiction-list-item"><div class="fiction-title">$_link</div></div>',
    '<h1 class="font-white">Sea</h1><h4 class="font-white">Robin</h4><div class="description"><p>Blue</p></div><table id="chapters"><tr class="chapter-row"><td>$_chapter</td></tr><tr class="chapter-row"><td><a href="/two/">Two</a></td></tr></table>',
    '<div class="chapter-content"><p>Wave</p><ins>ad</ins><button>click</button><script>alert(1)</script></div>',
    author: 'Robin',
    heading: '',
  ),
  'WebNovelSite': Sample(
    '/novel-list/page/3/',
    '/page/1/?s={q}&post_type=wp-manga',
    '<div class="page-content-listing"><div class="c-image-hover"><a href="/novel/sea/" title="Sea">Thumb</a></div></div>',
    '<div class="post-title"><h1>Sea</h1></div><div class="description-summary"><p>Blue</p></div>',
    '<div class="cha-tit">One</div><div class="reading-content"><p>Wave</p></div>',
    book: '/novel/sea/',
    searchIndex: '<div class="c-tabs-item__content"><a href="/novel/sea/" title="Sea">Thumb</a></div>',
    archive:
        '<ul><li class="wp-manga-chapter"><a href="/two/">Two</a></li><li class="wp-manga-chapter">$_chapter</li></ul>',
    form: {},
  ),
};
