use crate::engine;
use crate::export::{self, ExportFormat};
use crate::hit::{
    collect_group_inputs, localized_compare, GroupInput, GroupMember, Hit, ResultGrouping,
};
use crate::process::Record;
use serde::Serialize;
use serde_json::value::RawValue;
use std::cmp::Ordering;
use std::{ptr, slice, str};

#[repr(C)]
pub struct FavenioHitsBuffer {
    data: *mut u8,
    count: usize,
}

impl FavenioHitsBuffer {
    pub(crate) fn new(value: Vec<u8>) -> Self {
        if value.is_empty() {
            return Self::empty();
        }
        Self {
            count: value.len(),
            data: Box::into_raw(value.into_boxed_slice()).cast(),
        }
    }

    pub(crate) fn empty() -> Self {
        Self {
            data: ptr::null_mut(),
            count: 0,
        }
    }
}

#[repr(C)]
pub struct FavenioHitSlice {
    data: *const u8,
    count: usize,
}

impl FavenioHitSlice {
    pub(crate) unsafe fn bytes(&self) -> Option<&[u8]> {
        if self.count == 0 {
            return Some(&[]);
        }
        if self.data.is_null() || self.count > isize::MAX as usize {
            return None;
        }
        Some(unsafe { slice::from_raw_parts(self.data, self.count) })
    }

    pub(crate) unsafe fn text(&self) -> Option<&str> {
        str::from_utf8(unsafe { self.bytes() }?).ok()
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hits_buffer_free(buffer: FavenioHitsBuffer) {
    if !buffer.data.is_null() {
        let data = ptr::slice_from_raw_parts_mut(buffer.data, buffer.count);
        drop(unsafe { Box::from_raw(data) });
    }
}

fn decode(line: &[u8]) -> (u8, Vec<u8>) {
    match engine::parse_line(line, std::convert::identity) {
        Ok(Record::Ignore) => (0, Vec::new()),
        Ok(Record::Hit(hit)) => (1, hit.jsonl().into_bytes()),
        Ok(Record::Progress(progress)) => (2, progress.into_bytes()),
        Ok(Record::Report(_)) => (3, line.to_vec()),
        Ok(Record::DateResolution(_)) => {
            let bytes = engine::date_record(line).and_then(|value| serde_json::to_vec(&value).ok());
            bytes.map_or((6, Vec::new()), |bytes| (5, bytes))
        }
        Err(error) if error.starts_with("Suchbericht:") || error.starts_with("Search report:") => {
            (4, Vec::new())
        }
        Err(_) => (6, Vec::new()),
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hit_decode(
    record: *const u8,
    count: usize,
    output: *mut FavenioHitsBuffer,
) -> u8 {
    if output.is_null() {
        return 0;
    }
    let input = FavenioHitSlice {
        data: record,
        count,
    };
    let (kind, bytes) = unsafe { input.bytes() }.map_or((0, Vec::new()), decode);
    unsafe { output.write(FavenioHitsBuffer::new(bytes)) };
    kind
}

fn parse_hits(input: &[u8]) -> Option<Vec<Hit>> {
    let records = serde_json::from_slice::<Vec<&RawValue>>(input).ok()?;
    records
        .into_iter()
        .map(|record| Hit::parse_portable_bytes(record.get().as_bytes()))
        .collect()
}

#[derive(Serialize)]
struct Group {
    key: String,
    title: String,
    indices: Vec<usize>,
}

#[repr(C)]
pub struct FavenioHitSpan {
    offset: usize,
    count: usize,
}

impl FavenioHitSpan {
    fn bytes<'a>(&self, arena: &'a [u8]) -> Option<&'a [u8]> {
        arena.get(self.offset..self.offset.checked_add(self.count)?)
    }

    fn text<'a>(&self, arena: &'a [u8]) -> Option<&'a str> {
        str::from_utf8(self.bytes(arena)?).ok()
    }
}

