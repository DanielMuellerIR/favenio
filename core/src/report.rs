use crate::control::{is_uuid, nonnegative_integer};
use crate::dates::{has_duplicate_keys, resolution};
use crate::i18n::{is_german, tr};
use serde_json::{json, Value};
use std::collections::HashSet;

pub const BYTE_LIMIT: usize = 262_144;

#[derive(Clone, Debug)]
pub struct SearchReportSnapshot {
    pub object: Value,
}

impl SearchReportSnapshot {
    pub fn parse(data: &[u8]) -> Option<Self> {
        if data.len() > BYTE_LIMIT || has_duplicate_keys(data) {
            return None;
        }
        let object: Value = serde_json::from_slice(data).ok()?;
        let reasons = object["reasons"].as_array()?;
        if object["schemaVersion"].as_f64() != Some(1.0)
            || !object["runID"].as_str().is_some_and(is_uuid)
            || !matches!(
                object["state"].as_str(),
                Some("running" | "paused" | "finished" | "cancelled" | "failed")
            )
            || object["counting"] != "events"
            || !object["configuration"].is_object()
            || reasons.len() > 64
            || object
                .get("dateResolution")
                .is_some_and(|proof| resolution(proof).is_none())
        {
            return None;
        }
        let mut ids = HashSet::new();
        for reason in reasons {
            let id = reason["id"].as_str()?;
            if id.is_empty()
                || id.len() > 80
                || !ids.insert(id)
                || !matches!(
                    reason["category"].as_str(),
                    Some("intentional" | "readError" | "budget")
                )
                || reason["label"]
                    .as_str()
                    .is_none_or(|label| label.len() > 512)
                || nonnegative_integer(&reason["count"])
                    .is_none_or(|count| count > 9_007_199_254_740_991)
                || !reason["countCapped"].is_boolean()
            {
                return None;
            }
            let examples = reason["examples"].as_array()?;
            if examples.len() > 3
                || !examples.iter().all(|example| {
                    example["path"]
                        .as_str()
                        .is_some_and(|path| path.chars().count() <= 256)
                        && example["truncated"].is_boolean()
                })
            {
                return None;
            }
        }
        Some(Self { object })
    }

    pub fn state(&self) -> &str {
        self.object["state"].as_str().unwrap_or("unavailable")
    }

    pub fn reasons(&self) -> &[Value] {
        self.object["reasons"]
            .as_array()
            .map(Vec::as_slice)
            .unwrap_or_default()
    }

