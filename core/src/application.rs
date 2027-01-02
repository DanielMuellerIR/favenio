use crate::{
    configuration::{self, SearchTemplateStore},
    control::{self, ControlSearchInput},
    criteria, dates,
    duplicates::{DuplicateEvent, DuplicateJob},
    engine::{self, Engine, EngineRun},
    export::{self, ExportFormat},
    filter::{self, FilterRequest},
    hit::{compare_hits, project_rows, Hit, HitIdentity, ProjectionRow, ResultGrouping},
    i18n::tr,
    materialize::{MaterializationOutcome, MaterializationRequest, Materializer, Retention},
    preview,
    process::{Cancellation, Event, SearchExit},
    recording::{self, SearchRecording},
    report::SearchReportSnapshot,
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde::Serialize;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    ffi::OsStr,
    io,
    os::unix::ffi::OsStrExt,
    path::PathBuf,
    process::Stdio,
    sync::{mpsc, Arc, OnceLock},
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use uuid::Uuid;

pub struct Application {
    engine: Engine,
    materializer: Materializer,
    metadata: OnceLock<Vec<String>>,
    session: Option<Session>,
    actions: HashMap<String, FileAction>,
    cancelled_actions: Vec<String>,
    page_generation: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Projection {
    pub rows: Vec<ProjectionRow>,
    pub total: usize,
    pub visible: usize,
    pub expanded: usize,
    pub arrival_prefix: bool,
}

struct FileAction {
    request: MaterializationRequest,
    delivered: bool,
}

#[derive(Default)]
struct SortedIndices {
    order: Option<(String, bool)>,
    indices: Vec<usize>,
}

impl SortedIndices {
    fn ordered<'a>(&'a mut self, hits: &[Arc<Hit>], key: &str, ascending: bool) -> &'a [usize] {
        let compare =
            |left: &usize, right: &usize| compare_hits(&hits[*left], &hits[*right], key, ascending);
        if !self
            .order
            .as_ref()
            .is_some_and(|(old, direction)| old == key && *direction == ascending)
            || self.indices.len() > hits.len()
        {
            self.order = Some((key.into(), ascending));
            self.indices = (0..hits.len()).collect();
            if key != "arrival" {
                self.indices.sort_by(compare);
            }
        } else if self.indices.len() < hits.len() {
            let start = self.indices.len();
            if key == "arrival" {
                self.indices.extend(start..hits.len());
            } else {
                let mut tail: Vec<_> = (start..hits.len()).collect();
                tail.sort_by(compare);
                let mut left = self.indices.drain(..).peekable();
                let mut right = tail.into_iter().peekable();
                let mut merged = Vec::with_capacity(hits.len());
                while let (Some(a), Some(b)) = (left.peek(), right.peek()) {
                    merged.extend(if compare(a, b).is_gt() {
                        right.next()
                    } else {
                        left.next()
                    });
                }
                merged.extend(left);
                merged.extend(right);
                self.indices = merged;
            }
        }
        &self.indices
    }
}

struct Worker<T> {
    cancellation: Cancellation,
    completion: mpsc::Receiver<T>,
}

impl<T: Send + 'static> Worker<T> {
    fn start(
        name: &str,
        run: impl FnOnce(&Cancellation) -> T + Send + 'static,
    ) -> io::Result<Self> {
        let cancellation = Cancellation::new();
        let child = cancellation.clone();
        let (send, completion) = mpsc::sync_channel(1);
        thread::Builder::new().name(name.into()).spawn(move || {
            let result = run(&child);
            let _ = send.send(result);
        })?;
        Ok(Self {
            cancellation,
            completion,
        })
    }
}

impl<T> Drop for Worker<T> {
    fn drop(&mut self) {
        self.cancellation.cancel();
    }
}

struct DuplicateAction {
    _job: DuplicateJob,
    events: mpsc::Receiver<DuplicateEvent>,
    indices: Vec<usize>,
}

impl Drop for DuplicateAction {
    fn drop(&mut self) {
        self._job.cancel();
    }
}

