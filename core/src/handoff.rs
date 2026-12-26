use crate::configuration::SearchTextEncoding;
use crate::content::ContentSourceGeneration;
use crate::control::{is_uuid, nonnegative_integer, ControlError, ControlSearchInput};
use crate::hit::Hit;
use crate::i18n::{apply_language_env, is_german, tr};
use crate::process::{self, Cancellation};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::fs::{self, OpenOptions};
use std::io::{self, Read};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

fn now() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs_f64()
}

pub mod quick {
    use super::{new_id, now};
    use crate::i18n::tr;
    use serde_json::{json, Value};
    use std::fs::{self, DirBuilder, OpenOptions};
    use std::io::{self, Read, Write};
    use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt};
    use std::path::{Path, PathBuf};

    const MAXIMUM_BYTES: u64 = 1_048_576;
    const LIFETIME_SECONDS: f64 = 60.0;

    fn root() -> Result<PathBuf, String> {
        let uid = unsafe { libc::getuid() };
        let path = std::env::temp_dir().join(format!("favenio-quick-handoff-{uid}"));
        match DirBuilder::new().mode(0o700).create(&path) {
            Ok(()) => (),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => (),
            Err(error) => return Err(error.to_string()),
        }
        let info = fs::symlink_metadata(&path).map_err(|error| error.to_string())?;
        if !info.is_dir() || info.uid() != uid || info.mode() & 0o077 != 0 {
            return Err(tr("Unsicherer Übergabeordner.", "Insecure handoff directory.").into());
        }
        Ok(path)
    }

    pub fn write(configuration: Value) -> Result<PathBuf, String> {
        let data = serde_json::to_vec(&json!({
            "schemaVersion": 1, "expiresAt": now() + LIFETIME_SECONDS, "configuration": configuration,
        })).map_err(|error| error.to_string())?;
        if data.len() as u64 > MAXIMUM_BYTES {
            return Err(tr("Übergabe überschreitet 1 MiB.", "Handoff exceeds 1 MiB.").into());
        }
        let id = new_id().map_err(|error| error.to_string())?;
        let path = root()?.join(format!("{id}.json"));
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .map_err(|error| error.to_string())?;
        if let Err(error) = file.write_all(&data) {
            let _ = fs::remove_file(&path);
            return Err(error.to_string());
        }
        Ok(path)
    }

    pub fn read(path: &Path) -> Result<Value, String> {
        if path.parent() != Some(root()?.as_path())
            || path.extension().and_then(|suffix| suffix.to_str()) != Some("json")
        {
            return Err(tr("Unbekannte Übergabedatei.", "Unknown handoff file.").into());
        }
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
            .open(path)
            .map_err(|error| error.to_string())?;
        let info = file.metadata().map_err(|error| error.to_string())?;
        let insecure = || {
            tr(
                "Unsichere oder zu große Übergabe.",
                "Insecure or oversized handoff.",
            )
        };
        if !info.is_file()
            || info.uid() != unsafe { libc::getuid() }
            || info.mode() & 0o077 != 0
            || info.len() > MAXIMUM_BYTES
        {
            return Err(insecure().into());
        }
        // Nur der erste Leser kann die Übergabe beanspruchen.
        fs::remove_file(path).map_err(|error| error.to_string())?;
        let mut bytes = Vec::new();
        file.take(MAXIMUM_BYTES + 1)
            .read_to_end(&mut bytes)
            .map_err(|error| error.to_string())?;
        if bytes.len() as u64 > MAXIMUM_BYTES {
            return Err(insecure().into());
        }
        let value: Value = serde_json::from_slice(&bytes).map_err(|error| error.to_string())?;
        let observed_at = now();
        if value["schemaVersion"] != 1
            || value["expiresAt"].as_f64().is_none_or(|deadline| {
                deadline < observed_at || deadline > observed_at + LIFETIME_SECONDS + 1.0
            })
        {
            return Err(tr("Übergabe ist abgelaufen.", "Handoff has expired.").into());
        }
        Ok(value["configuration"].clone())
    }
}

pub const MAXIMUM_LEAF_BYTES: i64 = 262_144;
pub const MAXIMUM_OUTER_BYTES: i64 = 67_108_864;
pub const MAXIMUM_SOURCE_REQUEST_BYTES: usize = 65_536;

pub fn make_request(
    id: &str,
    operation: &str,
    runtime_id: Option<&str>,
    fields: &Value,
) -> Result<Vec<u8>, ControlError> {
    let mut request = fields.as_object().cloned().unwrap_or_default();
    request.insert("version".into(), json!(1));
    request.insert("id".into(), json!(id));
    request.insert("deadline".into(), json!(now() + 9.0));
    request.insert("operation".into(), json!(operation));
    if let Some(runtime_id) = runtime_id {
        request.insert("runtimeID".into(), json!(runtime_id));
    }
    let invalid = || {
        ControlError::new(
            "capacity",
            tr(
                "Herkunftsauftrag ist zu groß.",
                "Source request is too large.",
            ),
        )
    };
    let bytes = serde_json::to_vec(&request).map_err(|_| invalid())?;
    if bytes.len() > MAXIMUM_SOURCE_REQUEST_BYTES {
        return Err(invalid());
    }
    Ok(bytes)
}

