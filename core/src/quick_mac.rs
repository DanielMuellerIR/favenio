use crate::{
    configuration::{SearchConfiguration, SearchRoots, SearchTextEncoding},
    dates,
    hit::{Hit, HitIdentity},
    i18n::{is_german, tr},
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{
    collections::HashSet,
    ffi::CString,
    fs::{self, File, Metadata, OpenOptions},
    io::{self, BufRead, BufReader, Read, Write},
    os::{
        fd::{AsRawFd, FromRawFd},
        unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt},
    },
    panic::{catch_unwind, AssertUnwindSafe},
    path::{Path, PathBuf},
    ptr,
};
use uuid::Uuid;

pub const MAXIMUM_BYTES: usize = 8 * 1024 * 1024;
pub const MAXIMUM_LINE_BYTES: usize = 1024 * 1024;
const MAXIMUM_SELECTION: usize = 20;
const MAXIMUM_REQUEST_BYTES: usize = 32 * 1024 * 1024;
const PREFIX: &str = "favenio-quick-";
const SUFFIX: &str = ".jsonl";

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct Format(u8);

struct Feature {
    format: Format,
    enabled: fn(&SearchConfiguration) -> bool,
    label_de: &'static str,
    label_en: &'static str,
    bundle_version: &'static str,
    header_key: Option<&'static str>,
}

impl Feature {
    fn label(&self) -> &'static str {
        tr(self.label_de, self.label_en)
    }
}

const FEATURES: [Feature; 6] = [
    Feature {
        format: Format(4),
        enabled: SearchConfiguration::requires_date_ranges,
        label_de: "Kalenderbereiche",
        label_en: "Calendar ranges",
        bundle_version: "FavenioDateRangeSchemaVersion",
        header_key: None,
    },
    Feature {
        format: Format(5),
        enabled: SearchConfiguration::requires_finder_metadata,
        label_de: "Finder-Eigenschaften",
        label_en: "Finder properties",
        bundle_version: "FavenioFinderMetadataSchemaVersion",
        header_key: Some("finderMetadataCapability"),
    },
    Feature {
        format: Format(6),
        enabled: |c| c.local_only,
        label_de: "Lokale Inhalte",
        label_en: "Local content",
        bundle_version: "FavenioLocalContentSchemaVersion",
        header_key: Some("localContentCapability"),
    },
    Feature {
        format: Format(7),
        enabled: |c| c.ocr,
        label_de: "Bild-OCR",
        label_en: "Image OCR",
        bundle_version: "FavenioOCRSchemaVersion",
        header_key: Some("ocrCapability"),
    },
    Feature {
        format: Format(8),
        enabled: |c| c.pdf_ocr,
        label_de: "PDF-OCR",
        label_en: "PDF OCR",
        bundle_version: "FavenioPDFOCRSchemaVersion",
        header_key: Some("pdfOCRCapability"),
    },
    Feature {
        format: Format(9),
        enabled: |c| c.pptx_ocr,
        label_de: "PPTX-Bild-OCR",
        label_en: "PPTX image OCR",
        bundle_version: "FavenioPPTXOCRSchemaVersion",
        header_key: Some("pptxOCRCapability"),
    },
];

fn features(
    options: &SearchConfiguration,
    finder: bool,
) -> impl DoubleEndedIterator<Item = &'static Feature> + '_ {
    FEATURES.iter().filter(move |feature| {
        (feature.enabled)(options) || (feature.format == Format(5) && finder)
    })
}

impl Format {
    fn parse(value: &Value) -> Option<Self> {
        let version = dates::integer(value)?;
        (1..=9).contains(&version).then_some(Self(version as u8))
    }

    fn has_header(self) -> bool {
        self.0 >= 2
    }
    fn has_roots(self) -> bool {
        self.0 >= 3
    }
    fn has_options(self) -> bool {
        self.0 >= 4
    }

    fn for_sending(
        options: &SearchConfiguration,
        roots: usize,
        selection: bool,
        finder: bool,
    ) -> Self {
        if let Some(feature) = features(options, finder).next_back() {
            return feature.format;
        }
        if roots > 1 {
            Self(3)
        } else if options.requires_transport_version2() || selection {
            Self(2)
        } else {
            Self(1)
        }
    }