#[repr(C)]
pub struct FavenioHitGroupMember {
    display: FavenioHitSpan,
    encoded: FavenioHitSpan,
    has_encoded: bool,
}

#[repr(C)]
pub struct FavenioHitGroupInput {
    filesystem_path: FavenioHitSpan,
    filesystem_bytes: FavenioHitSpan,
    member_start: usize,
    member_count: usize,
    has_filesystem_bytes: bool,
    is_directory: bool,
    has_search_root: bool,
}

impl FavenioHitGroupInput {
    fn borrow<'a>(
        &self,
        bytes: &'a [u8],
        members: &[FavenioHitGroupMember],
    ) -> Option<GroupInput<'a>> {
        let filesystem_path = self.filesystem_path.text(bytes)?;
        let filesystem_path_data = if self.has_filesystem_bytes {
            self.filesystem_bytes.bytes(bytes)?
        } else {
            filesystem_path.as_bytes()
        };
        let member_end = self.member_start.checked_add(self.member_count)?;
        let archive_members = members
            .get(self.member_start..member_end)?
            .iter()
            .map(|member| {
                let display = member.display.text(bytes)?;
                let encoded = if member.has_encoded {
                    Some(member.encoded.text(bytes)?)
                } else {
                    None
                };
                Some(GroupMember { display, encoded })
            })
            .collect::<Option<_>>()?;
        Some(GroupInput {
            filesystem_path,
            filesystem_path_data,
            archive_members,
            is_directory: self.is_directory,
            has_search_root: self.has_search_root,
        })
    }
}

fn groups(
    bytes: &[u8],
    hits: &[FavenioHitGroupInput],
    members: &[FavenioHitGroupMember],
    root: &str,
    mode: u8,
) -> Option<Vec<u8>> {
    let mode = match mode {
        1 => ResultGrouping::Folder,
        2 => ResultGrouping::FileExtension,
        3 => ResultGrouping::Archive,
        _ => return None,
    };
    let inputs = hits
        .iter()
        .enumerate()
        .map(|(index, hit)| Some((index, hit.borrow(bytes, members)?)))
        .collect::<Option<Vec<_>>>()?;
    let groups: Vec<_> = collect_group_inputs(inputs, mode, root)
        .into_iter()
        .map(|group| Group {
            key: group.encoded_key(),
            title: group.title,
            indices: group.hit_indices,
        })
        .collect();
    serde_json::to_vec(&groups).ok()
}