pub fn decode_response(bytes: &[u8]) -> Result<Value, ControlError> {
    let invalid = || {
        ControlError::new(
            "delivery",
            tr(
                "Fastra ist noch nicht bereit oder hat die Übernahme nicht bestätigt.",
                "Fastra is not ready yet or did not confirm adoption.",
            ),
        )
    };
    if bytes.len() > crate::control::MAXIMUM_REPLY_BYTES {
        return Err(invalid());
    }
    let value: Value = serde_json::from_slice(bytes).map_err(|_| invalid())?;
    if nonnegative_integer(&value["protocolVersion"]) != Some(1) {
        return Err(invalid());
    }
    if let Some(error) = value.get("error").filter(|error| error.is_object()) {
        return Err(remote_error(
            error,
            tr(
                "Fastra hat den Auftrag abgelehnt.",
                "Fastra rejected the request.",
            ),
        ));
    }
    Ok(value)
}

fn remote_error(value: &Value, fallback: &str) -> ControlError {
    ControlError::new(
        value["code"].as_str().unwrap_or("delivery"),
        value["message"].as_str().unwrap_or(fallback),
    )
}

pub fn validate_fastra_capabilities(
    response: &Value,
    encoding: Option<&str>,
) -> Result<String, ControlError> {
    let value = &response["capabilities"];
    let runtime = response["runtimeID"].as_str().filter(|id| is_uuid(id));
    if nonnegative_integer(&value["sourceSnapshotSchemaVersion"]) != Some(1)
        || value["readOnly"] != true
        || !has_string(&value["operations"], "sourceSnapshot")
        || nonnegative_integer(&value["maximumSnapshotBytes"]) != Some(MAXIMUM_LEAF_BYTES)
        || nonnegative_integer(&value["maximumOuterArchiveBytes"]) != Some(MAXIMUM_OUTER_BYTES)
        || runtime.is_none()
    {
        return Err(ControlError::new(
            "unsupported",
            tr(
                "Fastra braucht den geprüften Herkunftsvertrag sourceSnapshot Version 1.",
                "Fastra requires the verified sourceSnapshot version 1 provenance contract.",
            ),
        ));
    }
    if encoding.is_some_and(|encoding| !has_string(&value["sourceSnapshotTextEncodings"], encoding))
    {
        return Err(ControlError::new(
            "unsupported",
            tr(
                "Fastra unterstützt die gewählte Textkodierung noch nicht; bitte Fastra aktualisieren.",
                "Fastra does not yet support the selected text encoding; please update Fastra.",
            ),
        ));
    }
    Ok(runtime.unwrap().into())
}

fn has_string(values: &Value, key: &str) -> bool {
    values.as_array().is_some_and(|values| {
        values.iter().all(Value::is_string) && values.iter().any(|value| value == key)
    })
}

#[derive(Debug)]
pub struct FastraJob {
    pub id: String,
    pub session_id: String,
    pub window_id: String,
    pub document_id: String,
    pub runtime_id: String,
    pub request_id: String,
}

impl FastraJob {
    pub fn accepted(
        response: &Value,
        runtime_id: &str,
        request_id: &str,
    ) -> Result<Self, ControlError> {
        let invalid = || {
            ControlError::new(
                "delivery",
                tr(
                    "Fastra hat keinen Übernahmeauftrag bestätigt.",
                    "Fastra did not confirm a handoff job.",
                ),
            )
        };
        let job = &response["job"];
        if response["runtimeID"] != runtime_id || job["requestID"] != request_id {
            return Err(invalid());
        }
        let id = |key: &str| {
            job[key]
                .as_str()
                .filter(|text| is_uuid(text))
                .map(str::to_owned)
                .ok_or_else(invalid)
        };
        Ok(Self {
            id: id("id")?,
            session_id: id("sessionID")?,
            window_id: id("windowID")?,
            document_id: id("documentID")?,
            runtime_id: runtime_id.to_owned(),
            request_id: request_id.to_owned(),
        })
    }