    fn option_problem(
        self,
        options: &SearchConfiguration,
        explicit_encoding: bool,
    ) -> Option<String> {
        if !self.has_header()
            && (options.criteria_json.is_some()
                || explicit_encoding
                || options.text_encoding != SearchTextEncoding::Utf8)
        {
            return Some(
                tr(
                    "Kriterien und Textkodierung benötigen Übergabeformat 2.",
                    "Criteria and text encoding require handoff format 2.",
                )
                .to_owned(),
            );
        }
        let feature = features(options, false).find(|feature| feature.format.0 > self.0)?;
        Some(if is_german() {
            format!(
                "Für {} ist Übergabeformat {} erforderlich.",
                feature.label(),
                feature.format.0
            )
        } else {
            format!(
                "{} requires handoff format {}.",
                feature.label(),
                feature.format.0
            )
        })
    }

    fn missing_support(
        self,
        versions: &Value,
        options: &SearchConfiguration,
        finder: bool,
    ) -> Option<String> {
        if options.text_encoding != SearchTextEncoding::Utf8
            && dates::integer(&versions["FavenioTextEncodingVersion"]) != Some(1)
        {
            return Some(tr("Textkodierung", "Text encoding").into());
        }
        if self.has_header()
            && Self::parse(&versions["FavenioQuickHandoffVersion"])
                .is_none_or(|maximum| maximum.0 < self.0)
        {
            return Some(if is_german() {
                format!("Übergabeformat {}", self.0)
            } else {
                format!("Handoff format {}", self.0)
            });
        }
        features(options, finder)
            .find(|feature| dates::integer(&versions[feature.bundle_version]) != Some(1))
            .map(|feature| feature.label().to_owned())
    }

    fn capabilities(self) -> impl Iterator<Item = &'static str> {
        FEATURES
            .iter()
            .filter(move |feature| feature.format.0 <= self.0)
            .filter_map(|feature| feature.header_key)
    }

    fn accepts_header(self, value: &Value) -> bool {
        let Some(object) = value.as_object() else {
            return false;
        };
        if !self.has_header() {
            return false;
        }
        let mut fields = vec!["type", "schemaVersion", "selection"];
        if self.has_roots() {
            fields.push("roots");
        }
        if self.has_options() {
            fields.extend(["options", "dateResolution"]);
        }
        fields.extend(self.capabilities());
        object.len() == fields.len()
            && fields.into_iter().all(|key| object.contains_key(key))
            && self
                .capabilities()
                .all(|key| dates::integer(&object[key]) == Some(1))
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Failure {
    Invalid = 2,
    Capacity = 3,
}

fn read_options(value: &Value) -> Result<SearchConfiguration, Failure> {
    let options = SearchConfiguration::parse_options(value).map_err(|_| Failure::Invalid)?;
    SearchConfiguration::from_options(&options).map_err(|_| Failure::Invalid)
}

fn read_roots(value: &Value, limited: bool) -> Result<SearchRoots, Failure> {
    let roots = serde_json::from_value(value.clone()).map_err(|_| Failure::Invalid)?;
    SearchRoots::new(roots, None, limited).map_err(|_| Failure::Invalid)
}

fn identity_wire(identity: &HitIdentity) -> Value {
    json!({"filesystemPath":identity.filesystem_path,
           "archiveMembers":identity.archive_members, "archiveMemberBytes":identity.archive_member_bytes})
}

fn read_selection(value: &Value) -> Result<HashSet<HitIdentity>, Failure> {
    let rows = value
        .as_array()
        .filter(|rows| rows.len() <= MAXIMUM_SELECTION)
        .ok_or(Failure::Invalid)?;
    let mut identities = HashSet::with_capacity(rows.len());
    for row in rows {
        let keys = ["filesystemPath", "archiveMembers", "archiveMemberBytes"];
        if !row.as_object().is_some_and(|row| {
            row.len() == keys.len() && keys.iter().all(|key| row.contains_key(*key))
        }) {
            return Err(Failure::Invalid);
        }
        let identity = HitIdentity::from_value(row).ok_or(Failure::Invalid)?;
        if !identities.insert(identity) {
            return Err(Failure::Invalid);
        }
    }
    Ok(identities)
}

fn read_proof(value: &Value) -> Result<Option<Value>, Failure> {
    if value.is_null() {
        Ok(None)
    } else {
        dates::resolution(value).map(Some).ok_or(Failure::Invalid)
    }
}

fn quick_input_problem(query: &str, root: &str) -> Option<&'static str> {
    if query.len() > 4096 {
        return Some(tr(
            "Suchtext ist zu lang für die Übergabe an Favenio (maximal 4096 UTF-8-Bytes).",
            "Search query is too long for handoff to Favenio (maximum 4096 UTF-8 bytes).",
        ));
    }
    if root.len() > 4096 {
        return Some(tr(
            "Suchpfad ist zu lang für die Übergabe an Favenio (maximal 4096 UTF-8-Bytes).",
            "Search path is too long for handoff to Favenio (maximum 4096 UTF-8 bytes).",
        ));
    }
    None
}

