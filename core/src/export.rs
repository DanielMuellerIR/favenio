use crate::hit::Hit;
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::Value;
use std::{
    ffi::CStr,
    io::{self, Write},
};

const CSV_HEADER: &str = concat!(
    "path,type,isDirectory,size,line,filesystemPath,field,value,width,height,modified,created,",
    "contentEncoding,documentPage,documentLine,documentPart,documentPartKind,documentParagraph,",
    "documentChapter,documentSheet,documentSheetIndex,documentCell,documentValueKind,",
    "documentSlide,documentObjectID,documentObjectKind,documentRow,documentColumn,",
    "finderTags,finderTagColors,finderComment,finderTagsStatus,finderCommentStatus,",
    "ocrBlock,ocrConfidence,ocrRegion"
);

#[derive(Clone, Copy)]
pub enum ExportFormat {
    Paths,
    PathsNul,
    Jsonl,
    Csv,
}

impl ExportFormat {
    pub fn named(name: &str) -> Option<Self> {
        Some(match name {
            "paths" => Self::Paths,
            "pathsNUL" => Self::PathsNul,
            "jsonl" => Self::Jsonl,
            "csv" => Self::Csv,
            _ => return None,
        })
    }
}

pub fn write(mut output: impl Write, hits: &[&Hit], format: ExportFormat) -> io::Result<()> {
    match format {
        ExportFormat::Csv => {
            let portable = hits.iter().any(|hit| {
                hit.identity().filesystem_path_bytes.is_some()
                    || hit
                        .document_position
                        .as_ref()
                        .is_some_and(|position| position.value.get("reader").is_some())
            });
            write_csv(&mut output, hits, portable, true)?;
        }
        ExportFormat::Jsonl => {
            for hit in hits {
                output.write_all(hit.jsonl().as_bytes())?;
            }
        }
        ExportFormat::Paths | ExportFormat::PathsNul => {
            let separator = if matches!(format, ExportFormat::Paths) {
                b'\n'
            } else {
                0
            };
            for hit in hits {
                output.write_all(&hit.exported_path_bytes())?;
                output.write_all(&[separator])?;
            }
        }
    }
    Ok(())
}

pub(crate) fn write_csv(
    mut output: impl Write,
    hits: &[&Hit],
    portable: bool,
    header: bool,
) -> io::Result<()> {
    if header {
        output.write_all(b"\xEF\xBB\xBF")?;
        output.write_all(CSV_HEADER.as_bytes())?;
        if portable {
            output.write_all(b",filesystemPathBytes,searchRootPathBytes,documentReader")?;
        }
        output.write_all(b"\n")?;
    }
    for hit in hits {
        output.write_all(csv_row(hit, portable).as_bytes())?;
    }
    Ok(())
}

pub(crate) fn csv_field(value: &str) -> String {
    let escape_formula = value.starts_with(['=', '+', '-', '@', '\t', '\r']);
    let quote = value.contains([',', '"', '\n', '\r']);
    let mut cell = String::with_capacity(value.len() + 4);
    if quote {
        cell.push('"');
    }
    if escape_formula {
        cell.push('\'');
    }
    if quote {
        for character in value.chars() {
            if character == '"' {
                cell.push('"');
            }
            cell.push(character);
        }
        cell.push('"');
    } else {
        cell.push_str(value);
    }
    cell
}