    pub fn receipt(
        &self,
        response: &Value,
        request_fields: &Value,
        text_hash: Option<&str>,
        byte_count: i64,
    ) -> Result<Option<Value>, ControlError> {
        let job = &response["job"];
        if response["runtimeID"] != self.runtime_id || job["id"] != self.id {
            return Err(ControlError::new(
                "stale",
                tr(
                    "Fastra wurde während der Übergabe neu gestartet.",
                    "Fastra was restarted during handoff.",
                ),
            ));
        }
        if job["requestID"] != self.request_id
            || job["sessionID"] != self.session_id
            || job["windowID"] != self.window_id
            || job["documentID"] != self.document_id
        {
            return Err(ControlError::new(
                "delivery",
                tr(
                    "Fastra hat abweichende Übernahmekennungen geliefert.",
                    "Fastra returned mismatched handoff identifiers.",
                ),
            ));
        }
        match job["state"].as_str() {
            Some("ready") => {
                let selection = &job["selection"];
                if job["adopted"] != true
                    || !request_fields["sha256"].is_string()
                    || job["sha256"] != request_fields["sha256"]
                    || nonnegative_integer(&job["byteCount"]) != Some(byte_count)
                    || text_hash.is_some_and(|hash| job["textSHA256"] != hash)
                    || !request_fields["provenance"].is_object()
                    || job["provenance"] != request_fields["provenance"]
                    || !["location", "length"].iter().all(|key| {
                        let expected = nonnegative_integer(&request_fields[*key]);
                        expected.is_some() && nonnegative_integer(&selection[*key]) == expected
                    })
                {
                    return Err(ControlError::new(
                        "delivery",
                        tr(
                            "Fastra hat Inhalt, Herkunft oder Position nicht vollständig bestätigt.",
                            "Fastra did not fully confirm content, provenance, or position.",
                        ),
                    ));
                }
                Ok(Some(job.clone()))
            }
            Some("failed" | "cancelled") => Err(remote_error(
                &job["error"],
                tr(
                    "Fastra hat die Übergabe abgebrochen.",
                    "Fastra cancelled the handoff.",
                ),
            )),
            _ => Ok(None),
        }
    }
}

#[cfg(target_os = "linux")]
pub mod transport {
    use crate::control::{MAXIMUM_REPLY_BYTES, MAXIMUM_REQUEST_BYTES};
    use std::fs;
    use std::io;
    use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
    use std::os::unix::{ffi::OsStrExt, fs::MetadataExt};
    use std::path::{Path, PathBuf};
    use std::process::{Command, Stdio};
    use std::time::{Duration, Instant};

    const SOCKET_NAMES: &[&str] = &[
        "org.fastra.Fastra.Development.control.v1.sock",
        "org.fastra.Fastra.NativeCandidate.control.v1.sock",
    ];

    fn endpoints() -> impl Iterator<Item = PathBuf> {
        let uid = unsafe { libc::getuid() };
        let root = std::env::var_os("XDG_RUNTIME_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from(format!("/tmp/fastra-control-{uid}")));
        let safe = root.is_absolute()
            && fs::symlink_metadata(&root)
                .is_ok_and(|info| info.is_dir() && info.uid() == uid && info.mode() & 0o077 == 0);
        SOCKET_NAMES
            .iter()
            .filter(move |_| safe)
            .map(move |name| root.join(name))
    }

    fn connect(path: &Path, deadline: Instant) -> Option<OwnedFd> {
        let bytes = path.as_os_str().as_bytes();
        let mut address: libc::sockaddr_un = unsafe { std::mem::zeroed() };
        if bytes.len() >= address.sun_path.len() || bytes.contains(&0) || Instant::now() >= deadline
        {
            return None;
        }
        address.sun_family = libc::AF_UNIX as libc::sa_family_t;
        for (destination, source) in address.sun_path.iter_mut().zip(bytes) {
            *destination = *source as libc::c_char;
        }
        // Der Deskriptor gehört ab hier OwnedFd, auch bei einem fehlgeschlagenen Verbindungsversuch.
        let socket = unsafe {
            let fd = libc::socket(
                libc::AF_UNIX,
                libc::SOCK_STREAM | libc::SOCK_CLOEXEC | libc::SOCK_NONBLOCK,
                0,
            );
            if fd < 0 {
                return None;
            }
            OwnedFd::from_raw_fd(fd)
        };
        let fd = socket.as_raw_fd();
        let success = unsafe {
            libc::connect(
                fd,
                (&address as *const libc::sockaddr_un).cast(),
                std::mem::size_of_val(&address) as libc::socklen_t,
            )
        } == 0;
        if !success
            && (io::Error::last_os_error().raw_os_error() != Some(libc::EINPROGRESS)
                || !wait(fd, libc::POLLOUT, deadline))
        {
            return None;
        }
        let mut error: libc::c_int = 0;
        let mut credentials: libc::ucred = unsafe { std::mem::zeroed() };
        unsafe {
            let mut len = std::mem::size_of_val(&error) as libc::socklen_t;
            if libc::getsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_ERROR,
                (&mut error as *mut libc::c_int).cast(),
                &mut len,
            ) != 0
                || error != 0
            {
                return None;
            }
            len = std::mem::size_of_val(&credentials) as libc::socklen_t;
            if libc::getsockopt(
                fd,
                libc::SOL_SOCKET,
                libc::SO_PEERCRED,
                (&mut credentials as *mut libc::ucred).cast(),
                &mut len,
            ) != 0
                || len as usize != std::mem::size_of_val(&credentials)
                || credentials.uid != libc::getuid()
            {
                return None;
            }
        }
        Some(socket)
    }