struct HitProof {
    identity: HitIdentity,
    search_root: Option<Vec<u8>>,
    encoding: Option<String>,
    finder: bool,
}

impl HitProof {
    fn from_hit(hit: Hit) -> Self {
        Self {
            identity: hit.identity().clone(),
            search_root: hit.search_root_bytes,
            encoding: hit.content_encoding,
            finder: hit.finder_metadata.is_some(),
        }
    }

    fn from_value(value: &Value) -> Result<Self, Failure> {
        let identity = HitIdentity::from_value(&value["identity"]).ok_or(Failure::Invalid)?;
        if std::str::from_utf8(identity.filesystem_path_data()).is_err() {
            return Err(Failure::Invalid);
        }
        let search_root = value
            .get("rootBytes")
            .map(|raw| {
                let encoded = raw.as_str().ok_or(Failure::Invalid)?;
                let bytes = STANDARD.decode(encoded).map_err(|_| Failure::Invalid)?;
                if !bytes.starts_with(b"/")
                    || bytes.contains(&0)
                    || STANDARD.encode(&bytes) != encoded
                {
                    return Err(Failure::Invalid);
                }
                Ok(bytes)
            })
            .transpose()?;
        let encoding = value
            .get("encoding")
            .map(|value| value.as_str().map(str::to_owned).ok_or(Failure::Invalid))
            .transpose()?;
        let finder = value["finder"].as_bool().ok_or(Failure::Invalid)?;
        Ok(Self {
            identity,
            search_root,
            encoding,
            finder,
        })
    }
}

struct HitRow {
    proof: HitProof,
    line: String,
}

impl HitRow {
    fn parse(line: &[u8]) -> Result<Self, Failure> {
        if line.len() > MAXIMUM_LINE_BYTES {
            return Err(Failure::Capacity);
        }
        if line.contains(&b'\n') {
            return Err(Failure::Invalid);
        }
        let line = std::str::from_utf8(line).map_err(|_| Failure::Invalid)?;
        let hit = Hit::parse(line).ok_or(Failure::Invalid)?;
        if std::str::from_utf8(hit.identity().filesystem_path_data()).is_err()
            || hit
                .search_root_bytes
                .as_ref()
                .is_some_and(|bytes| std::str::from_utf8(bytes).is_err())
        {
            return Err(Failure::Invalid);
        }
        Ok(Self {
            proof: HitProof::from_hit(hit),
            line: line.to_owned(),
        })
    }
}

struct Payload {
    format: Format,
    roots: Option<SearchRoots>,
    options: Option<SearchConfiguration>,
    date_resolution: Option<Value>,
    selection: HashSet<HitIdentity>,
    rows: Vec<HitRow>,
}

impl Payload {
    fn empty() -> Self {
        Self {
            format: Format(1),
            roots: None,
            options: None,
            date_resolution: None,
            selection: HashSet::new(),
            rows: Vec::new(),
        }
    }

