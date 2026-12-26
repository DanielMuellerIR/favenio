use crate::{
    dates,
    hit::Hit,
    i18n::{is_german, tr},
    process::{self, Cancellation, Record, SearchRun},
    report::SearchReportSnapshot,
};
use serde_json::Value;
use std::{io, path::PathBuf, process::Command};

pub type EngineRun = SearchRun<Hit, SearchReportSnapshot>;

#[derive(Clone)]
pub struct Engine {
    pub python: PathBuf,
    pub script: PathBuf,
}

impl Engine {
    pub fn command(&self) -> Command {
        let mut command = Command::new(&self.python);
        crate::i18n::apply_language_env(&mut command);
        command
    }
}

pub fn start(command: Command, cancellation: Cancellation) -> io::Result<EngineRun> {
    process::start(command, cancellation, |line| {
        parse_line(line, std::convert::identity)
    })
}

pub(crate) fn parse_line<H>(
    line: &[u8],
    project_hit: impl FnOnce(Hit) -> H,
) -> Result<Record<H, SearchReportSnapshot>, String> {
    let Ok(object) = serde_json::from_slice::<Value>(line) else {
        return Ok(Record::Ignore);
    };
    match object["type"].as_str() {
        Some("progress") => Ok(progress(&object).map_or(Record::Ignore, Record::Progress)),
        Some("searchReport") => SearchReportSnapshot::parse(line)
            .map(Record::Report)
            .ok_or_else(|| {
                tr(
                    "Suchbericht: ungültiges Schema oder überschrittene Berichtsgrenze.",
                    "Search report: invalid schema or exceeded report limit.",
                )
                .into()
            }),
        Some(kind @ ("dateResolution" | "validation")) => {
            let key = if kind == "dateResolution" {
                "value"
            } else {
                "dateResolution"
            };
            if kind == "validation" && object.get(key).is_none() {
                return Ok(Record::Ignore);
            }
            if dates::has_duplicate_keys(line) || dates::resolution(&object[key]).is_none() {
                return Err(tr(
                    "Datumsbeleg: ungültiges Schema oder überschrittene Beleggrenze.",
                    "Date proof: invalid schema or exceeded proof limit.",
                )
                .into());
            }
            Ok(Record::DateResolution(line.to_vec()))
        }
        Some(_) => Ok(Hit::decode_record(object, line, cfg!(target_os = "macos"))
            .map(project_hit)
            .map_or(Record::Ignore, Record::Hit)),
        None => Ok(Record::Ignore),
    }
}

fn progress(object: &Value) -> Option<String> {
    let path = object["path"].as_str()?;
    let label = match object["stage"].as_str() {
        Some("pdfText") => Some(tr("PDF-Textebene", "PDF text layer")),
        Some("pdfOCR") => Some(tr("PDF-OCR", "PDF OCR")),
        _ => None,
    };
    match (
        label,
        dates::integer(&object["page"]),
        dates::integer(&object["pages"]),
    ) {
        (Some(label), Some(page), Some(pages))
            if (1..=128).contains(&page) && (page..=10_000_000).contains(&pages) =>
        {
            Some(if is_german() {
                format!("{label} · Seite {page} von {pages} · {path}")
            } else {
                format!("{label} · Page {page} of {pages} · {path}")
            })
        }
        _ => Some(path.into()),
    }
}

pub fn date_record(line: &[u8]) -> Option<Value> {
    let record: Value = serde_json::from_slice(line).ok()?;
    let field = match record["type"].as_str()? {
        "dateResolution" => "value",
        "validation" => "dateResolution",
        _ => return None,
    };
    dates::resolution(&record[field])
}
