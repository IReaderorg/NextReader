//! Only fixed columns and ordering expressions are accepted here. A dot in a
//! title or ID never opts the caller into a PostgREST expression.
use super::{Client, MAX_ROWS, Result, Route, Value, values};

pub(crate) struct Select {
    route: Route,
    columns: &'static str,
    query: Vec<(&'static str, String)>,
    limit: usize,
}

impl Select {
    pub fn new(route: Route) -> Self {
        Self {
            route,
            columns: "*",
            query: Vec::new(),
            limit: MAX_ROWS,
        }
    }
    pub fn fields(mut self, fields: &'static str) -> Self {
        self.columns = fields;
        self
    }
    pub fn eq(mut self, key: &'static str, value: &str) -> Self {
        self.query.push((key, format!("eq.{value}")));
        self
    }
    pub fn title_or_author(mut self, text: &str) -> Self {
        if !text.is_empty() {
            let escaped = text.replace('\\', "\\\\").replace('"', "\\\"");
            self.query.push((
                "or",
                format!(r#"(title.ilike."*{escaped}*",author.ilike."*{escaped}*")"#),
            ));
        }
        self
    }
    pub fn order(mut self, order: &'static str) -> Self {
        self.query.push(("order", order.into()));
        self
    }
    pub fn offset(mut self, value: usize) -> Self {
        self.query.push(("offset", value.to_string()));
        self
    }
    pub fn limit(mut self, value: usize) -> Self {
        self.limit = value.min(MAX_ROWS);
        self
    }
    pub fn load(mut self, client: &Client<'_>) -> Result<Vec<Value>> {
        self.query.push(("select", self.columns.into()));
        self.query.push(("limit", self.limit.to_string()));
        let mut rows = values::rows(client.rest(self.route, "GET", &self.query, None, None)?)?;
        rows.truncate(self.limit);
        Ok(rows)
    }
}