    fn from_request(request: &Value) -> Result<Self, Failure> {
        let format = Format::parse(&request["version"]).ok_or(Failure::Invalid)?;
        Ok(Self {
            format,
            roots: request
                .get("roots")
                .map(|raw| read_roots(raw, format.has_roots()))
                .transpose()?,
            options: request.get("options").map(read_options).transpose()?,
            date_resolution: read_proof(&request["dateResolution"])?,
            selection: read_selection(&request["selection"])?,
            rows: Vec::new(),
        })
    }

    fn wire(&self) -> Value {
        let selection = self.selection.iter().map(identity_wire).collect::<Vec<_>>();
        let hits = self.rows.iter().map(|row| &row.line).collect::<Vec<_>>();
        let mut object = json!({"version":self.format.0, "selection":selection, "hits":hits});
        if let Some(roots) = &self.roots {
            object["roots"] = json!(roots.paths);
        }
        if let Some(options) = &self.options {
            object["options"] = json!(options.options());
        }
        if let Some(proof) = &self.date_resolution {
            object["dateResolution"] = proof.clone();
        }
        object
    }

    fn check_features(&self) -> bool {
        if let Some(options) = &self.options {
            let finder = self.rows.iter().any(|row| row.proof.finder);
            if !self.format.has_options()
                || features(options, finder)
                    .next_back()
                    .map(|feature| feature.format)
                    != Some(self.format)
            {
                return false;
            }
            if options.requires_date_ranges() {
                if options.date_reference_time.is_none()
                    || !self.date_resolution.as_ref().map_or_else(
                        || self.rows.is_empty(),
                        |proof| dates::bound(proof, options),
                    )
                {
                    return false;
                }
            } else if self.date_resolution.is_some() {
                return false;
            }
        } else if self.format.has_options() || self.date_resolution.is_some() {
            return false;
        }
        self.rows.iter().all(|row| {
            let encoding = row.proof.encoding.as_deref().unwrap_or_default();
            (self.format.0 >= 5 || !row.proof.finder)
                && (encoding != "vision-ocr-text-v1"
                    || self.options.as_ref().is_some_and(|options| options.ocr))
                && (encoding != "pdfkit-vision-text-v1" || self.format.0 >= 8)
                && (!["pptx-vision-text-v1", "pptx-tesseract-text-v1"].contains(&encoding)
                    || self
                        .options
                        .as_ref()
                        .is_some_and(|options| options.pptx_ocr))
        })
    }

    fn validate_seed(&self) -> Result<(), Failure> {
        if self.roots.is_some() != self.format.has_roots() || !self.check_features() {
            return Err(Failure::Invalid);
        }
        if self.format.has_roots() || !self.selection.is_empty() {
            let ids: HashSet<_> = self.rows.iter().map(|row| &row.proof.identity).collect();
            if (self.format.has_roots() && ids.len() != self.rows.len())
                || !self.selection.iter().all(|id| ids.contains(id))
            {
                return Err(Failure::Invalid);
            }
        }
        if let Some(roots) = &self.roots {
            if !self.rows.iter().all(|row| {
                row.proof
                    .search_root
                    .as_deref()
                    .is_some_and(|root| roots.path_bytes().any(|bytes| bytes == root))
            }) {
                return Err(Failure::Invalid);
            }
        }
        Ok(())
    }

    fn bind(&self, roots: &SearchRoots) -> Result<Value, Failure> {
        if self
            .roots
            .as_ref()
            .is_some_and(|existing| !existing.path_bytes().eq(roots.path_bytes()))
            || !self.check_features()
        {
            return Err(Failure::Invalid);
        }
        let default_root = (roots.paths.len() == 1).then(|| &roots.paths[0]);
        let mut kept = Vec::new();
        let mut seen = HashSet::new();
        for (index, row) in self.rows.iter().enumerate() {
            match row.proof.search_root.as_deref() {
                Some(source) if roots.path_bytes().any(|root| root == source) => {}
                None if default_root.is_some() => {}
                _ => return Err(Failure::Invalid),
            }
            if seen.insert(&row.proof.identity) {
                kept.push(index);
            }
        }
        Ok(json!({"indices":kept, "defaultRoot":default_root}))
    }

