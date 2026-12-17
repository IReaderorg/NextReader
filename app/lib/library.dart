class Book {
  const Book(this.id, this.title, this.author);
  final String id;
  final String title;
  final String author;
}

abstract interface class Library {
  Future<List<Book>> books();
  Future<String?> chapter(String id);
}