struct Session {
    id: String,
    input: ControlSearchInput,
    runner: Option<EngineRun>,
    hits: Vec<Arc<Hit>>,
    identities: HashSet<HitIdentity>,
    delivered_hits: usize,
    progress: Option<String>,
    terminal: Option<Value>,
    quick: bool,
    limited: bool,
    recorded: bool,
    started_at: f64,
    ending: String,
    warnings: i64,
    error: Option<String>,
    report: Option<SearchReportSnapshot>,
    resolution: Option<Value>,
    revision: u64,
    page: Option<(u64, String, bool, u64)>,
    sorted: SortedIndices,
    accepted: Option<HashSet<HitIdentity>>,
    removed: HashSet<HitIdentity>,
    filter_active: bool,
    filter: Option<Worker<Result<HashSet<HitIdentity>, String>>>,
    duplicate: Option<DuplicateAction>,
    preview: Option<Worker<Value>>,
    #[cfg(target_os = "linux")]
    fastra: crate::fastra_action::Jobs,
}

impl Session {
    fn new(input: ControlSearchInput, runner: Option<EngineRun>, quick: bool) -> Self {
        Self {
            id: new_id(),
            input,
            runner,
            hits: Vec::new(),
            identities: HashSet::new(),
            delivered_hits: 0,
            progress: None,
            terminal: None,
            quick,
            limited: false,
            recorded: false,
            started_at: now(),
            ending: "running".into(),
            warnings: 0,
            error: None,
            report: None,
            resolution: None,
            revision: 0,
            page: None,
            sorted: SortedIndices::default(),
            accepted: None,
            removed: HashSet::new(),
            filter_active: false,
            filter: None,
            duplicate: None,
            preview: None,
            #[cfg(target_os = "linux")]
            fastra: crate::fastra_action::Jobs::default(),
        }
    }

    fn finish(&mut self, exit: SearchExit<SearchReportSnapshot>, cancelled: bool) -> Value {
        let state = if self.limited {
            "limitReached"
        } else if cancelled {
            "cancelled"
        } else if exit.is_error() {
            "failed"
        } else {
            "finished"
        };
        let warnings = exit.warnings as i64;
        self.warnings = warnings;
        self.ending = match (state, warnings) {
            ("finished", 0) => "completed",
            ("finished", _) => "warnings",
            ("limitReached", _) => "cancelled",
            _ => state,
        }
        .into();
        self.error = (state == "failed").then(|| exit.failure_text());
        let mut event =
            json!({"kind":"finish","state":state,"count":self.hits.len(),"warnings":warnings});
        if let Some(error) = &self.error {
            event["error"] = json!(error);
        }
        let report = exit
            .report
            .or_else(|| self.report.take())
            .map(|report| report.ending(state, Some(warnings), None, now()));
        if let Some(value) = &report {
            event["report"] = value.export_object(now());
            event["reportText"] = json!(value.display_text());
        }
        if state == "finished" && self.hits.is_empty() {
            event["emptyResultText"] =
                json!(SearchReportSnapshot::empty_result_text(report.as_ref()));
        }
        event
    }

    fn rows(&self, range: std::ops::Range<usize>) -> Vec<Value> {
        let root = self.input.roots.paths.first().map(String::as_str);
        let multiple = self.input.roots.paths.len() > 1;
        range
            .map(|index| {
                let mut value = self.hits[index].projection(root, multiple);
                value["index"] = json!(index);
                value
            })
            .collect()
    }

    fn collect_search(&mut self) {
        let mut finish = None;
        if let Some(runner) = &self.runner {
            let before = self.hits.len();
            while let Some(event) = runner.try_next() {
                match event {
                    Event::Batch(mut packet) => {
                        let batch = packet.batch();
                        for hit in batch.hits.drain(..) {
                            if !self.identities.insert(hit.identity().clone()) {
                                continue;
                            }
                            if self.quick && self.hits.len() >= 20 {
                                self.limited = true;
                                runner.cancellation().cancel();
                                break;
                            }
                            self.hits.push(Arc::new(hit));
                        }
                        if batch.progress.is_some() {
                            self.progress = batch.progress.take();
                        }
                        if batch.report.is_some() {
                            self.report = batch.report.take();
                        }
                        if let Some(data) = batch.date_resolution.take() {
                            self.resolution = engine::date_record(&data);
                        }
                        if self.hits.len() >= before + 512 {
                            break;
                        }
                    }
                    Event::Finish(exit) => {
                        finish = Some((exit, runner.cancellation().is_cancelled()));
                        break;
                    }
                }
            }
            self.revision += u64::from(before != self.hits.len());
        }
        if let Some((exit, cancelled)) = finish {
            self.runner = None;
            self.terminal = Some(self.finish(exit, cancelled));
        }
    }

