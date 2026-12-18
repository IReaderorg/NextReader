import 'data/reviews_store.dart';
import 'domain/reviews.dart';

export 'domain/reviews.dart';

final ReviewStore reviewStore = SharedPreferencesReviewsStore();
