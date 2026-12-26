use crate::content::ContentSourceGeneration;
use crate::dates;
use crate::engine::Engine;
use crate::hit::{display_os_path, Hit};
use crate::i18n::tr;
use crate::materialize::{Directory, MaterializationOutcome, Materialized, Materializer};
use crate::process::{self, Cancellation};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::fs::OpenOptions;
use std::io::{self, BufWriter, Write};
use std::os::unix::fs::OpenOptionsExt;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

const SCOPE_LIMIT: usize = 50_000;
const PATH_LIMIT: usize = 16_384;
const JSON_LIMIT: usize = 32 * 1024 * 1024;
const READING_LIMIT: u64 = 64 * 1024 * 1024 * 1024;
const TIME_LIMIT: Duration = Duration::from_secs(300);
const MEMBER_LIMIT: u64 = 256 * 1024 * 1024;
const ARCHIVE_LIMIT: u64 = 1024 * 1024 * 1024;
const RATIO_LIMIT: f64 = 1000.0;

pub enum DuplicateEvent {
    Progress {
        schema_version: u64,
        phase: String,
        done: usize,
        total: usize,
        read_bytes: u64,
        current_id: Option<String>,
    },
    Result(Value),
    Error(String),
}

pub struct DuplicateJob {
    cancellation: Cancellation,
}

impl DuplicateJob {
    pub fn start(
        hits: Vec<Arc<Hit>>,
        engine: &Engine,
        materializer: Materializer,
        local_only: bool,
        mut events: impl FnMut(DuplicateEvent) + Send + 'static,
    ) -> Result<Self, String> {
        let deadline = Instant::now() + TIME_LIMIT;
        if hits.len() > SCOPE_LIMIT
            || hits.iter().any(|hit| {
                let path = hit.identity().filesystem_path_data();
                !path.starts_with(b"/") || path.contains(&0) || path.len() > PATH_LIMIT
            })
        {
            return Err(tr(
                "Ungültige oder zu große Dublettenmenge.",
                "Invalid or oversized duplicate set.",
            )
            .to_owned());
        }
        let cancellation = Cancellation::new();
        let worker = cancellation.clone();
        let engine = engine.clone();
        thread::Builder::new()
            .name("favenio-duplicates".to_owned())
            .spawn(move || {
                let outcome = check_duplicates(
                    &hits,
                    &engine,
                    &materializer,
                    local_only,
                    deadline,
                    &worker,
                    &mut events,
                );
                if !worker.is_cancelled() {
                    events(match outcome {
                        Ok(result) => DuplicateEvent::Result(result),
                        Err(error) if error.kind() == io::ErrorKind::TimedOut => {
                            DuplicateEvent::Error(
                                tr(
                                    "Zeitgrenze einschließlich Archivvorbereitung erreicht.",
                                    "Time limit reached, including archive preparation.",
                                )
                                .to_owned(),
                            )
                        }
                        Err(error) => DuplicateEvent::Error(error.to_string()),
                    });
                }
            })
            .map_err(|error| error.to_string())?;
        Ok(Self { cancellation })
    }

    pub fn cancel(&self) {
        self.cancellation.cancel();
    }

    #[cfg(target_os = "macos")]
    pub(crate) fn force_cancel(&self) {
        self.cancellation.force_cancel();
    }

    pub fn active_pid(&self) -> Option<u32> {
        self.cancellation.pid()
    }
}

impl Drop for DuplicateJob {
    fn drop(&mut self) {
        self.cancel();
    }
}

fn remaining(deadline: Instant, cancellation: &Cancellation) -> io::Result<Duration> {
    if cancellation.is_cancelled() {
        return Err(io::ErrorKind::Interrupted.into());
    }
    deadline
        .checked_duration_since(Instant::now())
        .filter(|remaining| !remaining.is_zero())
        .ok_or_else(|| io::ErrorKind::TimedOut.into())
}

fn source_path(hit: &Hit) -> Value {
    let identity = hit.identity();
    let mut value = json!({"filesystemPath": identity.filesystem_path});
    if let Some(raw) = &identity.filesystem_path_bytes {
        value["filesystemPathBytes"] = json!(STANDARD.encode(raw));
    }
    value
}

