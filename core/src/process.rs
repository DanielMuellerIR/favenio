use crate::i18n::{is_german, tr};
use std::{
    io::{self, Read},
    os::{fd::AsRawFd, unix::process::ExitStatusExt},
    process::{Child, Command, ExitStatus, Stdio},
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicUsize, Ordering},
        mpsc::{self, Receiver, SyncSender, TrySendError},
        Arc, Mutex, Weak,
    },
    thread,
    time::{Duration, Instant},
};

pub const BATCH_HIT_LIMIT: usize = 256;
pub const RECORD_BYTE_LIMIT: usize = 1024 * 1024;
pub const BATCH_BYTE_LIMIT: usize = RECORD_BYTE_LIMIT;
const OUTSTANDING_LIMIT: usize = 2;
const POLL_INTERVAL: Duration = Duration::from_millis(25);
const DELIVERY_INTERVAL: Duration = Duration::from_millis(50);
const KILL_DELAY: Duration = Duration::from_millis(500);
const DIAGNOSTIC_LINE_LIMIT: usize = 64 * 1024;

fn record_limit_error() -> &'static str {
    tr(
        "Suchausgabe: JSONL-Zeile überschreitet 1 MiB.",
        "Search output: JSONL line exceeds 1 MiB.",
    )
}

pub enum Record<H, R> {
    Hit(H),
    Progress(String),
    Report(R),
    DateResolution(Vec<u8>),
    Ignore,
}

#[derive(Debug)]
pub struct SearchExit<R> {
    pub status: i32,
    pub signalled: bool,
    pub error: Option<String>,
    pub warnings: usize,
    pub report: Option<R>,
}

impl<R> SearchExit<R> {
    pub fn is_error(&self) -> bool {
        self.signalled || !matches!(self.status, 0 | 1)
    }

    pub fn failure_text(&self) -> String {
        if let Some(error) = self.error.as_ref().filter(|error| !error.is_empty()) {
            return if is_german() {
                format!("Suche fehlgeschlagen: {error}")
            } else {
                format!("Search failed: {error}")
            };
        }
        if self.signalled {
            if is_german() {
                format!("Suche abgebrochen (Signal {}).", self.status)
            } else {
                format!("Search aborted (signal {}).", self.status)
            }
        } else if is_german() {
            format!("Suche fehlgeschlagen (Status {}).", self.status)
        } else {
            format!("Search failed (status {}).", self.status)
        }
    }
}

pub struct Batch<H, R> {
    pub hits: Vec<H>,
    pub progress: Option<String>,
    pub report: Option<R>,
    pub date_resolution: Option<Vec<u8>>,
    bytes: usize,
}

impl<H, R> Default for Batch<H, R> {
    fn default() -> Self {
        Self {
            hits: Vec::new(),
            progress: None,
            report: None,
            date_resolution: None,
            bytes: 0,
        }
    }
}

pub struct Packet<H, R> {
    batch: Batch<H, R>,
    outstanding: Arc<RunState>,
}

impl<H, R> Packet<H, R> {
    pub fn batch(&mut self) -> &mut Batch<H, R> {
        &mut self.batch
    }
}

impl<H, R> Drop for Packet<H, R> {
    fn drop(&mut self) {
        self.outstanding.outstanding.fetch_sub(1, Ordering::AcqRel);
    }
}

pub enum Event<H, R> {
    Batch(Packet<H, R>),
    Finish(SearchExit<R>),
}

#[derive(Default)]
struct RunState {
    cancelled: AtomicBool,
    forced: AtomicBool,
    completed: AtomicBool,
    pid: AtomicU32,
    outstanding: AtomicUsize,
    peak_packets: AtomicUsize,
    peak_bytes: AtomicUsize,
}

static ACTIVE_SEARCHES: Mutex<Vec<Weak<RunState>>> = Mutex::new(Vec::new());

pub fn shutdown_searches() {
    let mut active = ACTIVE_SEARCHES
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    let cancellations: Vec<_> = active
        .iter()
        .filter_map(Weak::upgrade)
        .filter(|run| !run.completed.load(Ordering::Acquire))
        .map(Cancellation)
        .collect();
    for run in &cancellations {
        run.cancel();
    }
    let grace = Instant::now() + Duration::from_millis(100);
    let deadline = grace + Duration::from_millis(650);
    let mut forced = false;
    while cancellations
        .iter()
        .any(|run| !run.0.completed.load(Ordering::Acquire))
    {
        let now = Instant::now();
        if now >= deadline {
            break;
        }
        if now >= grace && !forced {
            for run in &cancellations {
                run.force_cancel();
            }
            forced = true;
        }
        thread::sleep(Duration::from_millis(5));
    }
    active.retain(|weak| {
        weak.upgrade()
            .is_some_and(|run| !run.completed.load(Ordering::Acquire))
    });
}