    fn wait(fd: RawFd, events: libc::c_short, deadline: Instant) -> bool {
        loop {
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                return false;
            };
            let milliseconds = (remaining.as_millis() + 1).min(10_000) as libc::c_int;
            let mut descriptor = libc::pollfd {
                fd,
                events,
                revents: 0,
            };
            let count = unsafe { libc::poll(&mut descriptor, 1, milliseconds) };
            if count < 0 && io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            if count == 0 && milliseconds == 10_000 {
                continue;
            }
            return count > 0 && descriptor.revents & events != 0;
        }
    }

    fn transfer(
        fd: RawFd,
        length: usize,
        events: libc::c_short,
        deadline: Instant,
        mut next: impl FnMut(usize) -> isize,
    ) -> bool {
        let mut offset = 0;
        while offset < length {
            if !wait(fd, events, deadline) {
                return false;
            }
            let count = next(offset);
            if count < 0
                && matches!(
                    io::Error::last_os_error().kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                )
            {
                continue;
            }
            if count <= 0 {
                return false;
            }
            offset += count as usize;
        }
        true
    }

    pub fn available() -> bool {
        endpoints()
            .any(|path| connect(&path, Instant::now() + Duration::from_millis(100)).is_some())
    }

    pub fn send(data: &[u8], timeout: Duration) -> Option<Vec<u8>> {
        if data.len() > MAXIMUM_REQUEST_BYTES || timeout.is_zero() {
            return None;
        }
        let deadline = Instant::now().checked_add(timeout)?;
        let socket = endpoints().find_map(|path| connect(&path, deadline))?;
        let fd = socket.as_raw_fd();
        let mut request = Vec::with_capacity(4 + data.len());
        request.extend_from_slice(&(data.len() as u32).to_be_bytes());
        request.extend_from_slice(data);
        if !transfer(
            fd,
            request.len(),
            libc::POLLOUT,
            deadline,
            |offset| unsafe {
                let chunk = &request[offset..];
                libc::send(fd, chunk.as_ptr().cast(), chunk.len(), libc::MSG_NOSIGNAL)
            },
        ) {
            return None;
        }
        let receive = |data: &mut [u8]| {
            transfer(fd, data.len(), libc::POLLIN, deadline, |offset| unsafe {
                let chunk = &mut data[offset..];
                libc::recv(fd, chunk.as_mut_ptr().cast(), chunk.len(), 0)
            })
        };
        let mut header = [0; 4];
        if !receive(&mut header) {
            return None;
        }
        let size = u32::from_be_bytes(header) as usize;
        if size == 0 || size > MAXIMUM_REPLY_BYTES {
            return None;
        }
        let mut reply = vec![0; size];
        receive(&mut reply).then_some(reply)
    }

    pub fn launch() -> bool {
        if available() {
            return true;
        }
        let data = std::env::var_os("XDG_DATA_HOME")
            .map(PathBuf::from)
            .or_else(|| {
                std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local/share"))
            });
        let system = PathBuf::from("/usr/share");
        let Some(file) = data
            .into_iter()
            .chain([system])
            .map(|base| base.join("applications/fastra.desktop"))
            .find(|file| file.exists())
        else {
            return false;
        };
        let mut command = Command::new("/usr/bin/gio");
        command
            .arg("launch")
            .arg(file)
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        crate::i18n::apply_language_env(&mut command);
        let Ok(mut child) = command.spawn() else {
            return false;
        };
        std::thread::spawn(move || {
            let _ = child.wait();
        });
        true
    }
}

const LIFETIME: Duration = Duration::from_secs(30);
const RETRY_INTERVAL: Duration = Duration::from_millis(80);
const RPC_TIMEOUT: Duration = Duration::from_secs(1);

#[derive(Clone)]
pub struct HandoffStop {
    cancellation: Cancellation,
    deadline: Instant,
}

impl Default for HandoffStop {
    fn default() -> Self {
        Self::new()
    }
}

impl HandoffStop {
    pub fn lifetime() -> Duration {
        LIFETIME
    }

    pub fn new() -> Self {
        Self {
            cancellation: Cancellation::new(),
            deadline: Instant::now() + LIFETIME,
        }
    }

    pub fn cancel(&self) {
        self.cancellation.cancel();
    }

    pub fn cancellation(&self) -> &Cancellation {
        &self.cancellation
    }

    pub fn deadline(&self) -> Instant {
        self.deadline
    }

    pub fn check(&self) -> Result<(), ControlError> {
        if self.cancellation.is_cancelled() {
            return Err(ControlError::new(
                "cancelled",
                tr("Übergabe abgebrochen.", "Handoff cancelled."),
            ));
        }
        if Instant::now() >= self.deadline {
            return Err(ControlError::new(
                "expired",
                tr(
                    "Übergabe hat ihre 30-Sekunden-Frist überschritten.",
                    "Handoff exceeded its 30-second deadline.",
                ),
            ));
        }
        Ok(())
    }
}

pub struct ResolvedSource {
    pub path: PathBuf,
    pub lease: Box<dyn Send>,
}