fn unavailable(item: &mut Value, reason: &str, message: &str) {
    let start = message
        .char_indices()
        .rev()
        .nth(1023)
        .map_or(0, |(index, _)| index);
    let message = if message.is_empty() {
        tr(
            "Archivmitglied nicht prüfbar.",
            "Archive member cannot be checked.",
        )
    } else {
        &message[start..]
    };
    item["unavailable"] = json!({"reason": reason, "message": message});
}

fn check_local_archive_root(
    hit: &Hit,
    engine: &Engine,
    deadline: Instant,
    cancellation: &Cancellation,
) -> io::Result<()> {
    let mut source = source_path(hit);
    source["archiveMembers"] = json!([]);
    let mut child = engine.command();
    child
        .arg(&engine.script)
        .args(["--local-only", "--extract-json", &source.to_string()]);
    let timeout = deadline.min(Instant::now() + Duration::from_secs(2));
    let probe = process::capture(&mut child, cancellation, PATH_LIMIT + 1, Some(timeout))?;
    if probe.exit.status == 0 && !probe.exit.signalled && probe.stdout.len() > 1 {
        return Ok(());
    }
    Err(io::Error::other(probe.exit.error.unwrap_or_else(|| {
        tr(
            "Archivwurzel nicht sicher lokal verfügbar oder Vortest abgebrochen.",
            "Archive root is not reliably available locally or pre-check was cancelled.",
        )
        .to_owned()
    })))
}

fn archive_reserve(hit: &Hit, used: u64) -> Result<u64, &'static str> {
    let limits = hit
        .content_preview
        .as_ref()
        .and_then(|preview| preview.value.get("archiveLimits"));
    let bytes = |key: &str, default| {
        limits
            .and_then(|value| value[key].as_u64())
            .unwrap_or(default)
    };
    let reserve = bytes("memberBytes", MEMBER_LIMIT);
    let ratio = limits
        .and_then(|value| value["ratio"].as_f64())
        .unwrap_or(RATIO_LIMIT);
    if reserve == 0
        || reserve > MEMBER_LIMIT
        || bytes("totalBytes", ARCHIVE_LIMIT) > ARCHIVE_LIMIT
        || ratio > RATIO_LIMIT
    {
        return Err(tr(
            "Gespeicherte Archivgrenzen überschreiten 256 MiB je Mitglied, 1 GiB je Auftrag oder Ratio 1000.",
            "Stored archive limits exceed 256 MiB per member, 1 GiB per request, or ratio 1000.",
        ));
    }
    if reserve > ARCHIVE_LIMIT - used {
        return Err(tr(
            "Keine ausreichende Reserve für das nächste Archivmitglied (höchstens 1 GiB befristete Dateien).",
            "Insufficient reserve for the next archive member (at most 1 GiB of temporary files).",
        ));
    }
    Ok(reserve)
}

struct Prepared {
    items: Vec<Value>,
    guards: HashMap<usize, ContentSourceGeneration>,
    _leases: Vec<Materialized>,
}