    fn header(&self, selection: &[Value]) -> Vec<u8> {
        if !self.format.has_header() {
            return Vec::new();
        }
        let mut header =
            json!({"type":"quickHandoff", "schemaVersion":self.format.0, "selection":selection});
        if let Some(roots) = &self.roots {
            header["roots"] = json!(roots.paths);
        }
        if let Some(options) = &self.options {
            header["options"] = json!(options.options());
            header["dateResolution"] = self.date_resolution.clone().unwrap_or(Value::Null);
        }
        for key in self.format.capabilities() {
            header[key] = json!(1);
        }
        let mut line = header.to_string().into_bytes();
        line.push(b'\n');
        line
    }

    fn parse_header(&mut self, header: &Value, line: &[u8]) -> Result<(), Failure> {
        let format = Format::parse(&header["schemaVersion"]).ok_or(Failure::Invalid)?;
        if dates::has_duplicate_keys(line) || !format.accepts_header(header) {
            return Err(Failure::Invalid);
        }
        self.format = format;
        if format.has_roots() {
            self.roots = Some(read_roots(&header["roots"], true)?);
        }
        if format.has_options() {
            let options = read_options(&header["options"])?;
            if format.option_problem(&options, false).is_some() {
                return Err(Failure::Invalid);
            }
            self.options = Some(options);
            self.date_resolution = read_proof(&header["dateResolution"])?;
        }
        self.selection = read_selection(&header["selection"])?;
        Ok(())
    }
}

pub struct FavenioQuickWriter {
    payload: Payload,
    continuing: bool,
    temporary: PathBuf,
    wire_selection: Vec<Value>,
    transferred: HashSet<HitIdentity>,
    header: Vec<u8>,
    row_bytes: usize,
}

impl FavenioQuickWriter {
    fn new(request: &Value) -> Result<Self, Failure> {
        let payload = Payload::from_request(request)?;
        if !payload.format.has_header() && !payload.selection.is_empty() {
            return Err(Failure::Invalid);
        }
        let header = payload.header(&[]);
        if header.len() > MAXIMUM_LINE_BYTES + 1 {
            return Err(Failure::Capacity);
        }
        Ok(Self {
            payload,
            header,
            continuing: request["continuing"] == true,
            temporary: temporary_directory(request)?,
            wire_selection: Vec::new(),
            transferred: HashSet::new(),
            row_bytes: 0,
        })
    }

    fn push(&mut self, line: &[u8]) -> Result<bool, Failure> {
        let line = line.strip_suffix(b"\n").unwrap_or(line);
        if line.len() > MAXIMUM_LINE_BYTES {
            return if self.continuing {
                Ok(false)
            } else {
                Err(Failure::Capacity)
            };
        }
        let row_bytes = self.row_bytes + line.len() + 1;
        if self.header.len() + row_bytes > MAXIMUM_BYTES {
            return if self.continuing {
                Ok(true)
            } else {
                Err(Failure::Capacity)
            };
        }
        let row = HitRow::parse(line)?;
        let identity = &row.proof.identity;
        if self.payload.selection.contains(identity) && !self.transferred.contains(identity) {
            self.wire_selection.push(identity_wire(identity));
            let candidate = self.payload.header(&self.wire_selection);
            if candidate.len() <= MAXIMUM_LINE_BYTES + 1
                && candidate.len() + row_bytes <= MAXIMUM_BYTES
            {
                self.transferred.insert(identity.clone());
                self.header = candidate;
            } else if self.continuing {
                self.wire_selection.pop();
            } else {
                return Err(Failure::Capacity);
            }
        }
        self.row_bytes = row_bytes;
        self.payload.rows.push(row);
        Ok(false)
    }