#[derive(Clone)]
pub struct Cancellation(Arc<RunState>);

impl Cancellation {
    pub fn new() -> Self {
        Self(Arc::new(RunState::default()))
    }

    pub fn cancel(&self) {
        self.0.cancelled.store(true, Ordering::Release);
    }

    pub fn force_cancel(&self) {
        self.0.forced.store(true, Ordering::Release);
        self.cancel();
    }

    pub fn is_forced(&self) -> bool {
        self.0.forced.load(Ordering::Acquire)
    }

    pub fn is_cancelled(&self) -> bool {
        self.0.cancelled.load(Ordering::Acquire)
    }

    pub fn is_complete(&self) -> bool {
        self.0.completed.load(Ordering::Acquire)
    }

    pub fn pid(&self) -> Option<u32> {
        match self.0.pid.load(Ordering::Acquire) {
            0 => None,
            pid => Some(pid),
        }
    }

    pub fn peaks(&self) -> (usize, usize) {
        (
            self.0.peak_packets.load(Ordering::Acquire),
            self.0.peak_bytes.load(Ordering::Acquire),
        )
    }
}

impl Default for Cancellation {
    fn default() -> Self {
        Self::new()
    }
}

pub struct SearchRun<H, R> {
    cancellation: Cancellation,
    events: Receiver<Event<H, R>>,
}

impl<H, R> SearchRun<H, R> {
    pub fn cancellation(&self) -> &Cancellation {
        &self.cancellation
    }

    pub fn next(&self) -> Option<Event<H, R>> {
        loop {
            let event = self.events.recv().ok()?;
            if !self.cancellation.is_cancelled() || matches!(event, Event::Finish(_)) {
                return Some(event);
            }
        }
    }

    pub fn try_next(&self) -> Option<Event<H, R>> {
        loop {
            let event = self.events.try_recv().ok()?;
            if !self.cancellation.is_cancelled() || matches!(event, Event::Finish(_)) {
                return Some(event);
            }
        }
    }
}

impl<H, R> Drop for SearchRun<H, R> {
    fn drop(&mut self) {
        if !self.cancellation.0.completed.load(Ordering::Acquire) {
            self.cancellation.cancel();
        }
    }
}

pub fn start<H, R, F>(
    mut command: Command,
    cancellation: Cancellation,
    parse: F,
) -> io::Result<SearchRun<H, R>>
where
    H: Send + 'static,
    R: Clone + Send + 'static,
    F: FnMut(&[u8]) -> Result<Record<H, R>, String> + Send + 'static,
{
    command.stdout(Stdio::piped()).stderr(Stdio::piped());
    crate::i18n::apply_language_env(&mut command);
    // Zwei Nutzpakete plus der Abschluss passen in den Kanal. Die
    // Paketfreigabe zählt auch einen gerade lesenden Empfänger mit.
    let (sender, events) = mpsc::sync_channel(OUTSTANDING_LIMIT + 1);
    let worker = cancellation.clone();
    {
        let mut active = ACTIVE_SEARCHES
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        active.retain(|weak| {
            weak.upgrade()
                .is_some_and(|run| !run.completed.load(Ordering::Acquire))
        });
        active.push(Arc::downgrade(&worker.0));
    }
    thread::Builder::new()
        .name("favenio-search".into())
        .spawn(move || {
            let exit = Reader::new(&worker, &sender, parse).run(&mut command);
            worker.0.completed.store(true, Ordering::Release);
            let _ = sender.try_send(Event::Finish(exit));
        })?;
    Ok(SearchRun {
        cancellation,
        events,
    })
}

struct Reader<'a, H, R, F> {
    cancellation: &'a Cancellation,
    sender: &'a SyncSender<Event<H, R>>,
    parse: F,
    batch: Batch<H, R>,
    last_delivery: Instant,
    last_report: Option<R>,
}

