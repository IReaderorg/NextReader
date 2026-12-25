use crate::{CliError, CliResult, Context, messages::label};
use serde_json::{Value, json};
use std::io::{self, Write};

pub(crate) fn page<T>(
    ctx: &Context,
    rows: &[T],
    offset: u32,
    project: impl Fn(&T) -> Value,
) -> Value {
    let items = rows
        .iter()
        .skip(offset as usize)
        .take(ctx.page_size as usize)
        .map(project)
        .collect::<Vec<_>>();
    let end = offset as usize + items.len();
    json!({"items":items,"total":rows.len(),"offset":offset,"nextOffset":(end<rows.len()).then_some(end)})
}

pub(crate) fn safe_text(value: &str, limit: usize) -> String {
    value
        .chars()
        .take(limit)
        .map(|c| {
            if c.is_control()
                || matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}'|'\u{2028}'|'\u{2029}')
            {
                ' '
            } else {
                c
            }
        })
        .collect()
}

fn render(out: &mut impl Write, value: &Value, depth: usize, es: bool) -> io::Result<()> {
    let inset = "  ".repeat(depth.min(12));
    match value {
        Value::Array(values) => {
            if values.is_empty() {
                writeln!(out, "{inset}{}", label("noRecords", es))?
            }
            for (index, entry) in values.iter().enumerate() {
                if index != 0 && entry.is_object() {
                    writeln!(out)?
                }
                render(out, entry, depth, es)?;
            }
        }
        Value::Object(object) => {
            for (field, entry) in object {
                let key = label(&safe_text(field, 128), es);
                if entry.is_array() || entry.is_object() {
                    writeln!(out, "{inset}{key}")?;
                    render(out, entry, depth + 1, es)?;
                } else {
                    let value = match (field.as_str(), entry.as_str()) {
                        ("status" | "mode" | "level" | "previous", Some(code)) => {
                            label(&safe_text(code, 128), es)
                        }
                        _ => scalar(entry, es),
                    };
                    writeln!(out, "{inset}{key:<20}  {value}")?;
                }
            }
        }
        _ => writeln!(out, "{inset}{}", scalar(value, es))?,
    }
    Ok(())
}

fn scalar(value: &Value, es: bool) -> String {
    match value {
        Value::Null => "—".into(),
        Value::String(s) => safe_text(s, 65_536),
        Value::Bool(v) => label(if *v { "true" } else { "false" }, es),
        _ => value.to_string(),
    }
}

#[derive(Default)]
pub(crate) struct Output {
    pub(crate) operation_id: Option<String>,
    pub(crate) json: bool,
    pub(crate) quiet: bool,
    pub(crate) spanish: bool,
    pub(crate) color: bool,
}

impl Output {
    pub(crate) fn finish(&self, command: &str, result: CliResult<Value>) -> u8 {
        let status = result.as_ref().err().map_or(0, CliError::exit);
        match self.write(command, result) {
            Ok(()) => status,
            Err(e) if e.kind() == io::ErrorKind::BrokenPipe => status,
            Err(_) => 6,
        }
    }

    fn write(&self, command: &str, result: CliResult<Value>) -> io::Result<()> {
        let mut out = io::BufWriter::new(io::stdout().lock());
        if self.json {
            let mut document = json!({"version":1,"command":command,"ok":result.is_ok()});
            if let Some(id) = &self.operation_id {
                document["operationId"] = id.as_str().into();
            }
            match result {
                Ok(value) => document["result"] = value,
                Err(error) => document["error"] = error.body(self.spanish),
            }
            serde_json::to_writer(&mut out, &document).map_err(|error| {
                io::Error::from(error.io_error_kind().unwrap_or(io::ErrorKind::Other))
            })?;
            writeln!(out)?;
        } else {
            if let Some(id) = &self.operation_id
                && !self.quiet
            {
                writeln!(
                    io::stderr().lock(),
                    "{}  {id}",
                    label("operationId", self.spanish)
                )?;
            }
            match result {
                Ok(_) if self.quiet => (),
                Ok(value) => render(&mut out, &value, 0, self.spanish)?,
                Err(error) => {
                    let mut err = io::stderr().lock();
                    let (message, hint) = crate::messages::failure(error.code, self.spanish);
                    let (start, end) = if self.color {
                        ("\x1b[31m", "\x1b[0m")
                    } else {
                        ("", "")
                    };
                    writeln!(err, "{start}{}{end}  {message}\n{hint}", error.code)?;
                    if let Some(detail) = error.body(self.spanish).get("details") {
                        render(&mut err, detail, 0, self.spanish)?;
                    }
                }
            }
        }
        out.flush()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn untrusted_titles_cannot_emit_terminal_controls_or_override_direction() {
        assert_eq!(safe_text("ن\x1b[2J\u{202e}a\nb", 100), "ن [2J a b");
        assert_eq!(safe_text("😃b", 1), "😃");
    }
}