fn prepare(
    hits: &[Arc<Hit>],
    engine: &Engine,
    materializer: &Materializer,
    local_only: bool,
    deadline: Instant,
    cancellation: &Cancellation,
    events: &mut impl FnMut(DuplicateEvent),
) -> io::Result<Prepared> {
    let mut prepared = Prepared {
        items: Vec::with_capacity(hits.len()),
        guards: HashMap::new(),
        _leases: Vec::new(),
    };
    let total = hits.iter().filter(|hit| hit.is_member()).count();
    let mut used = 0;
    let mut done = 0;
    for (index, hit) in hits.iter().enumerate() {
        remaining(deadline, cancellation)?;
        let key = index.to_string();
        let mut item = source_path(hit);
        item["id"] = json!(key);
        prepared.items.push(item);
        if !hit.is_member() {
            continue;
        }
        let item = prepared.items.last_mut().expect("current duplicate item");
        let position = done;
        done += 1;
        let reserve = match archive_reserve(hit, used) {
            Ok(reserve) => reserve,
            Err(message) => {
                unavailable(item, "archiveLimit", message);
                continue;
            }
        };
        events(DuplicateEvent::Progress {
            schema_version: 2,
            phase: "materialize".into(),
            done: position,
            total,
            read_bytes: used,
            current_id: Some(index.to_string()),
        });
        if local_only {
            if let Err(error) = check_local_archive_root(hit, engine, deadline, cancellation) {
                remaining(deadline, cancellation)?;
                unavailable(item, "archiveError", &error.to_string());
                continue;
            }
        }
        let request = materializer.request(hit, local_only, true);
        let outcome = loop {
            let left = match remaining(deadline, cancellation) {
                Ok(left) => left,
                Err(error) => {
                    request.cancel();
                    return Err(error);
                }
            };
            if let Some(outcome) = request.wait_timeout(left.min(Duration::from_millis(50))) {
                break outcome;
            }
        };
        match outcome {
            MaterializationOutcome::Ready(materialized) => {
                let proof = materialized
                    .source
                    .as_ref()
                    .zip(materialized.leaf.as_ref())
                    .and_then(|(source, leaf)| {
                        let size = leaf.size.parse::<u64>().ok()?;
                        (size <= reserve).then_some((source, leaf, size))
                    });
                if let Some((source, leaf, size)) = proof {
                    let mut guard = source_path(hit);
                    guard["generation"] = source.value();
                    let path = materialized.path.as_os_str();
                    *item = json!({
                        "id": key, "filesystemPath": display_os_path(path),
                        "expectedGeneration": leaf.value(), "sourceGuard": guard,
                    });
                    if path.to_str().is_none() {
                        item["filesystemPathBytes"] =
                            json!(STANDARD.encode(path.as_encoded_bytes()));
                    }
                    prepared.guards.insert(index, source.clone());
                    prepared._leases.push(*materialized);
                    used += size;
                } else {
                    unavailable(
                        item,
                        "archiveError",
                        tr(
                            "Materialisierung ohne passenden Generationsbeleg oder zu groß.",
                            "Materialization lacks matching generation proof or is too large.",
                        ),
                    );
                }
            }
            MaterializationOutcome::Failed(message) => unavailable(item, "archiveError", &message),
            MaterializationOutcome::Cancelled => unavailable(
                item,
                "archiveError",
                tr(
                    "Materialisierung abgebrochen.",
                    "Materialization cancelled.",
                ),
            ),
        }
    }
    Ok(prepared)
}

struct RequestWriter<'a, W> {
    inner: W,
    written: usize,
    deadline: Instant,
    cancellation: &'a Cancellation,
}

impl<W: Write> Write for RequestWriter<'_, W> {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        remaining(self.deadline, self.cancellation)?;
        if bytes.len() > JSON_LIMIT - self.written {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                tr("Auftrag überschreitet 32 MiB.", "Request exceeds 32 MiB."),
            ));
        }
        let written = self.inner.write(bytes)?;
        self.written += written;
        Ok(written)
    }

    fn flush(&mut self) -> io::Result<()> {
        remaining(self.deadline, self.cancellation)?;
        self.inner.flush()
    }
}

fn check_duplicates(
    hits: &[Arc<Hit>],
    engine: &Engine,
    materializer: &Materializer,
    local_only: bool,
    deadline: Instant,
    cancellation: &Cancellation,
    events: &mut impl FnMut(DuplicateEvent),
) -> io::Result<Value> {
    let prepared = prepare(
        hits,
        engine,
        materializer,
        local_only,
        deadline,
        cancellation,
        events,
    )?;
    let schema = if prepared.items.iter().any(|item| {
        item.get("filesystemPathBytes").is_some()
            || item["sourceGuard"].get("filesystemPathBytes").is_some()
    }) {
        3
    } else {
        2
    };
    let directory = Directory::create(&std::env::temp_dir(), "favenio-duplicates-")?;
    let request = directory.0.join("request.json");
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&request)?;
    {
        let mut writer = BufWriter::new(RequestWriter {
            inner: file,
            written: 0,
            deadline,
            cancellation,
        });
        let seconds = remaining(deadline, cancellation)?.as_secs_f64();
        write!(
            writer,
            "{{\"schemaVersion\":{schema},\"limits\":{{\"maxSeconds\":{seconds}}},\"items\":["
        )?;
        for (index, item) in prepared.items.iter().enumerate() {
            if index > 0 {
                writer.write_all(b",")?;
            }
            serde_json::to_writer(&mut writer, item)?;
        }
        writer.write_all(b"]}")?;
        writer.flush()?;
    }
    let mut command = engine.command();
    command
        .arg(&engine.script)
        .arg("--duplicates-file")
        .arg(&request);
    if local_only {
        command.arg("--local-only");
    }
    let mut reply = Reply {
        result: None,
        buffer: Vec::new(),
    };
    let mut consume = |line: &[u8]| {
        if cancellation.is_cancelled() {
            return Err(io::ErrorKind::Interrupted.into());
        }
        read_reply(line, hits.len(), &prepared.guards, events)
    };
    let exit = process::visit_stdout(&mut command, cancellation, Some(deadline), |chunk| {
        reply.feed(chunk, &mut consume)
    })?;
    if !reply.buffer.is_empty() {
        let final_frame = std::mem::take(&mut reply.buffer);
        reply.line(&final_frame, &mut consume)?;
    }
    let result = reply.result.filter(|result| {
        let expected = if result["complete"] == true {
            i32::from(result["groups"].as_array().is_some_and(Vec::is_empty))
        } else {
            2
        };
        !exit.signalled && exit.status == expected
    });
    result.ok_or_else(|| {
        io::Error::other(exit.error.unwrap_or_else(|| {
            tr(
                "Kern ohne vollständigen Dublettenbeleg beendet.",
                "Core exited without a complete duplicate proof.",
            )
            .to_owned()
        }))
    })
}

