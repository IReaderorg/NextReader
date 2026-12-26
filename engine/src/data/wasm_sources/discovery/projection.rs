//! Keep source-host wire types out of the application and bridge.
use crate::domain::discovery::{
    DiscoveryAction, DiscoveryItem, DiscoveryOption, DiscoveryPage, DiscoveryRequest,
    DiscoverySchema,
};
use nextreader_source_host::discovery::{Action, Choice, Item, Page, Query, Schema};

impl From<Choice> for DiscoveryOption {
    fn from(choice: Choice) -> Self {
        Self {
            key: choice.key,
            kind: choice.kind,
            label: choice.label,
        }
    }
}

impl From<Schema> for DiscoverySchema {
    fn from(schema: Schema) -> Self {
        Self {
            sections: schema.sections.into_iter().map(Into::into).collect(),
            facets: schema.facets.into_iter().map(Into::into).collect(),
            sorts: schema.sorts.into_iter().map(Into::into).collect(),
            variants: schema.variants.into_iter().map(Into::into).collect(),
            editions: schema.editions.into_iter().map(Into::into).collect(),
        }
    }
}

impl From<DiscoveryRequest> for Query {
    fn from(request: DiscoveryRequest) -> Self {
        Self {
            section: request.section,
            query: request.query,
            book_url: request.book_url,
            target: request.target,
            include: request.include,
            exclude: request.exclude,
            sort: request.sort,
            variant: request.variant,
            preferred_edition: request.preferred_edition,
            cursor: request.cursor,
        }
    }
}

impl From<Item> for DiscoveryItem {
    fn from(item: Item) -> Self {
        Self {
            key: item.key,
            kind: item.kind,
            title: item.title,
            author: item.author,
            book_url: item.book_url,
            cover_url: item.cover_url,
            chapter_url: item.chapter_url,
            episode_key: item.mapping.map(|mapping| mapping.episode_key),
            relation: item.relation.map(|relation| relation.code().to_owned()),
            edition: item.edition,
            summary: item.summary,
            release_at_ms: item.release_at_ms,
            position: item.position,
        }
    }
}

impl From<Action> for DiscoveryAction {
    fn from(action: Action) -> Self {
        Self {
            section: action.section,
            label: action.label,
            target: action.target,
            book_url: action.book_url,
        }
    }
}

impl From<Page> for DiscoveryPage {
    fn from(page: Page) -> Self {
        Self {
            items: page.items.into_iter().map(Into::into).collect(),
            suggestions: page.suggestions,
            actions: page.actions.into_iter().map(Into::into).collect(),
            next_cursor: page.next_cursor,
        }
    }
}
