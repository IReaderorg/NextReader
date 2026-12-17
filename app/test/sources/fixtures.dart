const sourceJson = '''
{
  "id": "shelf", "name": "Online shelf", "version": 1, "language": "en",
  "baseUrl": "https://novels.example.org/",
  "browse": {"url": "/popular/{page}", "items": "article", "title": "h2", "link": "a", "author": ".author"},
  "search": {"url": "/search?q={query}&p={page}", "items": "article", "title": "h2", "link": "a"},
  "chapters": {"items": "li.chapter", "title": "a", "link": "a"},
  "summary": "#summary",
  "content": "#prose"
}
''';

const legadoJson = '''
{
  "bookSourceName":"Stories","bookSourceUrl":"https://stories.example.org",
  "searchUrl":"/search?q={{key}}&page={{page}}",
  "ruleSearch":{"bookList":"@css:.item","name":"h3@text","bookUrl":"a@href"},
  "ruleToc":{"chapterList":"li","chapterName":"a@text","chapterUrl":"a@href"},
  "ruleContent":{"content":"#content@text"}
}
''';