    fn finish(mut self) -> Result<PathBuf, Failure> {
        if !self.continuing && self.payload.selection != self.transferred {
            return Err(Failure::Invalid);
        }
        self.payload.selection = self.transferred;
        self.payload.validate_seed()?;
        publish_file(&self.temporary, &self.header, &self.payload.rows)
            .map_err(|_| Failure::Invalid)
    }
}

fn temporary_directory(request: &Value) -> Result<PathBuf, Failure> {
    request["temporary"]
        .as_str()
        .map(PathBuf::from)
        .filter(|path| path.is_absolute())
        .ok_or(Failure::Invalid)
}

fn publish_file(temporary: &Path, header: &[u8], rows: &[HitRow]) -> io::Result<PathBuf> {
    let id = Uuid::new_v4().to_string();
    let private = temporary.join(format!(".{PREFIX}{id}.tmp"));
    let published = temporary.join(format!("{PREFIX}{id}{SUFFIX}"));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&private)?;
    let result = (|| {
        file.set_permissions(fs::Permissions::from_mode(0o600))?;
        file.write_all(header)?;
        for row in rows {
            file.write_all(row.line.as_bytes())?;
            file.write_all(b"\n")?;
        }
        file.sync_all()?;
        fs::hard_link(&private, &published)?;
        Ok(published)
    })();
    let _ = fs::remove_file(&private);
    result
}

struct ValidatedFile {
    directory: File,
    name: CString,
    file: File,
    metadata: Metadata,
}

impl ValidatedFile {
    fn open(temporary: &Path, candidate: &Path) -> io::Result<Self> {
        let invalid = || {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                tr(
                    "Ungültige Quick-Übergabedatei.",
                    "Invalid quick handoff file.",
                ),
            )
        };
        let parent = candidate
            .parent()
            .filter(|_| candidate.is_absolute())
            .ok_or_else(invalid)?
            .canonicalize()?;
        if parent != temporary.canonicalize()? {
            return Err(invalid());
        }
        let directory = File::open(parent)?;
        let name = candidate
            .file_name()
            .and_then(|name| name.to_str())
            .filter(|name| name.starts_with(PREFIX) && name.ends_with(SUFFIX))
            .ok_or_else(invalid)?;
        let name = CString::new(name)?;
        // Der Verzeichnisdeskriptor hält den geprüften Elternordner fest.
        let fd = unsafe {
            libc::openat(
                directory.as_raw_fd(),
                name.as_ptr(),
                libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }
        let file = unsafe { File::from_raw_fd(fd) };
        let metadata = file.metadata()?;
        if !metadata.is_file()
            || metadata.uid() != unsafe { libc::getuid() }
            || metadata.len() > MAXIMUM_BYTES as u64
        {
            return Err(invalid());
        }
        Ok(Self {
            directory,
            name,
            file,
            metadata,
        })
    }

    fn take(self) -> io::Result<File> {
        let fd = self.directory.as_raw_fd();
        let mut current = std::mem::MaybeUninit::<libc::stat>::uninit();
        let state = unsafe {
            libc::fstatat(
                fd,
                self.name.as_ptr(),
                current.as_mut_ptr(),
                libc::AT_SYMLINK_NOFOLLOW,
            )
        };
        if state != 0 {
            return Err(io::Error::last_os_error());
        }
        let current = unsafe { current.assume_init() };
        if u64::try_from(current.st_dev).ok() != Some(self.metadata.dev())
            || current.st_ino != self.metadata.ino()
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                tr(
                    "Übergabedatei wurde zwischenzeitlich ersetzt.",
                    "Handoff file was replaced in the meantime.",
                ),
            ));
        }
        // Nur ein Aufrufer kann den Namen entfernen. Gelesen wird anschließend
        // aus dem bereits validierten Deskriptor, auch bei fehlerhaftem JSON.
        if unsafe { libc::unlinkat(fd, self.name.as_ptr(), 0) } != 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(self.file)
    }
}