unsafe fn slots<'a, T>(items: *const T, count: usize) -> Option<&'a [T]> {
    if count == 0 {
        return Some(&[]);
    }
    if items.is_null() || count > isize::MAX as usize / std::mem::size_of::<T>() {
        return None;
    }
    Some(unsafe { slice::from_raw_parts(items, count) })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hits_groups(
    bytes: FavenioHitSlice,
    hits: *const FavenioHitGroupInput,
    hit_count: usize,
    members: *const FavenioHitGroupMember,
    member_count: usize,
    root: FavenioHitSlice,
    mode: u8,
) -> FavenioHitsBuffer {
    let result = (|| {
        let bytes = unsafe { bytes.bytes() }?;
        let hits = unsafe { slots(hits, hit_count) }?;
        let members = unsafe { slots(members, member_count) }?;
        groups(bytes, hits, members, unsafe { root.text() }?, mode)
    })();
    result.map_or_else(FavenioHitsBuffer::empty, FavenioHitsBuffer::new)
}

fn export_hits(input: &[u8], format: u8) -> Option<Vec<u8>> {
    let format = match format {
        0 => ExportFormat::Paths,
        1 => ExportFormat::PathsNul,
        2 => ExportFormat::Jsonl,
        3 => ExportFormat::Csv,
        _ => return None,
    };
    let hits = parse_hits(input)?;
    let hits: Vec<_> = hits.iter().collect();
    let mut output = Vec::new();
    export::write(&mut output, &hits, format).ok()?;
    Some(output)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hits_export(
    records: FavenioHitSlice,
    format: u8,
    output: *mut FavenioHitsBuffer,
) -> bool {
    if output.is_null() {
        return false;
    }
    let result = unsafe { records.bytes() }.and_then(|input| export_hits(input, format));
    let ok = result.is_some();
    unsafe { output.write(result.map_or_else(FavenioHitsBuffer::empty, FavenioHitsBuffer::new)) };
    ok
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hits_export_csv_batch(
    records: FavenioHitSlice,
    portable: bool,
    header: bool,
    output: *mut FavenioHitsBuffer,
) -> bool {
    if output.is_null() {
        return false;
    }
    let result = (|| {
        let hits = parse_hits(unsafe { records.bytes() }?)?;
        let hits: Vec<_> = hits.iter().collect();
        let mut output = Vec::new();
        export::write_csv(&mut output, &hits, portable, header).ok()?;
        Some(output)
    })();
    let ok = result.is_some();
    unsafe { output.write(result.map_or_else(FavenioHitsBuffer::empty, FavenioHitsBuffer::new)) };
    ok
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hit_csv_field(text: FavenioHitSlice) -> FavenioHitsBuffer {
    unsafe { text.text() }.map_or_else(FavenioHitsBuffer::empty, |text| {
        FavenioHitsBuffer::new(export::csv_field(text).into_bytes())
    })
}

#[repr(C)]
pub struct FavenioHitSortFields {
    primary: FavenioHitSlice,
    path: FavenioHitSlice,
    kind: FavenioHitSlice,
    line: i64,
    number: i64,
    seconds: f64,
}

#[no_mangle]
pub unsafe extern "C" fn favenio_hit_compare(
    left: FavenioHitSortFields,
    right: FavenioHitSortFields,
    primary_kind: u8,
    ascending: bool,
) -> i32 {
    let text_order = |left: &FavenioHitSlice, right: &FavenioHitSlice| {
        unsafe { left.text() }
            .zip(unsafe { right.text() })
            .map_or(Ordering::Equal, |(left, right)| {
                localized_compare(left, right, false)
            })
    };
    let primary = match primary_kind {
        0 => text_order(&left.primary, &right.primary),
        1 => left.number.cmp(&right.number),
        2 => left
            .seconds
            .partial_cmp(&right.seconds)
            .unwrap_or(Ordering::Equal),
        _ => return 0,
    };
    let order = if !primary.is_eq() {
        if ascending {
            primary
        } else {
            primary.reverse()
        }
    } else {
        text_order(&left.path, &right.path)
            .then_with(|| unsafe { left.kind.bytes() }.cmp(&unsafe { right.kind.bytes() }))
            .then_with(|| left.line.cmp(&right.line))
    };
    match order {
        Ordering::Less => -1,
        Ordering::Equal => 0,
        Ordering::Greater => 1,
    }
}

#[cfg(test)]
mod export_tests {
    use super::*;

    #[test]
    fn multiline_finder_record_has_one_jsonl_line_and_a_csv_row() {
        let records = br#"[{"type":"file","path":"/a","isDirectory":false,"size":3,"modified":1234.5,
          "finderMetadata":{
            "schemaVersion":1,
            "sourceGeneration":{"device":"1","inode":"2","size":"3","modifiedNS":"1234500000000","changedNS":"1234500000000"},
            "fields":{"finderTags":{"status":"absent"},"finderComment":{"status":"absent"}}
          }}]"#;
        let jsonl = String::from_utf8(export_hits(records, 2).unwrap()).unwrap();
        assert_eq!(jsonl.lines().count(), 1);
        assert!(Hit::parse(jsonl.trim_end())
            .unwrap()
            .finder_metadata
            .is_some());
        let csv = String::from_utf8(export_hits(records, 3).unwrap()).unwrap();
        assert_eq!(csv.lines().count(), 2);
        assert!(csv.lines().last().unwrap().starts_with("/a,"));
        assert!(export_hits(b"[{}]", 3).is_none());
    }
}
