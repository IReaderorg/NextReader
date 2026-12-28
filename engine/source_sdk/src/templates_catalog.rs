//! Optional catalog mappings for direct sources and factory overrides.
//! The guest chooses the listing, search route and default for an omitted field.
use super::Page;
use crate::protocol::{FilterDef, FilterValue};

/// Pair each visible option with its provider value in one ordered table.
/// Only the labels travel through ABI 1. The host validates the advertised
/// filters, and the guest never treats caller input as a path or query token.
///
/// ```
/// use omnira_source_sdk::templates::catalog::Select;
/// use omnira_source_sdk::protocol::FilterValue;
///
/// const REGION: Select<'static> = Select {
///     id: "region",
///     label: "Region",
///     options: &[("All", ""), ("North", "northern")],
/// };
/// let _definition = REGION.definition();
/// let filters = [FilterValue { id: "region".into(), value: "North".into() }];
/// assert_eq!(REGION.selected(&filters)?, Some("northern"));
/// # Ok::<(), String>(())
/// ```
pub struct Select<'a, T = &'a str> {
    pub id: &'a str,
    pub label: &'a str,
    pub options: &'a [(&'a str, T)],
}

impl<T: Copy> Select<'_, T> {
    pub fn definition(&self) -> FilterDef {
        FilterDef::Select {
            id: self.id.into(),
            label: self.label.into(),
            options: self
                .options
                .iter()
                .map(|(name, _)| (*name).into())
                .collect(),
        }
    }

    /// Resolve one exact label, leaving other fields to their own handlers.
    /// Absence is distinct from an explicit "All" and from invalid input.
    pub fn selected(&self, filters: &[FilterValue]) -> Result<Option<T>, String> {
        let mut inputs = filters.iter().filter(|field| field.id == self.id);
        let Some(input) = inputs.next() else {
            return Ok(None);
        };
        let mut choices = self
            .options
            .iter()
            .filter(|(label, _)| *label == input.value);
        let (_, value) = choices.next().ok_or("source.invalid")?;
        if inputs.next().is_some() || choices.next().is_some() {
            return Err("source.invalid".into());
        }
        Ok(Some(*value))
    }
}

impl<T> Page<Option<T>> {
    /// Use `Ok(None)` to skip a row in `html::page_with` or `api::Catalog::map`.
    /// The provider's continuation survives even if every row was filtered.
    /// Propagate parsing errors from the mapper before calling this method.
    pub fn flatten(self) -> Page<T> {
        Page {
            items: self.items.into_iter().flatten().collect(),
            next: self.next,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::{BookItem, BookPage};
    use crate::templates::api::{Catalog, Fields};
    use serde_json::json;

    const REGION: Select<'static> = Select {
        id: "region",
        label: "Region",
        options: &[("All", ""), ("North", "northern"), ("南", "southern")],
    };

    fn region(value: &str) -> FilterValue {
        FilterValue {
            id: "region".into(),
            value: value.into(),
        }
    }

    #[test]
    fn one_table_advertises_labels_and_resolves_only_the_requested_field() {
        assert_eq!(
            REGION.definition(),
            FilterDef::Select {
                id: "region".into(),
                label: "Region".into(),
                options: vec!["All".into(), "North".into(), "南".into()],
            }
        );
        let sort = Select {
            id: "sort",
            label: "Sort",
            options: &[("Latest", 7), ("Popular", 2)],
        };
        let order = FilterValue {
            id: "sort".into(),
            value: "Popular".into(),
        };
        assert_eq!(REGION.selected(std::slice::from_ref(&order)), Ok(None));
        assert_eq!(REGION.selected(&[region("All")]), Ok(Some("")));
        let filters = [order, region("南")];
        assert_eq!(REGION.selected(&filters), Ok(Some("southern")));
        assert_eq!(sort.selected(&filters), Ok(Some(2)));
    }

    #[test]
    fn unknown_indexes_provider_tokens_and_ambiguous_labels_are_not_choices() {
        for input in ["1", "northern", "north", " North ", ""] {
            assert_eq!(
                REGION.selected(&[region(input)]),
                Err("source.invalid".into())
            );
        }
        assert!(REGION.selected(&[region("All"), region("North")]).is_err());
        let ambiguous = Select {
            options: &[("North", "n"), ("North", "s")],
            ..REGION
        };
        assert!(ambiguous.selected(&[region("North")]).is_err());
    }

    #[test]
    fn skipped_rows_preserve_order_and_continuation_but_parse_errors_propagate() {
        let root = json!({
            "items": [{"id":"b", "title":"Second"}, {"skip":true}, {"id":"a", "title":"First"}],
            "next": "page-two"
        });
        let fields = Fields::default();
        let page = Catalog::rest()
            .map(&root, |row| {
                if row["skip"] == true {
                    return Ok(None);
                }
                fields.book(row, "https://catalog.example.test").map(Some)
            })
            .expect("filtered catalog")
            .flatten();
        assert_eq!(page.next.as_deref(), Some("page-two"));
        let result = BookPage::from(page);
        assert!(result.has_next_page);
        assert_eq!(result.books.len(), 2);
        assert_eq!(result.books[0].key, "b");
        assert_eq!(result.books[1].key, "a");

        let filtered = Catalog::rest()
            .map(&root, |_| Ok(None::<BookItem>))
            .expect("all rows excluded")
            .flatten();
        let result = BookPage::from(filtered);
        assert!(result.books.is_empty());
        assert!(result.has_next_page);
        assert!(
            Catalog::rest()
                .map(&root, |row| fields
                    .book(row, "https://catalog.example.test")
                    .map(Some))
                .is_err()
        );
    }
}
