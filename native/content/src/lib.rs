mod xlsx;

use memchr::{memchr2_iter, memchr3, memchr3_iter, memchr_iter, memmem};
use std::slice;

fn find(text: &[u8], needle: &[u8], fold: bool, anchor: usize) -> Option<usize> {
    if !fold {
        return memmem::find(text, needle);
    }
    let byte = needle[anchor];
    for (index, start) in
        memchr2_iter(byte, byte.to_ascii_uppercase(), text.get(anchor..)?).enumerate()
    {
        if index == 32 {
            // Keep the work linear when the anchor is common and candidates nearly match.
            return memmem::find(&text[start..].to_ascii_lowercase(), needle)
                .map(|position| start + position);
        }
        if text
            .get(start..start + needle.len())
            .is_some_and(|candidate| candidate.eq_ignore_ascii_case(needle))
        {
            return Some(start);
        }
    }
    None
}

fn standard_lines(text: &[u8]) -> bool {
    memchr3(0x0b, 0x0c, 0x1c, text).is_none()
        && !memchr3_iter(0x1d, 0x1e, b'\r', text)
            .any(|index| text[index] != b'\r' || text.get(index + 1) != Some(&b'\n'))
}

fn line_position(lines: usize, position: Option<usize>) -> u64 {
    (lines as u64) << 32 | position.map_or(0, |position| position as u64 + 1)
}

fn search_lines(text: &[u8], end: usize, needle: &[u8], fold: bool, anchor: usize) -> u64 {
    if !standard_lines(text) {
        return u64::MAX;
    }
    let found = find(&text[..end], needle, fold, anchor);
    let lines = memchr_iter(b'\n', &text[..found.unwrap_or(end)]).count();
    line_position(lines, found)
}

/// # Safety
/// Both pointers must be valid for their lengths during the call. The needle
/// is nonempty ASCII, lowercase when folding, and `anchor` indexes it.
#[no_mangle]
pub unsafe extern "C" fn favenio_ascii_contains_v1(
    text: *const u8,
    size: usize,
    needle: *const u8,
    needle_size: usize,
    fold: bool,
    anchor: usize,
) -> bool {
    let text = unsafe { slice::from_raw_parts(text, size) };
    let needle = unsafe { slice::from_raw_parts(needle, needle_size) };
    find(text, needle, fold, anchor).is_some()
}

/// Counts complete lines if no literal occurs, or lines preceding the first
/// match. The low half stores the byte offset plus one (zero means no match).
/// An all-ones result delegates other line separators to the shared reader.
///
/// # Safety
/// The pointer and needle requirements of `favenio_ascii_contains_v1` apply.
/// The text is ASCII, `end` is within it, and lengths fit below `u32::MAX`.
#[no_mangle]
pub unsafe extern "C" fn favenio_ascii_lines_v1(
    text: *const u8,
    size: usize,
    needle: *const u8,
    needle_size: usize,
    fold: bool,
    anchor: usize,
    end: usize,
) -> u64 {
    let text = unsafe { slice::from_raw_parts(text, size) };
    let needle = unsafe { slice::from_raw_parts(needle, needle_size) };
    search_lines(text, end, needle, fold, anchor)
}

/// # Safety
/// Wie `favenio_ascii_lines_v1`. Der Text darf beliebige Bytes enthalten.
#[no_mangle]
pub unsafe extern "C" fn favenio_archive_ascii_lines_v1(
    text: *const u8,
    size: usize,
    needle: *const u8,
    needle_size: usize,
    fold: bool,
    anchor: usize,
    end: usize,
) -> u64 {
    let text = unsafe { slice::from_raw_parts(text, size) };
    let needle = unsafe { slice::from_raw_parts(needle, needle_size) };
    if !text.is_ascii() {
        return u64::MAX;
    }
    let text = if end < size {
        text.strip_suffix(b"\r").unwrap_or(text)
    } else {
        text
    };
    search_lines(text, end, needle, fold, anchor)
}

#[repr(C)]
pub struct Needle {
    text: *const u8,
    size: usize,
    anchor: usize,
}

/// Liefert die Anzahl vollständiger Zeilen und je aktivem Suchtext die erste
/// Position im selben Format wie `favenio_ascii_lines_v1`. Andere Trenner
/// geben -1 zurück. Mehrere Treffer werden in einem Durchlauf gezählt.
///
/// # Safety
/// Die Textgrenzen aus `favenio_ascii_lines_v1` gelten. `count` ist höchstens
/// 32. `needles` und `positions` sind für `count` Einträge gültig und
/// disjunkt. Jeder aktive Suchtext erfüllt die Regeln von `find`.
#[no_mangle]
pub unsafe extern "C" fn favenio_ascii_many_v1(
    text: *const u8,
    size: usize,
    end: usize,
    needles: *const Needle,
    positions: *mut u64,
    count: usize,
    fold: bool,
    active: u32,
) -> i64 {
    let text = unsafe { slice::from_raw_parts(text, size) };
    if !standard_lines(text) {
        return -1;
    }
    let needles = unsafe { slice::from_raw_parts(needles, count) };
    let positions = unsafe { slice::from_raw_parts_mut(positions, count) };
    positions.fill(0);
    let mut hits = [(0, 0); 32];
    let mut found = 0;
    for (index, needle) in needles.iter().enumerate() {
        if active & (1 << index) != 0 {
            let pattern = unsafe { slice::from_raw_parts(needle.text, needle.size) };
            if let Some(position) = find(&text[..end], pattern, fold, needle.anchor) {
                hits[found] = (position, index);
                found += 1;
            }
        }
    }
    hits[..found].sort_unstable();
    let mut lines = 0;
    let mut start = 0;
    for &(position, index) in &hits[..found] {
        lines += memchr_iter(b'\n', &text[start..position]).count();
        positions[index] = line_position(lines, Some(position));
        start = position;
    }
    (lines + memchr_iter(b'\n', &text[start..end]).count()) as i64
}