    fn poll(&mut self) -> Vec<Value> {
        self.collect_search();
        let mut events = Vec::new();
        let end = (self.delivered_hits + 512).min(self.hits.len());
        if end > self.delivered_hits {
            let mut event = json!({"kind":"batch","hits":self.rows(self.delivered_hits..end)});
            if let Some(progress) = &self.progress {
                event["progress"] = json!(progress);
            }
            events.push(event);
            self.delivered_hits = end;
        }
        if self.delivered_hits == self.hits.len() {
            events.extend(self.terminal.take());
        }
        if let Some(result) = self
            .filter
            .as_ref()
            .and_then(|job| job.completion.try_recv().ok())
        {
            self.filter = None;
            match result {
                Ok(accepted) => {
                    if self.accepted.as_ref() != Some(&accepted) {
                        self.accepted = Some(accepted);
                        self.revision += 1;
                    }
                    events.push(json!({"kind":"filtered"}));
                }
                Err(error) => events.push(json!({"kind":"filtered","error":error})),
            }
        }
        if let Some(event) = self
            .preview
            .as_ref()
            .and_then(|job| job.completion.try_recv().ok())
        {
            self.preview = None;
            events.push(event);
        }
        if let Some(job) = &self.duplicate {
            let mut progress = None;
            let mut terminal = None;
            for event in job.events.try_iter() {
                match event {
                    DuplicateEvent::Progress {
                        done,
                        total,
                        read_bytes,
                        ..
                    } => {
                        progress = Some(
                            json!({"kind":"duplicateProgress","done":done,"total":total,"readBytes":read_bytes}),
                        )
                    }
                    DuplicateEvent::Result(result) => {
                        terminal = Some(
                            json!({"kind":"duplicateResult","result":result,"indices":job.indices}),
                        )
                    }
                    DuplicateEvent::Error(error) => {
                        terminal = Some(json!({"kind":"duplicateError","error":error}))
                    }
                }
            }
            events.extend(progress);
            if let Some(event) = terminal {
                self.duplicate = None;
                events.push(event);
            }
        }
        #[cfg(target_os = "linux")]
        self.fastra.poll(&mut events);
        events
    }

    fn visible(&self, index: usize) -> bool {
        let identity = self.hits[index].identity();
        !self.removed.contains(identity)
            && self
                .accepted
                .as_ref()
                .is_none_or(|set| set.contains(identity))
    }

    fn count(&self) -> usize {
        if self.accepted.is_none() && self.removed.is_empty() {
            self.hits.len()
        } else {
            (0..self.hits.len())
                .filter(|index| self.visible(*index))
                .count()
        }
    }

    fn ordered(&mut self, key: &str, ascending: bool) -> Vec<usize> {
        // Der Filterstatus ändert die Sichtbarkeit, die Sortierung hängt
        // ausschließlich an der unveränderten Trefferliste.
        self.sorted
            .ordered(&self.hits, key, ascending)
            .iter()
            .copied()
            .filter(|index| {
                let identity = self.hits[*index].identity();
                !self.removed.contains(identity)
                    && self
                        .accepted
                        .as_ref()
                        .is_none_or(|set| set.contains(identity))
            })
            .collect()
    }

    fn generation(&mut self, key: &str, ascending: bool, counter: &mut u64) -> u64 {
        if let Some((revision, previous, direction, value)) = &self.page {
            if *revision == self.revision && previous == key && *direction == ascending {
                return *value;
            }
        }
        *counter += 1;
        self.page = Some((self.revision, key.to_owned(), ascending, *counter));
        *counter
    }
}

impl Application {
    pub fn new(engine: Engine, temporary_directory: PathBuf) -> io::Result<Self> {
        let materializer = Materializer::new(engine.clone(), temporary_directory)?;
        Ok(Self {
            engine,
            materializer,
            metadata: OnceLock::new(),
            session: None,
            actions: HashMap::new(),
            cancelled_actions: Vec::new(),
            page_generation: 0,
        })
    }

    fn metadata(&self) -> &[String] {
        self.metadata.get_or_init(|| {
            configuration::metadata_field_list(
                self.engine.python.as_os_str(),
                self.engine.script.as_os_str(),
            )
        })
    }