    pub fn coverage(&self) -> &'static str {
        if self.state() == "finished"
            && self.reasons().is_empty()
            && self.object["coverage"] == "withinRequestedScope"
        {
            "withinRequestedScope"
        } else {
            "incomplete"
        }
    }

    pub fn empty_result_text(report: Option<&Self>) -> String {
        let prefix = tr("Keine Treffer. ", "No matches. ");
        let unknown = tr("Abdeckung unbekannt.", "Coverage unknown.");
        let Some(report) = report.filter(|value| value.state() == "finished") else {
            return format!("{prefix}{unknown}");
        };
        if report.coverage() == "withinRequestedScope" {
            return format!(
                "{prefix}{}",
                tr(
                    "Im angefragten Umfang gesucht.",
                    "Searched within the requested scope."
                )
            );
        }
        for (category, title) in [
            ("readError", tr("Eingeschränkte Suche", "Restricted search")),
            ("budget", tr("Suchgrenze erreicht", "Search limit reached")),
            ("intentional", tr("Auslassung", "Omission")),
        ] {
            if let Some(label) = report
                .reasons()
                .iter()
                .find(|reason| reason["category"] == category)
                .and_then(|reason| reason["label"].as_str())
            {
                return format!("{prefix}{title} – {label}.");
            }
        }
        if nonnegative_integer(&report.object["warningCount"]).unwrap_or(0) > 0 {
            return format!(
                "{prefix}{}",
                tr(
                    "Der Suchlauf meldet Warnungen.",
                    "The search run reported warnings."
                )
            );
        }
        format!("{prefix}{unknown}")
    }

    pub fn summary(&self) -> &'static str {
        match self.state() {
            "paused" => tr(
                "Suche pausiert – weitere Treffer möglich",
                "Search paused — more matches possible",
            ),
            "running" => tr(
                "Suche läuft – vorläufiger Bericht",
                "Search running — preliminary report",
            ),
            "finished" if self.coverage() == "incomplete" => tr(
                "Suche beendet – Abdeckung eingeschränkt",
                "Search finished — coverage restricted",
            ),
            "finished" => tr(
                "Suchlauf im angefragten Umfang beendet",
                "Search run finished within requested scope",
            ),
            "cancelled" => tr(
                "Suche abgebrochen – Abdeckung unvollständig",
                "Search cancelled — coverage incomplete",
            ),
            "limitReached" => tr(
                "20-Treffer-Grenze erreicht – Abdeckung unvollständig",
                "20-hit limit reached — coverage incomplete",
            ),
            "failed" => tr(
                "Suche fehlgeschlagen – Abdeckung unvollständig",
                "Search failed — coverage incomplete",
            ),
            "recorded" => tr(
                "Übernommene Treffer – kein Bericht des ursprünglichen Suchlaufs",
                "Imported hits — no report from the original search run",
            ),
            _ => tr(
                "Bericht noch nicht verfügbar – Abdeckung unbekannt",
                "Report not yet available — coverage unknown",
            ),
        }
    }

    pub fn ending(
        &self,
        state: &str,
        warning_count: Option<i64>,
        error: Option<&str>,
        observed_at: f64,
    ) -> Self {
        let mut result = self.clone();
        result.object["state"] = json!(state);
        result.object["observedAt"] = json!(observed_at);
        if let Some(count) = warning_count {
            result.object["warningCount"] = json!(count);
        }
        if let Some(error) = error {
            result.object["error"] = json!(error);
        }
        if state != "finished" || warning_count.unwrap_or(0) > 0 {
            result.object["coverage"] = json!("incomplete");
        }
        result
    }

    pub fn export_object(&self, exported_at: f64) -> Value {
        let mut result = self.object.clone();
        result["coverage"] = json!(self.coverage());
        result["exportedAt"] = json!(exported_at);
        result
    }

    pub fn pending(configuration: Value, state: &str, run_id: &str, started_at: f64) -> Self {
        Self {
            object: json!({
                "type": "searchReport", "schemaVersion": 1, "runID": run_id, "startedAt": started_at,
                "state": state, "coverage": "incomplete", "counting": "events", "source": "frontend",
                "configuration": configuration, "reasons": [],
            }),
        }
    }

    fn configuration_text(&self) -> String {
        let config = &self.object["configuration"];
        if !config.is_object() {
            return tr("Unbekannt.", "Unknown.").into();
        }
        if config["truncated"] == true {
            return tr(
                "Konfiguration überschreitet die Berichtsgrenze und ist gekürzt. Der Export enthält nur den ausdrücklich gekennzeichneten Anfang; vollständige Kriterien sind daraus nicht rekonstruierbar.",
                "Configuration exceeds the report limit and is truncated. The export only contains the explicitly marked beginning; complete criteria cannot be reconstructed from it.",
            )
            .into();
        }
        if config.get("paths").is_none() {
            return if is_german() {
                format!("Kernbericht steht aus. Auftrag:\n{}", pretty(config))
            } else {
                format!("Core report pending. Request:\n{}", pretty(config))
            };
        }
        let has_metadata_fields = config["metadata_field"]
            .as_array()
            .is_some_and(|fields| !fields.is_empty() && fields.iter().all(Value::is_string));
        let mode = if config["metadata"] == true || has_metadata_fields {
            tr("Metadaten", "Metadata")
        } else if config["document_text"] == true {
            tr("Dokumenttext", "Document text")
        } else if config["content"] == true {
            tr("Inhalt", "Content")
        } else {
            tr("Name", "Name")
        };
        let mut lines = vec![format!("{}: {mode}", tr("Suchziel", "Search target"))];
        for (key, label, default) in [
            (
                "paths",
                tr("Suchordner/-dateien", "Search folders/files"),
                json!([]),
            ),
            ("pattern", tr("Muster", "Pattern"), Value::Null),
            (
                "term",
                tr("Weitere Begriffe (UND)", "Additional terms (AND)"),
                json!([]),
            ),
            ("encoding", tr("Kodierung", "Encoding"), json!("utf-8")),
            ("exclude", tr("Ausschlüsse", "Exclusions"), json!([])),
        ] {
            lines.push(format!(
                "{label}: {}",
                pretty(config.get(key).unwrap_or(&default))
            ));
        }
        for (key, label) in [
            ("regex", tr("Regulärer Ausdruck", "Regular expression")),
            (
                "case_sensitive",
                tr("Groß-/Kleinschreibung", "Case-sensitive"),
            ),
            ("exact", tr("Ganzes Ziel", "Whole target")),
            (
                "literal_wildcards",
                tr("Platzhalter wörtlich", "Literal wildcards"),
            ),
            (
                "hidden",
                tr("Versteckte Bereiche einbeziehen", "Include hidden items"),
            ),
            (
                "local_only",
                tr(
                    "Nur lokal vorhandene Inhalte lesen",
                    "Read only locally available content",
                ),
            ),
            (
                "ocr",
                tr(
                    "Bild-OCR im Dokumenttext (Deutsch/Englisch)",
                    "Image OCR in document text (German/English)",
                ),
            ),
            (
                "pdf_ocr",
                tr(
                    "PDF-OCR für textlose Seiten (Deutsch/Englisch)",
                    "PDF OCR for textless pages (German/English)",
                ),
            ),
            (
                "pptx_ocr",
                tr(
                    "OCR für eingebettete PPTX-Bilder (Deutsch/Englisch)",
                    "OCR for embedded PPTX images (German/English)",
                ),
            ),
        ] {
            let status = if config[key] == true {
                tr("Ja", "Yes")
            } else {
                tr("Nein", "No")
            };
            lines.push(format!("{label}: {status}"));
        }
        for (key, label) in [
            ("only", tr("Datei-/Ordnertyp", "File/folder type")),
            ("max_depth", tr("Ordner-Tiefengrenze", "Folder depth limit")),
            (
                "effectiveArchiveDepth",
                tr("Archiv-Tiefengrenze", "Archive depth limit"),
            ),
            (
                "max_archive_member_bytes",
                tr(
                    "Entpackte Einzelgrenze (Bytes)",
                    "Extracted single-file limit (bytes)",
                ),
            ),
            (
                "max_archive_total_bytes",
                tr(
                    "Entpacktes Gesamtbudget (Bytes)",
                    "Extracted total budget (bytes)",
                ),
            ),
            (
                "max_archive_ratio",
                tr(
                    "Maximales Kompressionsverhältnis",
                    "Maximum compression ratio",
                ),
            ),
            ("min_size", tr("Mindestgröße", "Minimum size")),
            ("max_size", tr("Höchstgröße", "Maximum size")),
            ("min_width", tr("Mindestbreite", "Minimum width")),
            ("max_width", tr("Höchstbreite", "Maximum width")),
            ("min_height", tr("Mindesthöhe", "Minimum height")),
            ("max_height", tr("Höchsthöhe", "Maximum height")),
            ("modified_from", tr("Geändert ab", "Modified from")),
            ("modified_to", tr("Geändert bis", "Modified to")),
            ("created_from", tr("Erstellt ab", "Created from")),
            ("created_to", tr("Erstellt bis", "Created to")),
            ("metadata_field", tr("Metadatenfelder", "Metadata fields")),
        ] {
            if let Some(value) = config.get(key).filter(|value| !value.is_null()) {
                lines.push(format!("{label}: {}", pretty(value)));
            }
        }
        if let Some(criteria) = config.get("criteria").filter(|value| !value.is_null()) {
            lines.push(format!(
                "{}:\n{}",
                tr("Zusätzlicher Kriterienbaum", "Additional criteria tree"),
                pretty(criteria)
            ));
        }
        if let Some(limits) = config.get("fixedLimits") {
            lines.push(format!(
                "{}:\n{}",
                tr("Feste Leser-/Kataloggrenzen", "Fixed reader/catalog limits"),
                pretty(limits)
            ));
        }
        lines.join("\n")
    }

    pub fn display_text(&self) -> String {
        let run_id = self.object["runID"].as_str().unwrap_or("–");
        let mut lines = vec![format!("{}: {run_id}", tr("Laufkennung", "Run ID"))];
        for (key, label) in [
            ("startedAt", tr("Beginn", "Started")),
            ("capturedAt", tr("Kernstand", "Core snapshot")),
        ] {
            if let Some(date) = self.object[key].as_f64().and_then(iso_timestamp) {
                lines.push(format!("{label}: {date}"));
            }
        }
        if let Some(error) = self.object["error"].as_str() {
            lines.push(format!("{}: {error}", tr("Fehler", "Error")));
        }
        if let Some(dates) = self.object.get("dateResolution") {
            lines.push(format!(
                "\n{}\n{}",
                tr(
                    "Tatsächlich verwendete Kalendergrenzen (inklusive)",
                    "Actual calendar bounds used (inclusive)"
                ),
                pretty(dates)
            ));
        }
        lines.push(
            tr(
                "\nGezählt werden Ereignisse, keine eindeutigen Objekte. Ausgelassene Teilbäume haben eine unbekannte Größe. Gekürzte Beispiele sind Anzeigetexte, keine vollständigen Pfade oder Archividentitäten.",
                "\nCounts reflect events, not unique objects. Omitted subtrees have unknown size. Truncated examples are display text, not full paths or archive identities.",
            )
            .into(),
        );
        for (category, title) in [
            (
                "intentional",
                tr("Absichtlich ausgelassen", "Intentionally omitted"),
            ),
            (
                "readError",
                tr("Technische Einschränkungen", "Technical restrictions"),
            ),
            ("budget", tr("Ausgeschöpfte Budgets", "Exhausted budgets")),
        ] {
            lines.push(format!("\n{title}"));
            let mut items = self
                .reasons()
                .iter()
                .filter(|reason| reason["category"] == category)
                .peekable();
            if items.peek().is_none() {
                lines.push(tr("Keine Ereignisse gemeldet.", "No events reported.").into());
            }
            for item in items {
                let count = nonnegative_integer(&item["count"]).unwrap_or(0);
                let id = item["id"].as_str().unwrap_or_default();
                let label = item["label"].as_str().unwrap_or_default();
                let capped = if item["countCapped"] == true {
                    tr("mindestens ", "at least ")
                } else {
                    ""
                };
                let unit = if count == 1 {
                    tr("Ereignis", "event")
                } else {
                    tr("Ereignisse", "events")
                };
                lines.push(format!("{label} [{id}]: {capped}{count} {unit}"));
                if let Some(examples) = item["examples"].as_array() {
                    for example in examples {
                        let path = pretty(example.get("path").unwrap_or(&Value::Null));
                        let suffix = if example["truncated"] == true {
                            tr(" … [gekürzt]", " … [truncated]")
                        } else {
                            ""
                        };
                        lines.push(format!("  {path}{suffix}"));
                    }
                }
                lines.push(
                    tr(
                        "  Höchstens drei Beispiele; weitere Ereignisse werden nur gezählt.",
                        "  At most three examples; additional events are only counted.",
                    )
                    .into(),
                );
            }
        }
        lines.push(format!(
            "\n{}\n{}",
            tr("Kriterien und Grenzen des Laufs", "Run criteria and limits"),
            self.configuration_text()
        ));
        lines.push(format!(
            "\n{}\n{}",
            tr("Berichtsgrenzen", "Report limits"),
            pretty(self.object.get("reportLimits").unwrap_or(&json!({})))
        ));
        lines.push(
            tr(
                "\nDer Lauf prüft die angefragten Kriterien und darf nach einem ausreichenden Treffer früh aufhören. Dieser Bericht ist kein Nachweis vollständig gelesener oder unbeschädigter Inhalte. Ein laufender, abgebrochener oder eingeschränkter Lauf belegt keine vollständige Abdeckung.",
                "\nThe run checks the requested criteria and may stop early after a sufficient match. This report is not proof of completely read or undamaged content. A running, cancelled, or restricted run does not prove complete coverage.",
            )
            .into(),
        );
        lines.join("\n")
    }
}

fn pretty(value: &Value) -> String {
    serde_json::to_string_pretty(value).unwrap_or_default()
}

fn iso_timestamp(seconds: f64) -> Option<String> {
    if !seconds.is_finite()
        || seconds < libc::time_t::MIN as f64
        || seconds >= libc::time_t::MAX as f64
    {
        return None;
    }
    let timestamp = seconds.floor() as libc::time_t;
    let mut calendar = std::mem::MaybeUninit::<libc::tm>::uninit();
    // gmtime_r schreibt die Ausgabe nur bei einem darstellbaren Datum.
    let calendar = unsafe {
        if libc::gmtime_r(&timestamp, calendar.as_mut_ptr()).is_null() {
            return None;
        }
        calendar.assume_init()
    };
    Some(format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z",
        i64::from(calendar.tm_year) + 1900,
        calendar.tm_mon + 1,
        calendar.tm_mday,
        calendar.tm_hour,
        calendar.tm_min,
        calendar.tm_sec
    ))
}
