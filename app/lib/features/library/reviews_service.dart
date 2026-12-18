import 'data/category_rules_store.dart';
import 'data/reviews_store.dart';
import 'domain/category_rules.dart';
import 'domain/reviews.dart';

export 'domain/category_rules.dart';
export 'domain/reviews.dart';

final ReviewStore reviewStore = SharedPreferencesReviewsStore();
final CategoryRulesStore categoryRulesStore =
    SharedPreferencesCategoryRulesStore();
