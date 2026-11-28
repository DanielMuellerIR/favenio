use crate::control::{is_uuid, nonnegative_integer};
use crate::dates::{has_duplicate_keys, resolution};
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
        let prefix = "Keine Treffer. ";
        let Some(report) = report.filter(|value| value.state() == "finished") else {
            return format!("{prefix}Abdeckung unbekannt.");
        };
        if report.coverage() == "withinRequestedScope" {
            return format!("{prefix}Im angefragten Umfang gesucht.");
        }
        for (category, title) in [
            ("readError", "Eingeschränkte Suche"),
            ("budget", "Suchgrenze erreicht"),
            ("intentional", "Auslassung"),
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
            return format!("{prefix}Der Suchlauf meldet Warnungen.");
        }
        format!("{prefix}Abdeckung unbekannt.")
    }

    pub fn summary(&self) -> &'static str {
        match self.state() {
            "paused" => "Suche pausiert – weitere Treffer möglich",
            "running" => "Suche läuft – vorläufiger Bericht",
            "finished" if self.coverage() == "incomplete" => {
                "Suche beendet – Abdeckung eingeschränkt"
            }
            "finished" => "Suchlauf im angefragten Umfang beendet",
            "cancelled" => "Suche abgebrochen – Abdeckung unvollständig",
            "limitReached" => "20-Treffer-Grenze erreicht – Abdeckung unvollständig",
            "failed" => "Suche fehlgeschlagen – Abdeckung unvollständig",
            "recorded" => "Übernommene Treffer – kein Bericht des ursprünglichen Suchlaufs",
            _ => "Bericht noch nicht verfügbar – Abdeckung unbekannt",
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
            return "Unbekannt.".into();
        }
        if config["truncated"] == true {
            return "Konfiguration überschreitet die Berichtsgrenze und ist gekürzt. Der Export enthält nur den ausdrücklich gekennzeichneten Anfang; vollständige Kriterien sind daraus nicht rekonstruierbar.".into();
        }
        if config.get("paths").is_none() {
            return format!("Kernbericht steht aus. Auftrag:\n{}", pretty(config));
        }
        let has_metadata_fields = config["metadata_field"]
            .as_array()
            .is_some_and(|fields| !fields.is_empty() && fields.iter().all(Value::is_string));
        let mode = if config["metadata"] == true || has_metadata_fields {
            "Metadaten"
        } else if config["document_text"] == true {
            "Dokumenttext"
        } else if config["content"] == true {
            "Inhalt"
        } else {
            "Name"
        };
        let mut lines = vec![format!("Suchziel: {mode}")];
        for (key, label, default) in [
            ("paths", "Suchordner/-dateien", json!([])),
            ("pattern", "Muster", Value::Null),
            ("term", "Weitere Begriffe (UND)", json!([])),
            ("encoding", "Kodierung", json!("utf-8")),
            ("exclude", "Ausschlüsse", json!([])),
        ] {
            lines.push(format!(
                "{label}: {}",
                pretty(config.get(key).unwrap_or(&default))
            ));
        }
        for (key, label) in [
            ("regex", "Regulärer Ausdruck"),
            ("case_sensitive", "Groß-/Kleinschreibung"),
            ("exact", "Ganzes Ziel"),
            ("literal_wildcards", "Platzhalter wörtlich"),
            ("hidden", "Versteckte Bereiche einbeziehen"),
            ("local_only", "Nur lokal vorhandene Inhalte lesen"),
            ("ocr", "Bild-OCR im Dokumenttext (Deutsch/Englisch)"),
            ("pdf_ocr", "PDF-OCR für textlose Seiten (Deutsch/Englisch)"),
            (
                "pptx_ocr",
                "OCR für eingebettete PPTX-Bilder (Deutsch/Englisch)",
            ),
        ] {
            let status = if config[key] == true { "Ja" } else { "Nein" };
            lines.push(format!("{label}: {status}"));
        }
        for (key, label) in [
            ("only", "Datei-/Ordnertyp"),
            ("max_depth", "Ordner-Tiefengrenze"),
            ("effectiveArchiveDepth", "Archiv-Tiefengrenze"),
            ("max_archive_member_bytes", "Entpackte Einzelgrenze (Bytes)"),
            ("max_archive_total_bytes", "Entpacktes Gesamtbudget (Bytes)"),
            ("max_archive_ratio", "Maximales Kompressionsverhältnis"),
            ("min_size", "Mindestgröße"),
            ("max_size", "Höchstgröße"),
            ("min_width", "Mindestbreite"),
            ("max_width", "Höchstbreite"),
            ("min_height", "Mindesthöhe"),
            ("max_height", "Höchsthöhe"),
            ("modified_from", "Geändert ab"),
            ("modified_to", "Geändert bis"),
            ("created_from", "Erstellt ab"),
            ("created_to", "Erstellt bis"),
            ("metadata_field", "Metadatenfelder"),
        ] {
            if let Some(value) = config.get(key).filter(|value| !value.is_null()) {
                lines.push(format!("{label}: {}", pretty(value)));
            }
        }
        if let Some(criteria) = config.get("criteria").filter(|value| !value.is_null()) {
            lines.push(format!("Zusätzlicher Kriterienbaum:\n{}", pretty(criteria)));
        }
        if let Some(limits) = config.get("fixedLimits") {
            lines.push(format!("Feste Leser-/Kataloggrenzen:\n{}", pretty(limits)));
        }
        lines.join("\n")
    }

    pub fn display_text(&self) -> String {
        let run_id = self.object["runID"].as_str().unwrap_or("–");
        let mut lines = vec![format!("Laufkennung: {run_id}")];
        for (key, label) in [("startedAt", "Beginn"), ("capturedAt", "Kernstand")] {
            if let Some(date) = self.object[key].as_f64().and_then(iso_timestamp) {
                lines.push(format!("{label}: {date}"));
            }
        }
        if let Some(error) = self.object["error"].as_str() {
            lines.push(format!("Fehler: {error}"));
        }
        if let Some(dates) = self.object.get("dateResolution") {
            lines.push(format!(
                "\nTatsächlich verwendete Kalendergrenzen (inklusive)\n{}",
                pretty(dates)
            ));
        }
        lines.push("\nGezählt werden Ereignisse, keine eindeutigen Objekte. Ausgelassene Teilbäume haben eine unbekannte Größe. Gekürzte Beispiele sind Anzeigetexte, keine vollständigen Pfade oder Archividentitäten.".into());
        for (category, title) in [
            ("intentional", "Absichtlich ausgelassen"),
            ("readError", "Technische Einschränkungen"),
            ("budget", "Ausgeschöpfte Budgets"),
        ] {
            lines.push(format!("\n{title}"));
            let mut items = self
                .reasons()
                .iter()
                .filter(|reason| reason["category"] == category)
                .peekable();
            if items.peek().is_none() {
                lines.push("Keine Ereignisse gemeldet.".into());
            }
            for item in items {
                let count = nonnegative_integer(&item["count"]).unwrap_or(0);
                let id = item["id"].as_str().unwrap_or_default();
                let label = item["label"].as_str().unwrap_or_default();
                let capped = if item["countCapped"] == true {
                    "mindestens "
                } else {
                    ""
                };
                let unit = if count == 1 { "Ereignis" } else { "Ereignisse" };
                lines.push(format!("{label} [{id}]: {capped}{count} {unit}"));
                if let Some(examples) = item["examples"].as_array() {
                    for example in examples {
                        let path = pretty(example.get("path").unwrap_or(&Value::Null));
                        let suffix = if example["truncated"] == true {
                            " … [gekürzt]"
                        } else {
                            ""
                        };
                        lines.push(format!("  {path}{suffix}"));
                    }
                }
                lines.push(
                    "  Höchstens drei Beispiele; weitere Ereignisse werden nur gezählt.".into(),
                );
            }
        }
        lines.push(format!(
            "\nKriterien und Grenzen des Laufs\n{}",
            self.configuration_text()
        ));
        lines.push(format!(
            "\nBerichtsgrenzen\n{}",
            pretty(self.object.get("reportLimits").unwrap_or(&json!({})))
        ));
        lines.push("\nDer Lauf prüft die angefragten Kriterien und darf nach einem ausreichenden Treffer früh aufhören. Dieser Bericht ist kein Nachweis vollständig gelesener oder unbeschädigter Inhalte. Ein laufender, abgebrochener oder eingeschränkter Lauf belegt keine vollständige Abdeckung.".into());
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