impl<'a, H, R, F> Reader<'a, H, R, F>
where
    R: Clone,
    F: FnMut(&[u8]) -> Result<Record<H, R>, String>,
{
    fn new(cancellation: &'a Cancellation, sender: &'a SyncSender<Event<H, R>>, parse: F) -> Self {
        Self {
            cancellation,
            sender,
            parse,
            batch: Batch::default(),
            last_delivery: Instant::now(),
            last_report: None,
        }
    }

    fn run(mut self, command: &mut Command) -> SearchExit<R> {
        if self.cancellation.is_cancelled() {
            return self.exit(libc::SIGTERM, true, None, Diagnostics::default());
        }
        let mut child = match command.spawn() {
            Ok(child) => child,
            Err(error) => {
                return self.exit(2, false, Some(error.to_string()), Diagnostics::default())
            }
        };
        self.cancellation.0.pid.store(child.id(), Ordering::Release);
        let mut stdout = child.stdout.take();
        let mut stderr = child.stderr.take();
        let mut output_lines = Lines::new(RECORD_BYTE_LIMIT);
        let mut diagnostic_lines = Lines::new(DIAGNOSTIC_LINE_LIMIT);
        let mut diagnostics = Diagnostics::default();
        let mut output_error = None;
        let mut status = None;
        let mut stopped_at = None;
        let mut chunk = [0; 64 * 1024];

        while status.is_none() || stdout.is_some() || stderr.is_some() {
            if self.cancellation.is_cancelled() || output_error.is_some() {
                if status.is_some() {
                    break;
                }
                stop_child(&mut child, &mut stopped_at, self.cancellation.is_forced());
                stdout = None;
            }
            if status.is_none() {
                match child.try_wait() {
                    Ok(current) => status = current,
                    Err(error) => {
                        output_error.get_or_insert_with(|| error.to_string());
                        let _ = child.kill();
                        status = child.wait().ok();
                        break;
                    }
                }
                if status.is_some() {
                    self.cancellation.0.pid.store(0, Ordering::Release);
                }
            }
            if status.is_some() && stdout.is_none() && stderr.is_none() {
                break;
            }
            let mut descriptors = [descriptor(stdout.as_ref()), descriptor(stderr.as_ref())];
            let ready = poll(&mut descriptors);
            if let Err(error) = ready {
                if error.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                output_error.get_or_insert_with(|| {
                    tr(
                        "Suchausgabe konnte nicht gelesen werden.",
                        "Search output could not be read.",
                    )
                    .into()
                });
                stderr = None;
                continue;
            }
            if descriptors[0].revents != 0 {
                let read = stdout.as_mut().expect("stdout in poll").read(&mut chunk);
                let result = match read {
                    Ok(0) => {
                        stdout = None;
                        output_lines.finish(|line| self.consume(line))
                    }
                    Ok(count) => output_lines.feed(&chunk[..count], |line| self.consume(line)),
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => Ok(()),
                    Err(_) => Err(tr(
                        "Suchausgabe konnte nicht gelesen werden.",
                        "Search output could not be read.",
                    )
                    .into()),
                };
                if let Err(error) = result {
                    output_error = Some(error);
                }
            }
            if descriptors[1].revents != 0 {
                let read = stderr.as_mut().expect("stderr in poll").read(&mut chunk);
                match read {
                    Ok(0) => stderr = None,
                    Ok(count) => {
                        let _ = diagnostic_lines.feed(&chunk[..count], |line| {
                            diagnostics.consume(line);
                            Ok(())
                        });
                    }
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                    Err(_) => stderr = None,
                }
            }
            if output_error.is_none() && self.last_delivery.elapsed() >= DELIVERY_INTERVAL {
                self.deliver();
            }
        }
        let _ = diagnostic_lines.finish(|line| {
            diagnostics.consume(line);
            Ok(())
        });
        self.cancellation.0.pid.store(0, Ordering::Release);
        if output_error.is_none() {
            self.deliver();
        }
        let status = status.as_ref();
        let (code, signalled) = match (output_error.is_some(), status) {
            (true, _) | (false, None) => (2, false),
            (false, Some(status)) => exit_code(status),
        };
        self.exit(code, signalled, output_error, diagnostics)
    }

    fn consume(&mut self, line: &[u8]) -> Result<(), String> {
        if line.is_empty() || self.cancellation.is_cancelled() {
            return Ok(());
        }
        if self.batch.bytes + line.len() > BATCH_BYTE_LIMIT {
            self.deliver();
        }
        match (self.parse)(line)? {
            Record::Hit(hit) => self.batch.hits.push(hit),
            Record::Progress(progress) => self.batch.progress = Some(progress),
            Record::Report(report) => {
                self.last_report = Some(report.clone());
                self.batch.report = Some(report);
            }
            Record::DateResolution(resolution) => self.batch.date_resolution = Some(resolution),
            Record::Ignore => return Ok(()),
        }
        self.batch.bytes += line.len();
        if self.batch.hits.len() >= BATCH_HIT_LIMIT || self.batch.bytes >= BATCH_BYTE_LIMIT {
            self.deliver();
        }
        Ok(())
    }

    fn deliver(&mut self) {
        let state = &self.cancellation.0;
        if self.batch.bytes == 0 {
            return;
        }
        while !self.cancellation.is_cancelled() {
            if state.outstanding.load(Ordering::Acquire) >= OUTSTANDING_LIMIT {
                thread::sleep(Duration::from_millis(5));
                continue;
            }
            let count = state.outstanding.fetch_add(1, Ordering::AcqRel) + 1;
            state.peak_packets.fetch_max(count, Ordering::AcqRel);
            state
                .peak_bytes
                .fetch_max(self.batch.bytes, Ordering::AcqRel);
            let packet = Packet {
                batch: std::mem::take(&mut self.batch),
                outstanding: Arc::clone(state),
            };
            if let Err(TrySendError::Disconnected(_) | TrySendError::Full(_)) =
                self.sender.try_send(Event::Batch(packet))
            {
                self.cancellation.cancel();
            }
            self.last_delivery = Instant::now();
            break;
        }
    }

    fn exit(
        self,
        status: i32,
        signalled: bool,
        output_error: Option<String>,
        diagnostics: Diagnostics,
    ) -> SearchExit<R> {
        SearchExit {
            status,
            signalled,
            error: output_error
                .or(diagnostics.first_error)
                .or(diagnostics.first_foreign),
            warnings: diagnostics.warnings,
            report: self.last_report,
        }
    }
}