    /// Der Aufrufer startet den Auftrag im Hintergrund. Die GUI braucht
    /// während des Dateisystemzugriffs keine Sperre auf der Suchsitzung.
    pub fn cache_operation(&self, purge: bool) -> impl FnOnce() -> Value + Send + 'static {
        let materializer = self.materializer.clone();
        move || json!(materializer.cache_storage(purge))
    }

    fn cancel_actions(&mut self) {
        for (id, action) in self.actions.drain() {
            if !action.delivered {
                self.cancelled_actions.push(id);
            }
        }
    }

    fn replace(&mut self, session: Session) {
        self.session = Some(session);
        self.cancel_actions();
    }

    fn clear(&mut self) {
        self.session = None;
        self.cancel_actions();
    }

    pub fn call(&mut self, request: &Value) -> Result<Value, String> {
        let operation = text(
            request,
            "operation",
            tr(
                "Auftrag braucht eine Operation.",
                "Request requires an operation.",
            ),
        )?;
        match operation {
            "catalog" => Ok(configuration::catalog(self.metadata())),
            "arguments" | "start" => self.search(request, operation == "start"),
            "capabilities" => Ok(json!({"capabilities":control::linux_capabilities()})),
            "cancel" => {
                if let Some(runner) = self.session.as_ref().and_then(|live| live.runner.as_ref()) {
                    runner.cancellation().cancel();
                }
                Ok(json!({}))
            }
            "poll" => Ok(self.poll(request)),
            "parse" => Ok(json!({"hit":hit(request, "line")?.projection(None, false)})),
            "identity" => {
                let identity =
                    control::parse_identity(&request["identity"]).map_err(|error| error.message)?;
                Ok(json!({"id":identity.id(),"identity":identity.object()}))
            }
            "criteria" => {
                let value =
                    criteria::normalize(&request["root"], self.metadata()).ok_or_else(|| {
                        tr(
                            "Kriterienbaum ist ungültig oder überschreitet seine Grenzen.",
                            "Criteria tree is invalid or exceeds its limits.",
                        )
                    })?;
                Ok(json!({"criteria":value}))
            }
            "templates" => SearchTemplateStore::default().request(request),
            "configurationValidate" => {
                let input = ControlSearchInput::decode(&request["configuration"], self.metadata())
                    .map_err(|error| error.message)?;
                Ok(json!({"configuration":input.object()}))
            }
            "controlValidate" => {
                let raw = text(
                    request,
                    "requestRaw",
                    tr(
                        "Steuerungsauftrag fehlt oder enthält doppelte Felder.",
                        "Control request is missing or contains duplicate fields.",
                    ),
                )?;
                let value =
                    control::validate_request(raw.as_bytes()).map_err(|error| error.message)?;
                Ok(json!({"request":value}))
            }
            "resultState" | "page" | "exportCurrent" => self.results(request, operation),
            "projection" => {
                let collapsed = request["collapsed"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|item| item.as_str().map(str::to_owned))
                    .collect();
                let projection = self.project(
                    request["runID"].as_str().unwrap_or_default(),
                    request["sort"].as_str().unwrap_or("arrival"),
                    request["ascending"].as_bool().unwrap_or(true),
                    request["mode"].as_str().unwrap_or("none"),
                    &collapsed,
                    request["collapseAll"] == true,
                )?;
                serde_json::to_value(projection).map_err(|error| error.to_string())
            }
            "export" => {
                let rows = request["hits"]
                    .as_array()
                    .ok_or_else(|| tr("Ungültiger Export.", "Invalid export."))?;
                let hits: Vec<_> = rows
                    .iter()
                    .map(|row| row.as_str().and_then(Hit::parse))
                    .collect::<Option<_>>()
                    .ok_or_else(|| {
                        tr(
                            "Export enthält einen ungültigen Treffer.",
                            "Export contains an invalid hit.",
                        )
                    })?;
                export_data(&hits.iter().collect::<Vec<_>>(), request)
            }
            "handoff" | "captureRecording" | "openRecording" => self.recording(request, operation),
            "previewStatus" => {
                let hit = hit(request, "raw")?;
                Ok(json!({"preview":preview::status(&hit, false)?}))
            }
            "materialize" => {
                let hit = hit(request, "raw")?;
                let id = new_id();
                let retention = if request["ephemeral"] == true {
                    Retention::Lease
                } else if request["cache"] == true {
                    Retention::Cache
                } else {
                    Retention::External
                };
                let request =
                    self.materializer
                        .request_with(&hit, false, retention, &self.engine, &[]);
                self.actions.insert(
                    id.clone(),
                    FileAction {
                        request,
                        delivered: false,
                    },
                );
                Ok(json!({"actionID":id}))
            }
            "release" => {
                if let Some(id) = request["actionID"].as_str() {
                    self.actions.remove(id);
                    self.cancelled_actions.retain(|pending| pending != id);
                }
                Ok(json!({}))
            }
            "clear" | "cleanup" => {
                self.clear();
                if operation == "cleanup" {
                    self.cancelled_actions.clear();
                    self.materializer.cleanup();
                }
                Ok(json!({}))
            }
            "loadPreview" | "cancelPreview" | "filter" | "resetFilter" | "remove"
            | "duplicates" => self.followup(request, operation),
            #[cfg(target_os = "linux")]
            "fastra" | "fastraStatus" | "cancelFastra" => {
                let session = self
                    .session
                    .as_mut()
                    .ok_or_else(|| tr("Kein Suchlauf vorhanden.", "No search run available."))?;
                let handoff = if operation == "fastra" {
                    let hit = number(&request["index"])
                        .and_then(|index| session.hits.get(index))
                        .cloned()
                        .ok_or_else(|| {
                            tr(
                                "Treffer ist nicht mehr aktuell.",
                                "Hit is no longer current.",
                            )
                        })?;
                    session.fastra.start(
                        hit,
                        session.input.clone(),
                        session.id.clone(),
                        self.engine.clone(),
                        self.materializer.clone(),
                    )?
                } else {
                    session
                        .fastra
                        .status(&request["jobID"], operation == "cancelFastra")?
                };
                Ok(json!({"handoff":handoff}))
            }
            _ => Err(tr("Unbekannte Operation.", "Unknown operation.").into()),
        }
    }

    fn search(&mut self, request: &Value, start: bool) -> Result<Value, String> {
        let prepared =
            configuration::prepare_search(request, self.engine.script.as_os_str(), start)?;
        if !start {
            let args: Vec<_> = prepared
                .arguments
                .iter()
                .map(|value| value.to_string_lossy())
                .collect();
            return Ok(json!({"arguments":args}));
        }
        let mut command = self.engine.command();
        command.args(prepared.arguments).stdin(Stdio::null());
        let run = engine::start(command, Cancellation::new()).map_err(|error| error.to_string())?;
        let input = ControlSearchInput {
            pattern: prepared.pattern,
            roots: prepared.roots,
            options: prepared.configuration,
        };
        let session = Session::new(input, Some(run), prepared.quick);
        let result = json!({"runID":session.id});
        self.replace(session);
        Ok(result)
    }

    fn poll(&mut self, request: &Value) -> Value {
        let mut events = self
            .session
            .as_mut()
            .filter(|session| request["runID"] == session.id)
            .map_or_else(Vec::new, Session::poll);
        for id in self.cancelled_actions.drain(..) {
            events.push(json!({"kind":"materialized","actionID":id,"cancelled":true}));
        }
        for (id, action) in &mut self.actions {
            if action.delivered {
                continue;
            }
            if let Some(outcome) = action.request.wait_timeout(Duration::ZERO) {
                let mut event = json!({"kind":"materialized","actionID":id});
                match outcome {
                    MaterializationOutcome::Ready(file) => {
                        if let Some(path) = file.leaf.as_ref().and_then(|_| file.path.to_str()) {
                            event["path"] = json!(path);
                        } else {
                            event["pathBytes"] =
                                json!(STANDARD.encode(file.path.as_os_str().as_bytes()));
                        }
                    }
                    MaterializationOutcome::Failed(error) => event["error"] = json!(error),
                    MaterializationOutcome::Cancelled => event["cancelled"] = json!(true),
                }
                action.delivered = true;
                events.push(event);
            }
        }
        json!({"events":events})
    }

    fn results(&mut self, request: &Value, operation: &str) -> Result<Value, String> {
        let session = self
            .session
            .as_mut()
            .filter(|session| request["runID"] == session.id)
            .ok_or_else(|| {
                tr(
                    "Suchlauf ist nicht mehr aktuell.",
                    "Search run is no longer current.",
                )
            })?;
        session.collect_search();
        let key = request["sort"].as_str().unwrap_or("arrival");
        let ascending = request["ascending"].as_bool().unwrap_or(true);
        if operation == "resultState" {
            let generation = session.generation(key, ascending, &mut self.page_generation);
            return Ok(json!({"generation":generation,"count":session.count()}));
        }
        let indices = session.ordered(key, ascending);
        match operation {
            "page" => {
                let generation = session.generation(key, ascending, &mut self.page_generation);
                if request
                    .get("generation")
                    .is_some_and(|value| value.as_u64() != Some(generation))
                {
                    return Err("stale".into());
                }
                let bad_page = || tr("Ungültige Ergebnisseite.", "Invalid result page.");
                let offset = number(&request["offset"])
                    .filter(|item| *item <= indices.len())
                    .ok_or_else(bad_page)?;
                let limit = number(&request["limit"])
                    .filter(|item| (1..=128).contains(item))
                    .ok_or_else(bad_page)?;
                let mut hits = Vec::new();
                let mut bytes = 0;
                for &index in indices.iter().skip(offset).take(limit) {
                    let line = session.hits[index].jsonl();
                    if bytes + line.len() > 500_000 {
                        break;
                    }
                    bytes += line.len();
                    hits.push(
                        serde_json::from_str::<Value>(&line)
                            .map_err(|_| tr("Ungültiger Treffer.", "Invalid hit."))?,
                    );
                }
                if hits.is_empty() && offset != indices.len() {
                    return Err(tr(
                        "Ein Treffer überschreitet die Antwortgrenze.",
                        "A hit exceeds the response limit.",
                    )
                    .into());
                }
                let next = offset + hits.len();
                Ok(
                    json!({"hits":hits,"count":indices.len(),"nextOffset":next,"hasMore":next < indices.len(),"generation":generation}),
                )
            }
            _ => {
                let indices = if let Some(value) = request.get("indices") {
                    indices_from(value, session.hits.len())?
                } else {
                    indices
                };
                let hits: Vec<_> = indices
                    .iter()
                    .map(|index| session.hits[*index].as_ref())
                    .collect();
                export_data(&hits, request)
            }
        }
    }

    pub fn project(
        &mut self,
        run_id: &str,
        key: &str,
        ascending: bool,
        mode: &str,
        collapsed: &HashSet<String>,
        collapse_all: bool,
    ) -> Result<Projection, String> {
        let missing = || {
            tr(
                "Suchlauf oder Gruppierung fehlt.",
                "Search run or grouping is missing.",
            )
        };
        let mode = ResultGrouping::from_name(mode).ok_or_else(missing)?;
        let session = self
            .session
            .as_mut()
            .filter(|session| session.id == run_id)
            .ok_or_else(missing)?;
        session.collect_search();
        let indices = session.ordered(key, ascending);
        let root = session.input.roots.paths.first().map_or("", String::as_str);
        let (rows, expanded) =
            project_rows(&session.hits, &indices, mode, collapsed, collapse_all, root);
        Ok(Projection {
            rows,
            total: session.hits.len(),
            visible: indices.len(),
            expanded,
            arrival_prefix: !session.filter_active
                && session.removed.is_empty()
                && mode == ResultGrouping::None
                && key == "arrival",
        })
    }

    fn recording(&mut self, request: &Value, operation: &str) -> Result<Value, String> {
        if operation == "openRecording" {
            let missing_recording = tr("Aufzeichnung fehlt.", "Recording is missing.");
            let data = text(request, "data", missing_recording)?;
            let raw = STANDARD.decode(data).map_err(|_| missing_recording)?;
            let record =
                SearchRecording::decode(&raw, self.metadata()).map_err(|error| error.message)?;
            let selection = record.selection_indices();
            let mut session = Session::new(record.input, None, false);
            session.hits = record.hits.into_iter().map(Arc::new).collect();
            session.identities = session
                .hits
                .iter()
                .map(|hit| hit.identity().clone())
                .collect();
            session.delivered_hits = session.hits.len();
            session.recorded = true;
            session.ending = record.state;
            session.warnings = record.warning_count;
            session.resolution = record.date_resolution;
            session.error = record.error;
            let result = json!({"runID":session.id,"hits":session.rows(0..session.hits.len()),
                "configuration":session.input.transport_configuration(),"selection":selection,"state":session.ending,
                "warningCount":session.warnings,"error":session.error.as_deref().unwrap_or("")});
            self.replace(session);
            return Ok(result);
        }
        let session = self
            .session
            .as_ref()
            .ok_or_else(|| tr("Kein Suchlauf vorhanden.", "No search run available."))?;
        if operation == "handoff" {
            let value = session
                .input
                .handoff_configuration(session.resolution.as_ref())
                .map_err(|error| error.message)?;
            return Ok(json!({"configuration":value}));
        }
        if session.ending == "running"
            || session.recorded
            || session.hits.len() > recording::MAXIMUM_HITS
        {
            return Err(tr(
                "Nur beendete Suchen mit höchstens 128 Treffern aufzeichnen.",
                "Only completed searches with at most 128 hits can be recorded.",
            )
            .into());
        }
        let selection: HashSet<_> = request["indices"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(number)
            .collect();
        let recording = SearchRecording {
            input: session.input.clone(),
            run_id: session.id.clone(),
            started_at: session.started_at,
            captured_at: now(),
            state: session.ending.clone(),
            warning_count: session.warnings,
            error: session.error.clone(),
            hits: session
                .hits
                .iter()
                .map(|hit| (*hit.as_ref()).clone())
                .collect(),
            selection: session
                .hits
                .iter()
                .enumerate()
                .filter(|(index, _)| selection.contains(index))
                .map(|(_, hit)| hit.identity().clone())
                .collect(),
            date_resolution: session.resolution.clone(),
        };
        let data = recording.encode().map_err(|error| error.message)?;
        Ok(json!({"data":STANDARD.encode(data)}))
    }

    fn followup(&mut self, request: &Value, operation: &str) -> Result<Value, String> {
        let session = self
            .session
            .as_mut()
            .ok_or_else(|| tr("Kein Suchlauf vorhanden.", "No search run available."))?;
        match operation {
            "loadPreview" => {
                let hit = hit(request, "raw")?;
                let bad_reload = || tr("Ungültiger Nachladeauftrag.", "Invalid reload request.");
                let query = number(&request["queryIndex"]).ok_or_else(bad_reload)?;
                let occurrence = number(&request["occurrence"])
                    .filter(|item| *item <= 1_000_000)
                    .ok_or_else(bad_reload)?;
                let context = request["context"] == true;
                let id = new_id();
                let load_id = id.clone();
                let engine = self.engine.clone();
                let materializer = self.materializer.clone();
                session.preview = Some(Worker::start("favenio-preview", move |stop| {
                    let mut event = json!({"kind":"preview","loadID":load_id,"identity":hit.identity().id()});
                    match preview::load(&engine, &materializer, &hit, preview::PreviewQuery {
                        index: query, occurrence, context,
                    }, false, stop) {
                        Ok(preview) => event["preview"] = preview,
                        Err(error) => event["error"] = json!(error),
                    }
                    event
                }).map_err(|error| error.to_string())?);
                return Ok(json!({"loadID":id}));
            }
            "cancelPreview" => session.preview = None,
            "filter" => {
                let query = text(
                    request,
                    "criteria",
                    tr(
                        "Suchlauf oder Filter fehlt.",
                        "Search run or filter is missing.",
                    ),
                )?
                .to_owned();
                let root = request["root"].as_str().map(str::to_owned);
                let source = session.hits.clone();
                let engine = self.engine.clone();
                session.filter = Some(
                    Worker::start("favenio-filter", move |stop| {
                        filter::run_filter(
                            &engine,
                            source.iter().map(Arc::as_ref),
                            FilterRequest {
                                criteria: &query,
                                root: root.as_deref().map(OsStr::new),
                                date_reference_time: None,
                                frozen_date_resolution: None,
                            },
                            stop,
                            |_| {},
                        )
                    })
                    .map_err(|error| error.to_string())?,
                );
                session.filter_active = true;
            }
            "resetFilter" => {
                session.filter = None;
                session.filter_active = false;
                if session.accepted.take().is_some() {
                    session.revision += 1;
                }
            }
            "remove" => {
                let indices = indices_from(&request["indices"], session.hits.len())?;
                let before = session.removed.len();
                session.removed.extend(
                    indices
                        .into_iter()
                        .map(|index| session.hits[index].identity().clone()),
                );
                session.revision += u64::from(before != session.removed.len());
            }
            _ => {
                let indices = indices_from(&request["indices"], session.hits.len())?;
                let hits = indices
                    .iter()
                    .map(|index| Arc::clone(&session.hits[*index]))
                    .collect();
                let (send, events) = mpsc::channel();
                let job = DuplicateJob::start(
                    hits,
                    &self.engine,
                    self.materializer.clone(),
                    false,
                    move |event| {
                        let _ = send.send(event);
                    },
                )?;
                session.duplicate = Some(DuplicateAction {
                    _job: job,
                    events,
                    indices,
                });
            }
        }
        Ok(json!({}))
    }
}