type Guards = HashMap<usize, ContentSourceGeneration>;

fn scope_index(value: &Value, scope: usize) -> Option<usize> {
    let text = value.as_str()?;
    let index = text.parse::<usize>().ok()?;
    (index < scope && index.to_string() == text).then_some(index)
}

fn schema_allowed(value: &Value) -> bool {
    matches!(value.as_u64(), Some(1..=3))
}

fn proof_valid(value: &Value, scope: usize, guarded: &Guards) -> Option<()> {
    let state = value["state"].as_str()?;
    let complete = value["complete"].as_bool()?;
    let count = usize::try_from(value["scopeCount"].as_u64()?).ok()?;
    let hashed = usize::try_from(value["hashedFiles"].as_u64()?).ok()?;
    let read = value["readBytes"].as_u64()?;
    let issue_count = usize::try_from(value["issueCount"].as_u64()?).ok()?;
    let issues = value["issues"].as_array()?;
    let groups = value["groups"].as_array()?;
    let files = value["files"].as_object()?;
    let checked = value["checkedAt"].as_str()?;
    if !schema_allowed(&value["schemaVersion"])
        || !matches!(state, "completed" | "partial" | "limited" | "cancelled")
        || complete != (state == "completed")
        || count != scope
        || hashed > scope
        || read > READING_LIMIT + 1
        || issue_count > scope + 1
        || issues.len() != issue_count.min(32)
        || (complete && issue_count != 0)
        || (state == "partial" && issue_count == 0)
        || (matches!(state, "limited" | "cancelled") && !groups.is_empty())
        || !dates::is_iso(checked)
    {
        return None;
    }
    let mut member_ids = HashSet::new();
    let mut group_ids = HashSet::new();
    for group in groups {
        let id = group["id"].as_str()?;
        let members = group["memberIDs"].as_array()?;
        let size = group["size"].as_u64()?;
        let physical = group["physicalFiles"].as_u64()?;
        let digest = group["sha256"].as_str()?;
        if !group_ids.insert(id)
            || members.len() < 2
            || group["byteVerified"] != true
            || !(1..=members.len() as u64).contains(&physical)
            || digest.len() != 64
            || !digest
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
        {
            return None;
        }
        let mut physical_files = HashSet::new();
        for member in members {
            let index = scope_index(member, scope)?;
            let file = files.get(member.as_str()?)?;
            let generation = ContentSourceGeneration::parse(&file["sourceGeneration"])?;
            let guard = optional_generation(&file["guardGeneration"])?;
            if !member_ids.insert(index)
                || file["size"].as_u64()? != size
                || file["linkCount"].as_u64()? == 0
                || !matches!(
                    file["linkKind"].as_str()?,
                    "regular" | "hardlink" | "symbolic"
                )
                || generation.size != size.to_string()
                || guard.as_ref() != guarded.get(&index)
            {
                return None;
            }
            physical_files.insert((generation.device, generation.inode));
        }
        if physical_files.len() as u64 != physical {
            return None;
        }
    }
    if files.len() != member_ids.len() {
        return None;
    }
    for issue in issues {
        issue["reason"].as_str()?;
        let message = issue["message"].as_str()?;
        if message.is_empty()
            || (!issue["id"].is_null() && scope_index(&issue["id"], scope).is_none())
        {
            return None;
        }
    }
    Some(())
}