fn stop_child(child: &mut Child, stopped_at: &mut Option<Instant>, forced: bool) {
    if forced {
        let _ = child.kill();
        return;
    }
    match stopped_at {
        Some(start) if start.elapsed() >= KILL_DELAY => {
            let _ = child.kill();
        }
        None => {
            // Der Worker besitzt das Kind bis zum wait. Die PID kann
            // während dieses Aufrufs keinem fremden Prozess gehören.
            unsafe { libc::kill(child.id() as libc::pid_t, libc::SIGTERM) };
            *stopped_at = Some(Instant::now());
        }
        _ => {}
    }
}

pub struct Capture {
    pub stdout: Vec<u8>,
    pub exit: SearchExit<()>,
}

pub fn capture(
    command: &mut Command,
    cancellation: &Cancellation,
    output_limit: usize,
    deadline: Option<Instant>,
) -> io::Result<Capture> {
    let mut output = Vec::new();
    let exit = visit_stdout(command, cancellation, deadline, |chunk| {
        if chunk.len() > output_limit.saturating_sub(output.len()) {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                tr(
                    "Antwort überschreitet ihre Bytegrenze.",
                    "Response exceeds its byte limit.",
                ),
            ));
        }
        output.extend_from_slice(chunk);
        Ok(())
    })?;
    Ok(Capture {
        stdout: output,
        exit,
    })
}

pub fn visit_stdout(
    command: &mut Command,
    cancellation: &Cancellation,
    deadline: Option<Instant>,
    mut consume: impl FnMut(&[u8]) -> io::Result<()>,
) -> io::Result<SearchExit<()>> {
    if cancellation.is_cancelled() {
        return Err(io::ErrorKind::Interrupted.into());
    }
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    cancellation.0.pid.store(child.id(), Ordering::Release);
    let mut stdout = child.stdout.take();
    let mut stderr = child.stderr.take();
    let mut lines = Lines::new(DIAGNOSTIC_LINE_LIMIT);
    let mut diagnostics = Diagnostics::default();
    let mut status = None;
    let mut error = None;
    let mut stopped_at = None;
    let mut buffer = [0; 16 * 1024];
    while status.is_none() || stdout.is_some() || stderr.is_some() {
        if error.is_none() && deadline.is_some_and(|limit| Instant::now() >= limit) {
            error = Some(io::ErrorKind::TimedOut.into());
        }
        if cancellation.is_cancelled() || error.is_some() {
            if status.is_some() {
                break;
            }
            stop_child(&mut child, &mut stopped_at, cancellation.is_forced());
            stdout = None;
        }
        if status.is_none() {
            match child.try_wait() {
                Ok(current) => status = current,
                Err(failure) => {
                    error.get_or_insert(failure);
                    let _ = child.kill();
                    let _ = child.wait();
                    break;
                }
            }
        }
        if status.is_some() && stdout.is_none() && stderr.is_none() {
            break;
        }
        let mut descriptors = [descriptor(stdout.as_ref()), descriptor(stderr.as_ref())];
        if let Err(failure) = poll(&mut descriptors) {
            if failure.kind() != io::ErrorKind::Interrupted {
                error.get_or_insert(failure);
                stdout = None;
                stderr = None;
            }
            continue;
        }
        if descriptors[0].revents != 0 {
            match stdout.as_mut().expect("stdout in poll").read(&mut buffer) {
                Ok(0) => stdout = None,
                Ok(count) => {
                    if let Err(failure) = consume(&buffer[..count]) {
                        error = Some(failure);
                    }
                }
                Err(failure) if failure.kind() == io::ErrorKind::Interrupted => {}
                Err(failure) => {
                    error = Some(failure);
                }
            }
        }
        if descriptors[1].revents != 0 {
            match stderr.as_mut().expect("stderr in poll").read(&mut buffer) {
                Ok(0) => stderr = None,
                Ok(count) => {
                    let _ = lines.feed(&buffer[..count], |line| {
                        diagnostics.consume(line);
                        Ok(())
                    });
                }
                Err(failure) if failure.kind() == io::ErrorKind::Interrupted => {}
                Err(_) => stderr = None,
            }
        }
    }
    cancellation.0.pid.store(0, Ordering::Release);
    if let Some(error) = error {
        return Err(error);
    }
    let _ = lines.finish(|line| {
        diagnostics.consume(line);
        Ok(())
    });
    let (status, signalled) = status.as_ref().map_or((2, false), exit_code);
    Ok(SearchExit {
        status,
        signalled,
        error: diagnostics.first_error.or(diagnostics.first_foreign),
        warnings: diagnostics.warnings,
        report: None,
    })
}