impl Drop for Application {
    fn drop(&mut self) {
        self.clear();
        self.materializer.cleanup();
    }
}

fn number(value: &Value) -> Option<usize> {
    usize::try_from(dates::integer(value)?).ok()
}

fn text<'a>(request: &'a Value, key: &str, error: &str) -> Result<&'a str, String> {
    request[key].as_str().ok_or_else(|| error.into())
}

fn hit(request: &Value, key: &str) -> Result<Hit, String> {
    let invalid = tr("Ungültiger Treffer.", "Invalid hit.");
    text(request, key, invalid).and_then(|line| Hit::parse(line).ok_or_else(|| invalid.into()))
}

fn indices_from(value: &Value, length: usize) -> Result<Vec<usize>, String> {
    value
        .as_array()
        .ok_or_else(|| tr("Trefferauswahl fehlt.", "Hit selection is missing."))?
        .iter()
        .map(|value| {
            number(value)
                .filter(|index| *index < length)
                .ok_or_else(|| tr("Überholte Trefferauswahl.", "Stale hit selection.").into())
        })
        .collect()
}

fn export_data(hits: &[&Hit], request: &Value) -> Result<Value, String> {
    let format = request["format"]
        .as_str()
        .and_then(ExportFormat::named)
        .ok_or_else(|| tr("Exportformat fehlt.", "Export format is missing."))?;
    let mut data = Vec::new();
    export::write(&mut data, hits, format).map_err(|error| error.to_string())?;
    Ok(json!({"data":STANDARD.encode(data)}))
}

