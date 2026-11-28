use crate::content::{ContentPreview, ContentSourceGeneration, DocumentPosition};
use crate::hit::FinderMetadata;
use crate::hits_ffi::{FavenioHitSlice, FavenioHitsBuffer};
use serde_json::Value;

fn output(value: Option<Value>) -> FavenioHitsBuffer {
    value
        .and_then(|value| serde_json::to_vec(&value).ok())
        .map_or_else(FavenioHitsBuffer::empty, FavenioHitsBuffer::new)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_content_parse(
    kind: u8,
    json: FavenioHitSlice,
    encoding: FavenioHitSlice,
) -> FavenioHitsBuffer {
    let value = (|| {
        let input = unsafe { json.bytes() }?;
        let value: Value = serde_json::from_slice(input).ok()?;
        match kind {
            0 => ContentSourceGeneration::parse(&value).map(|generation| generation.value()),
            1 => DocumentPosition::parse(&value).map(|position| position.value),
            2 => {
                let encoding = unsafe { encoding.text() }?;
                Some(ContentPreview::parse(&value, Some(encoding)).value)
            }
            _ => None,
        }
    })();
    output(value)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_content_current_generation(
    path: FavenioHitSlice,
    local_only: bool,
) -> FavenioHitsBuffer {
    output(
        unsafe { path.bytes() }
            .and_then(|path| ContentSourceGeneration::current(path, local_only))
            .map(|generation| generation.value()),
    )
}

#[repr(C)]
pub struct FavenioContentStatFacts {
    device: u64,
    inode: u64,
    size: u64,
    modified_seconds: i64,
    modified_nanoseconds: i64,
    changed_seconds: i64,
    changed_nanoseconds: i64,
}

#[no_mangle]
pub extern "C" fn favenio_content_stat_generation(
    facts: FavenioContentStatFacts,
) -> FavenioHitsBuffer {
    let generation = ContentSourceGeneration::from_stat_facts(
        facts.device,
        facts.inode,
        facts.size,
        (facts.modified_seconds, facts.modified_nanoseconds),
        (facts.changed_seconds, facts.changed_nanoseconds),
    );
    output(Some(generation.value()))
}

#[no_mangle]
pub unsafe extern "C" fn favenio_content_validate_finder(
    json: FavenioHitSlice,
    in_archive: bool,
    has_size: bool,
    size: i64,
    has_modified: bool,
    modified: f64,
) -> bool {
    unsafe { json.bytes() }.is_some_and(|raw| {
        FinderMetadata::parse_snapshot(
            raw,
            has_size.then_some(size),
            has_modified.then_some(modified),
            in_archive,
        )
        .is_some()
    })
}