fn optional_generation(value: &Value) -> Option<Option<ContentSourceGeneration>> {
    if value.is_null() {
        Some(None)
    } else {
        ContentSourceGeneration::parse(value).map(Some)
    }
}

fn progress(value: &Value, scope: usize) -> Option<DuplicateEvent> {
    let total = usize::try_from(value["total"].as_u64()?).ok()?;
    let done = usize::try_from(value["done"].as_u64()?).ok()?;
    let read_bytes = value["readBytes"].as_u64()?;
    if !schema_allowed(&value["schemaVersion"])
        || total > scope
        || done > total
        || !matches!(
            value["phase"].as_str()?,
            "facts" | "hash" | "confirm" | "validate"
        )
        || (!value["currentID"].is_null() && scope_index(&value["currentID"], scope).is_none())
    {
        return None;
    }
    Some(DuplicateEvent::Progress {
        schema_version: value["schemaVersion"].as_u64()?,
        phase: value["phase"].as_str()?.into(),
        done,
        total,
        read_bytes,
        current_id: value["currentID"].as_str().map(str::to_owned),
    })
}

#[cfg(target_os = "macos")]
pub(crate) fn validate_proof(value: &Value, scope: usize, guards: Guards) -> bool {
    proof_valid(value, scope, &guards).is_some()
}

fn read_reply(
    line: &[u8],
    scope: usize,
    guards: &Guards,
    events: &mut impl FnMut(DuplicateEvent),
) -> io::Result<Option<Value>> {
    let invalid = |reason| io::Error::new(io::ErrorKind::InvalidData, reason);
    let bad_stream = || tr("Ungültiger Antwortstrom.", "Invalid response stream.");
    if dates::has_duplicate_keys(line) {
        return Err(invalid(bad_stream()));
    }
    let value: Value = serde_json::from_slice(line).map_err(|_| invalid(bad_stream()))?;
    if value["type"] == "duplicateProgress" {
        events(
            progress(&value, scope)
                .ok_or_else(|| invalid(tr("Ungültiger Fortschritt.", "Invalid progress.")))?,
        );
        return Ok(None);
    }
    if value["type"] != "duplicateResult" || proof_valid(&value, scope, guards).is_none() {
        return Err(invalid(tr(
            "Ungültiger Dublettenbeleg.",
            "Invalid duplicate proof.",
        )));
    }
    Ok(Some(value))
}

struct Reply {
    result: Option<Value>,
    buffer: Vec<u8>,
}