pub struct PreparedFastraSource {
    pub fields: Value,
    pub text_hash: Option<String>,
    pub byte_count: i64,
    _lease: Box<dyn Send>,
}

#[derive(PartialEq, Eq)]
struct SourceState {
    device: u64,
    inode: u64,
    size: u64,
    modification_seconds: i64,
    modification_nanoseconds: i64,
    change_seconds: i64,
    change_nanoseconds: i64,
}

impl SourceState {
    fn from_metadata(info: &fs::Metadata) -> Self {
        Self {
            device: info.dev(),
            inode: info.ino(),
            size: info.size(),
            modification_seconds: info.mtime(),
            modification_nanoseconds: info.mtime_nsec(),
            change_seconds: info.ctime(),
            change_nanoseconds: info.ctime_nsec(),
        }
    }

    fn object(&self) -> Value {
        json!({
            "device": self.device, "inode": self.inode, "size": self.size,
            "modificationSeconds": self.modification_seconds,
            "modificationNanoseconds": self.modification_nanoseconds,
            "changeSeconds": self.change_seconds, "changeNanoseconds": self.change_nanoseconds,
        })
    }

    fn read(
        path: &Path,
        limit: Option<u64>,
        stop: &HandoffStop,
    ) -> Result<(Self, Option<String>), ControlError> {
        stop.check()?;
        let unavailable = |message| ControlError::new("sourceUnavailable", message);
        let unreadable = || unavailable(tr("Quelle ist nicht lesbar.", "Source is not readable."));
        let stale = || {
            ControlError::new(
                "stale",
                tr(
                    "Quelle wurde während der Übergabe verändert.",
                    "Source was modified during handoff.",
                ),
            )
        };
        let mut file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK)
            .open(path)
            .map_err(|_| unreadable())?;
        let info = file.metadata().map_err(|_| unreadable())?;
        if !info.is_file() {
            return Err(unavailable(tr(
                "Quelle ist keine reguläre Datei.",
                "Source is not a regular file.",
            )));
        }
        let before = Self::from_metadata(&info);
        let mut sha256 = None;
        if let Some(limit) = limit {
            let too_large = || {
                ControlError::new(
                    "capacity",
                    tr(
                        "Quelle überschreitet die zulässige Größe.",
                        "Source exceeds the allowed size.",
                    ),
                )
            };
            if before.size > limit {
                return Err(too_large());
            }
            let mut hasher = Sha256::new();
            let mut total = 0;
            let mut buffer = [0; 65_536];
            loop {
                stop.check()?;
                let count = file.read(&mut buffer).map_err(|_| unreadable())?;
                if count == 0 {
                    break;
                }
                total += count as u64;
                if total > limit {
                    return Err(too_large());
                }
                hasher.update(&buffer[..count]);
            }
            sha256 = Some(format!("{:x}", hasher.finalize()));
        }
        let descriptor = file.metadata().map_err(|_| stale())?;
        let pathname = fs::metadata(path).map_err(|_| stale())?;
        if Self::from_metadata(&descriptor) != before || Self::from_metadata(&pathname) != before {
            return Err(stale());
        }
        Ok((before, sha256))
    }
}

pub fn validate_fastra_hit(hit: &Hit) -> Result<(), ControlError> {
    let identity = hit.identity();
    if std::str::from_utf8(identity.filesystem_path_data()).is_err() {
        return Err(ControlError::new(
            "unsupported",
            tr(
                "Fastra sourceSnapshot Version 1 unterstützt keine nicht als UTF-8 lesbaren Pfade.",
                "Fastra sourceSnapshot version 1 does not support non-UTF-8 paths.",
            ),
        ));
    }
    if hit.is_directory {
        return Err(ControlError::new(
            "sourceUnavailable",
            tr(
                "Ordner können nicht als Textsnapshot an Fastra übergeben werden.",
                "Folders cannot be handed off to Fastra as text snapshots.",
            ),
        ));
    }
    if !identity.archive_members.is_empty()
        && identity.archive_member_bytes.len() != identity.archive_members.len()
    {
        return Err(ControlError::new(
            "sourceUnavailable",
            tr(
                "Für diesen Archivtreffer fehlt die bytegenaue Herkunft. Bitte die Suche erneut ausführen.",
                "Byte-exact provenance is missing for this archive hit. Please run the search again.",
            ),
        ));
    }
    Ok(())
}