fn read_payload(file: File) -> Result<Payload, Failure> {
    let mut payload = Payload::empty();
    let mut reader = BufReader::with_capacity(64 * 1024, file.take(MAXIMUM_BYTES as u64 + 1));
    let mut total = 0;
    let mut line = Vec::new();
    loop {
        line.clear();
        let size = (&mut reader)
            .take(MAXIMUM_LINE_BYTES as u64 + 2)
            .read_until(b'\n', &mut line)
            .map_err(|_| Failure::Invalid)?;
        if size == 0 {
            break;
        }
        total += size;
        let bytes = line.strip_suffix(b"\n").unwrap_or(&line);
        if total > MAXIMUM_BYTES || bytes.len() > MAXIMUM_LINE_BYTES {
            return Err(Failure::Capacity);
        }
        if total == size {
            if let Ok(header) = serde_json::from_slice::<Value>(bytes) {
                if header["type"] == "quickHandoff" {
                    payload.parse_header(&header, bytes)?;
                    continue;
                }
            }
        }
        payload.rows.push(HitRow::parse(bytes)?);
    }
    payload.validate_seed()?;
    Ok(payload)
}

fn perform(request: &Value) -> Result<Value, Failure> {
    match request["operation"].as_str() {
        Some("forSending") => {
            let options = read_options(&request["options"])?;
            let roots = request["rootCount"].as_u64().ok_or(Failure::Invalid)? as usize;
            Ok(json!(
                Format::for_sending(
                    &options,
                    roots,
                    request["hasSelection"] == true,
                    request["finderSnapshots"] == true
                )
                .0
            ))
        }
        Some("optionProblem") | Some("missingSupport") => {
            let options = read_options(&request["options"])?;
            let format = Format::parse(&request["version"]).ok_or(Failure::Invalid)?;
            if request["operation"] == "optionProblem" {
                Ok(json!(format.option_problem(
                    &options,
                    request["explicitEncoding"] == true
                )))
            } else {
                Ok(json!(format.missing_support(
                    &request["versions"],
                    &options,
                    request["finderSnapshots"] == true
                )))
            }
        }
        Some("inputProblem") => {
            let query = request["query"].as_str().ok_or(Failure::Invalid)?;
            let root = request["root"].as_str().ok_or(Failure::Invalid)?;
            Ok(json!(quick_input_problem(query, root)))
        }
        Some("validate") | Some("consume") => {
            let temporary = temporary_directory(request)?;
            let candidate = request["path"]
                .as_str()
                .map(Path::new)
                .ok_or(Failure::Invalid)?;
            let validated =
                ValidatedFile::open(&temporary, candidate).map_err(|_| Failure::Invalid)?;
            if request["operation"] == "validate" {
                return Ok(json!(true));
            }
            let file = validated.take().map_err(|_| Failure::Invalid)?;
            Ok(read_payload(file)?.wire())
        }
        Some("bind") => {
            let mut payload = Payload::from_request(request)?;
            let roots = request["targetRoots"].as_array().ok_or(Failure::Invalid)?;
            let roots = read_roots(&request["targetRoots"], roots.len() != 1)?;
            for row in request["hits"].as_array().ok_or(Failure::Invalid)? {
                payload.rows.push(HitRow {
                    proof: HitProof::from_value(row)?,
                    line: String::new(),
                });
            }
            payload.bind(&roots)
        }
        _ => Err(Failure::Invalid),
    }
}

pub struct FavenioQuickResponse(Vec<u8>);

fn reply(result: Result<Value, Failure>) -> *mut FavenioQuickResponse {
    let value = match result {
        Ok(value) => json!({"value":value}),
        Err(code) => json!({"error":code as u8}),
    };
    Box::into_raw(Box::new(FavenioQuickResponse(
        value.to_string().into_bytes(),
    )))
}