fn exit_code(status: &ExitStatus) -> (i32, bool) {
    match status.code() {
        Some(code) => (code, false),
        None => (status.signal().unwrap_or(2), true),
    }
}

fn descriptor<D: AsRawFd>(pipe: Option<&D>) -> libc::pollfd {
    libc::pollfd {
        fd: pipe.map_or(-1, AsRawFd::as_raw_fd),
        events: libc::POLLIN,
        revents: 0,
    }
}

fn poll(descriptors: &mut [libc::pollfd]) -> io::Result<()> {
    let ready = unsafe {
        libc::poll(
            descriptors.as_mut_ptr(),
            descriptors.len() as libc::nfds_t,
            POLL_INTERVAL.as_millis() as libc::c_int,
        )
    };
    if ready < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[derive(Default)]
struct Diagnostics {
    warnings: usize,
    first_error: Option<String>,
    first_foreign: Option<String>,
}

impl Diagnostics {
    fn consume(&mut self, line: &[u8]) {
        let line = String::from_utf8_lossy(line);
        if line.starts_with("favenio: warnung: ") || line.starts_with("favenio: warning: ") {
            self.warnings += 1;
        } else if let Some(error) = line
            .strip_prefix("favenio: fehler: ")
            .or_else(|| line.strip_prefix("favenio: error: "))
        {
            self.first_error.get_or_insert_with(|| error.to_string());
        } else {
            let line = line.trim();
            if !line.is_empty() {
                self.first_foreign.get_or_insert_with(|| line.to_string());
            }
        }
    }
}

struct Lines {
    carry: Vec<u8>,
    limit: usize,
    skipping: bool,
}

impl Lines {
    fn new(limit: usize) -> Self {
        Self {
            carry: Vec::new(),
            limit,
            skipping: false,
        }
    }

    fn finish(&mut self, consume: impl FnOnce(&[u8]) -> Result<(), String>) -> Result<(), String> {
        if !self.carry.is_empty() {
            consume(&self.carry)?;
            self.carry.clear();
        }
        Ok(())
    }

    fn feed(
        &mut self,
        chunk: &[u8],
        mut consume: impl FnMut(&[u8]) -> Result<(), String>,
    ) -> Result<(), String> {
        for segment in chunk.split_inclusive(|byte| *byte == b'\n') {
            let line_end = segment.last() == Some(&b'\n');
            let part = &segment[..segment.len() - usize::from(line_end)];
            if !self.skipping && self.carry.len() + part.len() > self.limit {
                if self.limit == RECORD_BYTE_LIMIT {
                    return Err(record_limit_error().into());
                }
                let remaining = self.limit - self.carry.len();
                self.carry.extend_from_slice(&part[..remaining]);
                self.finish(&mut consume)?;
                self.skipping = true;
            }
            if self.skipping {
                self.skipping = !line_end;
            } else if self.carry.is_empty() && line_end {
                consume(part)?;
            } else {
                self.carry.extend_from_slice(part);
                if line_end {
                    self.finish(&mut consume)?;
                }
            }
        }
        Ok(())
    }
}