pub fn prepare_fastra_source(
    hit: &Hit,
    input: &ControlSearchInput,
    run_id: &str,
    python: &Path,
    engine: &Path,
    stop: &HandoffStop,
    resolve: impl FnOnce(&Hit, &HandoffStop) -> Result<ResolvedSource, ControlError>,
) -> Result<PreparedFastraSource, ControlError> {
    stop.check()?;
    validate_fastra_hit(hit)?;
    let identity = hit.identity();
    let source = Path::new(&identity.filesystem_path);
    let is_member = !identity.archive_members.is_empty();
    let preview = hit.content_preview.as_ref();
    let check_preview = || {
        if let Some(expected) = preview.and_then(|preview| preview.generation.as_ref()) {
            if ContentSourceGeneration::current(identity.filesystem_path_data(), false).as_ref()
                != Some(expected)
            {
                return Err(ControlError::new(
                    "stale",
                    tr(
                        "Quelle stimmt nicht mehr mit der Fundstellenvorschau überein. Bitte neu suchen.",
                        "Source no longer matches the match preview. Please search again.",
                    ),
                ));
            }
        }
        Ok(())
    };
    check_preview()?;
    let (initial, _) = SourceState::read(source, None, stop)?;
    let outer_limit = (is_member && initial.size <= MAXIMUM_OUTER_BYTES as u64)
        .then_some(MAXIMUM_OUTER_BYTES as u64);
    let (confirmed, outer_sha256) = SourceState::read(source, outer_limit, stop)?;
    let stale = || {
        ControlError::new(
            "stale",
            tr(
                "Quelle wurde während der Materialisierung verändert.",
                "Source was modified during materialization.",
            ),
        )
    };
    if confirmed != initial {
        return Err(stale());
    }
    let resolved = resolve(hit, stop)?;
    let leaf = resolved
        .path
        .to_str()
        .filter(|_| resolved.path.is_absolute())
        .ok_or_else(|| {
            ControlError::new(
                "sourceUnavailable",
                tr(
                    "Textsnapshot braucht einen absoluten UTF-8-Pfad.",
                    "Text snapshot requires an absolute UTF-8 path.",
                ),
            )
        })?;
    let (leaf_state, sha256) =
        SourceState::read(&resolved.path, Some(MAXIMUM_LEAF_BYTES as u64), stop)?;
    let sha256 = sha256.expect("hash limit was set");
    let position = inspect_position(python, engine, leaf, input, stop)?;
    check_preview()?;
    let encoding = position["contentEncoding"].as_str();
    if let Some(expected) = preview.and_then(|preview| preview.value["contentEncoding"].as_str()) {
        if encoding != Some(expected) {
            return Err(ControlError::new(
                "stale",
                tr(
                    "Decoder des aktuellen Blattinhalts ist nicht fehlerfrei wie in der Fundstellenvorschau bestätigt.",
                    "Decoder of the current leaf content is not error-free as confirmed in the match preview.",
                ),
            ));
        }
    }
    if position["sha256"] != sha256 {
        return Err(ControlError::new(
            "stale",
            tr(
                "Blattinhalt wurde während der Positionsprüfung verändert.",
                "Leaf content was modified during position verification.",
            ),
        ));
    }
    let (after, after_hash) = SourceState::read(source, outer_limit, stop)?;
    if after != initial || after_hash != outer_sha256 {
        return Err(stale());
    }
    let invalid_position = || {
        ControlError::new(
            "delivery",
            tr(
                "Python-Kern hat keine gültige Textbindung geliefert.",
                "Python core did not return a valid text binding.",
            ),
        )
    };
    let location = nonnegative_integer(&position["location"]).ok_or_else(invalid_position)?;
    let length = nonnegative_integer(&position["length"]).ok_or_else(invalid_position)?;
    let binding = position["positionBinding"]
        .as_str()
        .ok_or_else(invalid_position)?;
    let text_hash = position["textSHA256"].as_str();
    match binding {
        "exactUTF16" => {
            let text_length =
                nonnegative_integer(&position["textUTF16Length"]).ok_or_else(invalid_position)?;
            if text_hash.is_none() || location > text_length || length > text_length - location {
                return Err(invalid_position());
            }
        }
        "unboundHit" if location == 0 && length == 0 => (),
        _ => return Err(invalid_position()),
    }
    let nonstandard_encoding = input.options.text_encoding != SearchTextEncoding::Utf8;
    if nonstandard_encoding && (text_hash.is_none() || encoding.is_none()) {
        return Err(ControlError::new(
            "sourceUnavailable",
            tr(
                "Der aktuelle Blattinhalt kann in der gewählten Textkodierung nicht fehlerfrei gebunden werden.",
                "The current leaf content cannot be bound without errors in the selected text encoding.",
            ),
        ));
    }
    let evidence = search_evidence(input, &position, binding, encoding);
    let mut source_identity = identity.object();
    // Fastra-Vertrag 1 kennt keine zusätzlichen POSIX-Bytefelder.
    source_identity
        .as_object_mut()
        .expect("hit identity")
        .remove("filesystemPathBytes");
    let mut provenance = json!({
        "schemaVersion": 1, "runID": run_id,
        "kind": if is_member { "archiveMaterialization" } else { "original" },
        "hitIdentity": source_identity, "sourceGeneration": initial.object(),
        "archiveBinding": if !is_member { "notApplicable" } else if outer_sha256.is_some() { "sha256" } else { "generation" },
        "positionBinding": binding, "searchEvidence": evidence,
    });
    if let Some(outer_sha256) = outer_sha256 {
        provenance["outerSHA256"] = json!(outer_sha256);
    }
    let mut fields = json!({
        "path": leaf, "sha256": sha256, "location": location, "length": length, "provenance": provenance,
    });
    if nonstandard_encoding {
        fields["textEncoding"] = json!(encoding);
    }
    Ok(PreparedFastraSource {
        fields,
        text_hash: text_hash.map(str::to_owned),
        byte_count: leaf_state.size as i64,
        _lease: resolved.lease,
    })
}