unsafe fn input(request: *const u8, count: usize) -> Result<Value, Failure> {
    if request.is_null() || count > MAXIMUM_REQUEST_BYTES {
        return Err(Failure::Invalid);
    }
    let bytes = unsafe { std::slice::from_raw_parts(request, count) };
    serde_json::from_slice(bytes).map_err(|_| Failure::Invalid)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_call(
    request: *const u8,
    count: usize,
) -> *mut FavenioQuickResponse {
    catch_unwind(|| {
        let parsed = unsafe { input(request, count) };
        reply(parsed.and_then(|request| perform(&request)))
    })
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_writer_create(
    request: *const u8,
    count: usize,
    error: *mut u8,
) -> *mut FavenioQuickWriter {
    catch_unwind(AssertUnwindSafe(|| {
        let parsed = unsafe { input(request, count) };
        match parsed.and_then(|request| FavenioQuickWriter::new(&request)) {
            Ok(writer) => Box::into_raw(Box::new(writer)),
            Err(code) => {
                if let Some(error) = unsafe { error.as_mut() } {
                    *error = code as u8;
                }
                ptr::null_mut()
            }
        }
    }))
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_writer_push(
    writer: *mut FavenioQuickWriter,
    record: *const u8,
    count: usize,
) -> u8 {
    catch_unwind(AssertUnwindSafe(|| {
        let Some(writer) = (unsafe { writer.as_mut() }) else {
            return Failure::Invalid as u8;
        };
        if record.is_null() {
            return Failure::Invalid as u8;
        }
        if count > MAXIMUM_LINE_BYTES + 1 {
            return if writer.continuing {
                0
            } else {
                Failure::Capacity as u8
            };
        }
        let bytes = unsafe { std::slice::from_raw_parts(record, count) };
        match writer.push(bytes) {
            Ok(stop) => u8::from(stop),
            Err(code) => code as u8,
        }
    }))
    .unwrap_or(Failure::Invalid as u8)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_writer_finish(
    writer: *mut FavenioQuickWriter,
) -> *mut FavenioQuickResponse {
    catch_unwind(AssertUnwindSafe(|| {
        if writer.is_null() {
            return reply(Err(Failure::Invalid));
        }
        let writer = unsafe { Box::from_raw(writer) };
        reply(writer.finish().and_then(|path| {
            path.into_os_string()
                .into_string()
                .map(Value::String)
                .map_err(|_| Failure::Invalid)
        }))
    }))
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_writer_release(writer: *mut FavenioQuickWriter) {
    if !writer.is_null() {
        drop(unsafe { Box::from_raw(writer) });
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_response_bytes(
    response: *const FavenioQuickResponse,
    count: *mut usize,
) -> *const u8 {
    let Some(response) = (unsafe { response.as_ref() }) else {
        return ptr::null();
    };
    if let Some(count) = unsafe { count.as_mut() } {
        *count = response.0.len();
    }
    response.0.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_quick_response_release(response: *mut FavenioQuickResponse) {
    if !response.is_null() {
        drop(unsafe { Box::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    struct Sandbox(PathBuf);

    impl Sandbox {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("favenio-quick-probe-{}", Uuid::new_v4()));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for Sandbox {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn publication_is_private_and_only_one_reader_can_claim_it() {
        let sandbox = Sandbox::new();
        let path = publish_file(&sandbox.0, b"", &[]).unwrap();
        assert_eq!(fs::metadata(&path).unwrap().mode() & 0o777, 0o600);
        let first = ValidatedFile::open(&sandbox.0, &path).unwrap();
        let second = ValidatedFile::open(&sandbox.0, &path).unwrap();
        assert!(read_payload(first.take().unwrap()).is_ok());
        assert!(second.take().is_err());
        assert!(!path.exists());
        assert_eq!(fs::read_dir(&sandbox.0).unwrap().count(), 0);
    }

    #[test]
    fn symlinks_stay_untouched_and_invalid_payloads_are_consumed() {
        let sandbox = Sandbox::new();
        let path = sandbox.0.join("favenio-quick-record.jsonl");
        fs::write(&path, b"invalid record\n").unwrap();
        let link = sandbox.0.join("favenio-quick-link.jsonl");
        symlink(&path, &link).unwrap();
        assert!(ValidatedFile::open(&sandbox.0, &link).is_err());
        assert!(link.is_symlink() && path.exists());
        let file = ValidatedFile::open(&sandbox.0, &path)
            .unwrap()
            .take()
            .unwrap();
        assert!(read_payload(file).is_err());
        assert!(!path.exists());
    }
}