impl Reply {
    fn line(
        &mut self,
        line: &[u8],
        consume: &mut impl FnMut(&[u8]) -> io::Result<Option<Value>>,
    ) -> io::Result<()> {
        if line.is_empty() || self.result.is_some() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                tr("Ungültiger Antwortstrom.", "Invalid response stream."),
            ));
        }
        self.result = consume(line)?;
        Ok(())
    }

    fn feed(
        &mut self,
        bytes: &[u8],
        consume: &mut impl FnMut(&[u8]) -> io::Result<Option<Value>>,
    ) -> io::Result<()> {
        for chunk in bytes.split_inclusive(|byte| *byte == b'\n') {
            let newline = chunk.ends_with(b"\n");
            let frame = if newline {
                &chunk[..chunk.len() - 1]
            } else {
                chunk
            };
            if frame.len() > JSON_LIMIT - self.buffer.len() {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    tr("Antwort überschreitet 32 MiB.", "Response exceeds 32 MiB."),
                ));
            }
            if newline && self.buffer.is_empty() {
                self.line(frame, consume)?;
            } else {
                self.buffer.extend_from_slice(frame);
                if newline {
                    let mut buffer = std::mem::take(&mut self.buffer);
                    self.line(&buffer, consume)?;
                    buffer.clear();
                    self.buffer = buffer;
                }
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::{Path, PathBuf};
    use std::sync::mpsc;

    fn engine(script: PathBuf) -> Engine {
        Engine {
            python: std::env::var_os("FAVENIO_PYTHON")
                .map(PathBuf::from)
                .unwrap_or_else(|| PathBuf::from("python3")),
            script,
        }
    }

    #[test]
    fn compares_real_archive_with_files_and_keeps_bad_member_in_scope() {
        let folder = Directory::create(&std::env::temp_dir(), "favenio-duplicate-test-").unwrap();
        let script = std::env::var_os("FAVENIO_ENGINE")
            .map(PathBuf::from)
            .unwrap_or_else(|| Path::new(env!("CARGO_MANIFEST_DIR")).join("../favenio.py"));
        let engine = engine(script);
        let fixture = engine
            .command()
            .arg("-c")
            .arg(
                r#"
import pathlib, sys, zipfile
root = pathlib.Path(sys.argv[1])
payload = b'duplicate test content'
for path in ('needle-a', 'needle-b'):
    (root / path).write_bytes(payload)
for archive in ('good.zip', 'bad.zip'):
    with zipfile.ZipFile(root / archive, 'w', zipfile.ZIP_STORED) as z:
        z.writestr('needle-member', payload)
broken = root / 'bad.zip'
data = broken.read_bytes().replace(payload, b'!' + payload[1:], 1)
broken.write_bytes(data)
"#,
            )
            .arg(&folder.0)
            .status()
            .unwrap();
        assert!(fixture.success());
        let search = engine
            .command()
            .arg(&engine.script)
            .args([
                "--json",
                "--json-path-bytes",
                "--archive-depth",
                "1",
                "needle",
            ])
            .arg(&folder.0)
            .output()
            .unwrap();
        assert!(
            search.status.success(),
            "{:?}",
            String::from_utf8_lossy(&search.stderr)
        );
        let hits: Vec<_> = search
            .stdout
            .split(|byte| *byte == b'\n')
            .filter_map(Hit::parse_bytes)
            .map(Arc::new)
            .collect();
        assert_eq!(hits.len(), 4);
        let materializer = Materializer::new(engine.clone(), folder.0.clone()).unwrap();
        let (send, receive) = mpsc::channel();
        let _job = DuplicateJob::start(hits, &engine, materializer, false, move |event| {
            let _ = send.send(event);
        })
        .unwrap();
        let deadline = Instant::now() + Duration::from_secs(10);
        let mut prepared = false;
        let result = loop {
            match receive
                .recv_timeout(remaining(deadline, &Cancellation::new()).unwrap())
                .unwrap()
            {
                DuplicateEvent::Progress { .. } => prepared = true,
                DuplicateEvent::Result(result) => break result,
                DuplicateEvent::Error(error) => panic!("{error}"),
            }
        };
        assert!(prepared);
        assert_eq!(result["schemaVersion"], 3);
        assert_eq!(result["scopeCount"], 4);
        assert_eq!(result["state"], "partial");
        assert_eq!(result["issueCount"], 1);
        assert_eq!(result["issues"][0]["reason"], "archiveError");
        assert_eq!(
            result["groups"][0]["memberIDs"].as_array().unwrap().len(),
            3
        );
        assert_eq!(result["groups"][0]["byteVerified"], true);
        let guarded = result["files"]
            .as_object()
            .unwrap()
            .values()
            .filter(|file| file.get("guardGeneration").is_some())
            .count();
        assert_eq!(guarded, 1);
    }

    #[test]
    fn cancellation_reaps_the_running_core_and_suppresses_completion() {
        let folder = Directory::create(&std::env::temp_dir(), "favenio-duplicate-test-").unwrap();
        let script = folder.0.join("slow.py");
        fs::write(&script, r#"
import time
print('{"type":"duplicateProgress","schemaVersion":2,"phase":"hash","done":0,"total":0,"readBytes":0}', flush=True)
time.sleep(30)
"#).unwrap();
        let engine = engine(script);
        let materializer = Materializer::new(engine.clone(), folder.0.clone()).unwrap();
        let (send, receive) = mpsc::channel();
        let job = DuplicateJob::start(Vec::new(), &engine, materializer, false, move |event| {
            let _ = send.send(event);
        })
        .unwrap();
        assert!(matches!(
            receive.recv_timeout(Duration::from_secs(3)),
            Ok(DuplicateEvent::Progress { .. })
        ));
        assert!(job.active_pid().is_some());
        job.cancel();
        assert!(matches!(
            receive.recv_timeout(Duration::from_secs(3)),
            Err(mpsc::RecvTimeoutError::Disconnected)
        ));
        assert_eq!(job.active_pid(), None);
    }
}