fn search_evidence(
    input: &ControlSearchInput,
    position: &Value,
    binding: &str,
    encoding: Option<&str>,
) -> String {
    let encoding_label = encoding.unwrap_or_else(|| tr("unbestätigt", "unconfirmed"));
    let evidence = if binding == "exactUTF16" {
        let line = nonnegative_integer(&position["line"])
            .map_or_else(|| "?".into(), |line| line.to_string());
        if is_german() {
            format!(
                "Inhaltsbegriffe erneut geprüft; {encoding_label}/Python splitlines, Fundzeile {line}."
            )
        } else {
            format!(
                "Content terms re-verified; {encoding_label}/Python splitlines, match line {line}."
            )
        }
    } else {
        tr(
            "keine belegte Fundposition; Ansicht beginnt am Anfang.",
            "no verified match position; view starts at the beginning.",
        )
        .into()
    };
    let terms = std::iter::once(input.pattern.as_str())
        .chain(input.options.terms.iter().map(String::as_str))
        .filter(|term| !term.is_empty())
        .collect::<Vec<_>>()
        .join(" · ");
    let requested = input.options.text_encoding.id();
    let mut value = if is_german() {
        format!("Ursprünglicher Suchinhalt nicht gespeichert. Aktueller Blattinhalt: {evidence}\nTextkodierung: {requested}; verwendet: {encoding_label}\nSuchbegriffe: {terms}")
    } else {
        format!("Original search content not stored. Current leaf content: {evidence}\nText encoding: {requested}; used: {encoding_label}\nSearch terms: {terms}")
    };
    if value.len() > 4096 {
        value.truncate(value.floor_char_boundary(4000));
        value.push('…');
    }
    value
}

fn inspect_position(
    python: &Path,
    engine: &Path,
    leaf: &str,
    input: &ControlSearchInput,
    stop: &HandoffStop,
) -> Result<Value, ControlError> {
    let options = &input.options;
    let query = json!({
        "path": leaf, "mode": options.mode.id(),
        "pattern": input.pattern.trim_matches(|value: char| value == '\t' || value == ' ' || value == '\u{00a0}'
            || value == '\u{1680}' || ('\u{2000}'..='\u{200a}').contains(&value)
            || matches!(value, '\u{202f}' | '\u{205f}' | '\u{3000}')),
        "terms": options.terms, "regex": options.regex, "caseSensitive": options.case_sensitive,
        "exact": options.exact, "literalWildcards": options.literal_wildcards, "encoding": options.text_encoding.id(),
    }).to_string();
    if query.len() > crate::control::MAXIMUM_REQUEST_BYTES {
        return Err(ControlError::new(
            "capacity",
            tr(
                "Positionsauftrag ist zu groß.",
                "Position request is too large.",
            ),
        ));
    }
    stop.check()?;
    let failed = || {
        ControlError::new(
            "stale",
            tr(
                "Positionsprüfung fehlgeschlagen.",
                "Position verification failed.",
            ),
        )
    };
    let mut command = Command::new(python);
    command
        .arg(engine)
        .arg("--snapshot-position-json")
        .arg(query);
    apply_language_env(&mut command);
    let output = process::capture(&mut command, &stop.cancellation, 4096, Some(stop.deadline))
        .map_err(|error| {
            if let Err(stopped) = stop.check() {
                stopped
            } else if matches!(
                error.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::PermissionDenied
            ) {
                ControlError::new("sourceUnavailable", error.to_string())
            } else {
                failed()
            }
        })?;
    stop.check()?;
    if output.exit.status != 0 || output.exit.signalled {
        return Err(output
            .exit
            .error
            .map_or_else(failed, |message| ControlError::new("stale", message)));
    }
    let value: Value = serde_json::from_slice(&output.stdout).map_err(|_| failed())?;
    value.is_object().then_some(value).ok_or_else(failed)
}

pub trait FastraTransport {
    fn launch(&mut self) -> bool;
    fn available(&mut self) -> bool;
    fn send(&mut self, request: &[u8], timeout: Duration) -> Option<Vec<u8>>;
}

#[cfg(target_os = "linux")]
pub struct SocketFastraTransport;

#[cfg(target_os = "linux")]
impl FastraTransport for SocketFastraTransport {
    fn launch(&mut self) -> bool {
        transport::launch()
    }

    fn available(&mut self) -> bool {
        transport::available()
    }

    fn send(&mut self, request: &[u8], timeout: Duration) -> Option<Vec<u8>> {
        transport::send(request, timeout)
    }
}

pub struct FastraDelivery {
    pub job: FastraJob,
    pub receipt: Value,
}