fn timestamp(value: Option<f64>) -> String {
    let Some(seconds) =
        value.filter(|value| (-62_135_596_800.0..=253_402_300_799.0).contains(value))
    else {
        return String::new();
    };
    let seconds = seconds.floor() as libc::time_t;
    let mut result = [0; 40];
    let mut time = std::mem::MaybeUninit::<libc::tm>::uninit();
    let time = unsafe { libc::localtime_r(&seconds, time.as_mut_ptr()) };
    if time.is_null() {
        return String::new();
    }
    let count = unsafe {
        libc::strftime(
            result.as_mut_ptr(),
            result.len(),
            c"%Y-%m-%dT%H:%M:%S%z".as_ptr(),
            time,
        )
    };
    if count < 6 {
        return String::new();
    }
    let raw = unsafe { CStr::from_ptr(result.as_ptr()) };
    let Ok(value) = raw.to_str() else {
        return String::new();
    };
    let (instant, offset) = value.split_at(value.len() - 5);
    if offset == "+0000" {
        format!("{instant}Z")
    } else {
        format!("{instant}{}:{}", &offset[..3], &offset[3..])
    }
}

fn csv_row(hit: &Hit, portable: bool) -> String {
    let document = hit
        .document_position
        .as_ref()
        .map_or(&Value::Null, |position| &position.value);
    let finder = hit
        .finder_metadata
        .as_ref()
        .map_or(&Value::Null, |snapshot| &snapshot.value);
    let number = |value: Option<i64>| value.map_or_else(String::new, |value| value.to_string());
    let scalar = |value: &Value| {
        if value.is_null() {
            String::new()
        } else {
            value.to_string()
        }
    };
    let doc_text = |field: &str| csv_field(document[field].as_str().unwrap_or(""));
    let doc_number = |field: &str| scalar(&document[field]);
    let tags = |field: &str| {
        finder["fields"]["finderTags"]["values"]
            .as_array()
            .map_or_else(String::new, |tags| {
                csv_field(
                    &Value::Array(tags.iter().map(|tag| tag[field].clone()).collect()).to_string(),
                )
            })
    };
    let finder_status = |field: &str| {
        csv_field(
            finder["fields"][field]["status"]
                .as_str()
                .unwrap_or("notCaptured"),
        )
    };
    let mut cells = vec![
        csv_field(&hit.path),
        csv_field(&hit.kind),
        hit.is_directory.to_string(),
        number(hit.size),
        number(hit.line),
        csv_field(&hit.identity().filesystem_path),
        csv_field(hit.field.as_deref().unwrap_or("")),
        csv_field(hit.value.as_deref().unwrap_or("")),
        number(hit.width),
        number(hit.height),
        timestamp(hit.modified),
        timestamp(hit.created),
        csv_field(hit.content_encoding.as_deref().unwrap_or("")),
        if matches!(
            document["kind"].as_str(),
            Some("pdfPage" | "pdfTextPage" | "pdfOCR")
        ) {
            doc_number("page")
        } else {
            String::new()
        },
        doc_number("line"),
        doc_text("part"),
        doc_text("partKind"),
        doc_number("paragraph"),
        doc_number("chapter"),
        doc_text("sheet"),
        doc_number("sheetIndex"),
        doc_text("cell"),
        doc_text("valueKind"),
        doc_number("slide"),
        doc_text("objectID"),
        doc_text("objectKind"),
        doc_number("row"),
        doc_number("column"),
        tags("name"),
        tags("color"),
        csv_field(
            finder["fields"]["finderComment"]["value"]
                .as_str()
                .unwrap_or(""),
        ),
        finder_status("finderTags"),
        finder_status("finderComment"),
        doc_number("block"),
        doc_number("confidence"),
        document["region"]
            .as_array()
            .map_or_else(String::new, |values| {
                csv_field(&values.iter().map(scalar).collect::<Vec<_>>().join(";"))
            }),
    ];
    if portable {
        cells.push(
            hit.identity()
                .filesystem_path_bytes
                .as_ref()
                .map_or_else(String::new, |bytes| STANDARD.encode(bytes)),
        );
        cells.push(
            hit.search_root_bytes
                .as_ref()
                .map_or_else(String::new, |bytes| STANDARD.encode(bytes)),
        );
        cells.push(csv_field(
            hit.document_position
                .as_ref()
                .map_or("", |position| position.reader),
        ));
    }
    let mut row = cells.join(",");
    row.push('\n');
    row
}