pub(crate) fn new_id() -> String {
    Uuid::new_v4().hyphenated().to_string().to_uppercase()
}

pub(crate) fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn test_engine() -> Engine {
        let script = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .unwrap()
            .join("favenio.py");
        Engine {
            python: PathBuf::from("/usr/bin/python3"),
            script,
        }
    }

    fn finish_search(app: &mut Application, run_id: &str) -> Vec<Value> {
        let mut hits = Vec::new();
        let deadline = std::time::Instant::now() + Duration::from_secs(10);
        while std::time::Instant::now() < deadline {
            let poll = app
                .call(&json!({"operation":"poll","runID":run_id}))
                .unwrap();
            for event in poll["events"].as_array().unwrap() {
                match event["kind"].as_str() {
                    Some("batch") => {
                        hits.extend(event["hits"].as_array().unwrap().iter().cloned());
                    }
                    Some("finish") => return hits,
                    _ => {}
                }
            }
            thread::sleep(Duration::from_millis(10));
        }
        panic!("search did not finish in time");
    }

    #[test]
    fn clear_and_replace_emit_single_cancelled_event_for_undelivered_actions() {
        let root = std::env::temp_dir().join(format!("favenio-app-test-{}", new_id()));
        fs::create_dir_all(&root).unwrap();
        fs::write(root.join("needle.txt"), "needle\n").unwrap();
        let mut app = Application::new(test_engine(), root.clone()).unwrap();

        let started = app
            .call(&json!({
                "operation": "start",
                "pattern": "needle",
                "roots": [root.to_str().unwrap()],
                "options": []
            }))
            .unwrap();
        let run_id = started["runID"].as_str().unwrap().to_owned();
        let hits = finish_search(&mut app, &run_id);
        assert_eq!(hits.len(), 1);
        let raw = hits[0]["raw"].as_str().unwrap().to_owned();

        let first = app
            .call(&json!({"operation": "materialize", "raw": raw}))
            .unwrap()["actionID"]
            .as_str()
            .unwrap()
            .to_owned();
        app.call(&json!({"operation": "clear"})).unwrap();
        let after_clear = app
            .call(&json!({"operation": "poll", "runID": run_id}))
            .unwrap();
        assert_eq!(
            after_clear["events"],
            json!([{"kind": "materialized", "actionID": first, "cancelled": true}])
        );
        assert_eq!(
            app.call(&json!({"operation": "poll", "runID": run_id}))
                .unwrap()["events"],
            json!([])
        );

        let second = app
            .call(&json!({"operation": "materialize", "raw": raw}))
            .unwrap()["actionID"]
            .as_str()
            .unwrap()
            .to_owned();
        let replaced = app
            .call(&json!({
                "operation": "start",
                "pattern": "needle",
                "roots": [root.to_str().unwrap()],
                "options": []
            }))
            .unwrap();
        let next_run_id = replaced["runID"].as_str().unwrap().to_owned();
        let after_replace = app
            .call(&json!({"operation": "poll", "runID": ""}))
            .unwrap();
        assert_eq!(
            after_replace["events"],
            json!([{"kind": "materialized", "actionID": second, "cancelled": true}])
        );
        assert_eq!(
            app.call(&json!({"operation": "poll", "runID": ""}))
                .unwrap()["events"],
            json!([])
        );
        let _ = finish_search(&mut app, &next_run_id);
        let _ = fs::remove_dir_all(&root);
    }
}