pub fn deliver_fastra(
    source: PreparedFastraSource,
    request_id: &str,
    stop: &HandoffStop,
    transport: &mut impl FastraTransport,
) -> Result<FastraDelivery, ControlError> {
    stop.check()?;
    if !transport.launch() {
        stop.check()?;
        return Err(ControlError::new(
            "missingApplication",
            tr(
                "Fastra ist nicht installiert oder konnte nicht gestartet werden.",
                "Fastra is not installed or could not be launched.",
            ),
        ));
    }
    let ready_until = stop.deadline.min(Instant::now() + Duration::from_secs(3));
    while !transport.available() && Instant::now() < ready_until {
        stop.check()?;
        std::thread::sleep(RETRY_INTERVAL);
    }
    let capabilities = call(
        transport,
        stop,
        &new_id()?,
        "capabilities",
        None,
        &Value::Null,
    )?;
    let encoding = source.fields["textEncoding"].as_str();
    let runtime = validate_fastra_capabilities(&capabilities, encoding)?;
    let accepted = match call(
        transport,
        stop,
        request_id,
        "sourceSnapshot",
        Some(&runtime),
        &source.fields,
    )
    .and_then(|response| FastraJob::accepted(&response, &runtime, request_id))
    {
        Ok(job) => job,
        Err(error) => {
            close_unconfirmed(transport, &runtime, request_id);
            return Err(error);
        }
    };
    match finish_delivery(transport, stop, &accepted, &source) {
        Ok(receipt) => Ok(FastraDelivery {
            job: accepted,
            receipt,
        }),
        Err(error) => {
            accepted.close(transport);
            Err(error)
        }
    }
}

impl FastraJob {
    pub fn close(&self, transport: &mut impl FastraTransport) {
        close_job(transport, &self.runtime_id, &self.id, &self.session_id);
    }
}

fn finish_delivery(
    transport: &mut impl FastraTransport,
    stop: &HandoffStop,
    accepted: &FastraJob,
    source: &PreparedFastraSource,
) -> Result<Value, ControlError> {
    let status = json!({"jobID": accepted.id});
    loop {
        let response = call(
            transport,
            stop,
            &new_id()?,
            "status",
            Some(&accepted.runtime_id),
            &status,
        )?;
        if let Some(receipt) = accepted.receipt(
            &response,
            &source.fields,
            source.text_hash.as_deref(),
            source.byte_count,
        )? {
            stop.check()?;
            return Ok(receipt);
        }
        std::thread::sleep(RETRY_INTERVAL);
    }
}

fn call(
    transport: &mut impl FastraTransport,
    stop: &HandoffStop,
    id: &str,
    operation: &str,
    runtime: Option<&str>,
    fields: &Value,
) -> Result<Value, ControlError> {
    stop.check()?;
    let request = make_request(id, operation, runtime, fields)?;
    let mut reply = transport.send(&request, RPC_TIMEOUT);
    if reply.is_none() {
        stop.check()?;
        reply = transport.send(&request, RPC_TIMEOUT);
    }
    stop.check()?;
    decode_response(reply.as_deref().unwrap_or_default())
}

fn close_unconfirmed(transport: &mut impl FastraTransport, runtime: &str, request_id: &str) {
    let Some(response) = cleanup_request(transport, runtime, "objects", &Value::Null) else {
        return;
    };
    if response["runtimeID"] != runtime {
        return;
    }
    let Some(jobs) = response["jobs"].as_array() else {
        return;
    };
    if let Some(own) = jobs.iter().find(|job| job["requestID"] == request_id) {
        close_job(
            transport,
            runtime,
            own["id"].as_str().unwrap_or_default(),
            own["sessionID"].as_str().unwrap_or_default(),
        );
    }
}

fn close_job(transport: &mut impl FastraTransport, runtime: &str, job: &str, session: &str) {
    if is_uuid(job) {
        let _ = cleanup_request(transport, runtime, "cancel", &json!({"jobID": job}));
    }
    if is_uuid(session) {
        let _ = cleanup_request(transport, runtime, "close", &json!({"sessionID": session}));
    }
}

fn cleanup_request(
    transport: &mut impl FastraTransport,
    runtime: &str,
    operation: &str,
    fields: &Value,
) -> Option<Value> {
    let request = make_request(&new_id().ok()?, operation, Some(runtime), fields).ok()?;
    let response = transport.send(&request, RPC_TIMEOUT)?;
    decode_response(&response).ok()
}

fn new_id() -> Result<String, ControlError> {
    use std::fmt::Write;
    let mut bytes = [0; 16];
    std::fs::File::open("/dev/urandom")
        .and_then(|mut file| file.read_exact(&mut bytes))
        .map_err(|error| ControlError::new("delivery", error.to_string()))?;
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let mut id = String::with_capacity(36);
    for (index, byte) in bytes.into_iter().enumerate() {
        if matches!(index, 4 | 6 | 8 | 10) {
            id.push('-');
        }
        write!(id, "{byte:02X}").expect("String formatting cannot fail");
    }
    Ok(id)
}
