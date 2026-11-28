use std::collections::HashSet;
use std::ffi::{c_char, c_int, c_void, CStr};
use std::ptr;
use std::slice;

type Parser = *mut c_void;
type Context = *mut c_void;
type Start = unsafe extern "C" fn(Context, *const c_char, *const *const c_char);
type End = unsafe extern "C" fn(Context, *const c_char);
type Text = unsafe extern "C" fn(Context, *const c_char, c_int);
type Doctype = unsafe extern "C" fn(Context, *const c_char, *const c_char, *const c_char, c_int);

/// Schmale Schnittstelle zum installierten Expat. Python hält die Bibliothek
/// offen. Der native Leser verarbeitet jeweils dieselben 8-KiB-Portionen.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Expat {
    create: unsafe extern "C" fn(*const c_char, c_char) -> Parser,
    free: unsafe extern "C" fn(Parser),
    set_user: unsafe extern "C" fn(Parser, Context),
    set_element: unsafe extern "C" fn(Parser, Start, End),
    set_text: unsafe extern "C" fn(Parser, Text),
    set_doctype: unsafe extern "C" fn(Parser, Doctype),
    parse: unsafe extern "C" fn(Parser, *const u8, c_int, c_int) -> c_int,
    stop: unsafe extern "C" fn(Parser, u8) -> c_int,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Tag {
    Worksheet,
    SheetData,
    Row,
    Cell,
    Formula,
    Value,
    Inline,
    Run,
    Text,
    Other,
}

fn tag(name: &[u8]) -> Tag {
    let local = name
        .strip_prefix(b"http://schemas.openxmlformats.org/spreadsheetml/2006/main}")
        .or_else(|| name.strip_prefix(b"http://purl.oclc.org/ooxml/spreadsheetml/main}"));
    match local {
        Some(b"worksheet") => Tag::Worksheet,
        Some(b"sheetData") => Tag::SheetData,
        Some(b"row") => Tag::Row,
        Some(b"c") => Tag::Cell,
        Some(b"f") => Tag::Formula,
        Some(b"v") => Tag::Value,
        Some(b"is") => Tag::Inline,
        Some(b"r") => Tag::Run,
        Some(b"t") => Tag::Text,
        _ => Tag::Other,
    }
}

unsafe fn attribute<'a>(mut attributes: *const *const c_char, key: &[u8]) -> Option<&'a [u8]> {
    while !unsafe { *attributes }.is_null() {
        if unsafe { CStr::from_ptr(*attributes) }.to_bytes() == key {
            return Some(unsafe { CStr::from_ptr(*attributes.add(1)) }.to_bytes());
        }
        attributes = unsafe { attributes.add(2) };
    }
    None
}

fn row_number(value: &[u8]) -> Option<u32> {
    if value.is_empty() || value.len() > 7 || value[0] == b'0' {
        return None;
    }
    let mut row = 0;
    for &digit in value {
        if !digit.is_ascii_digit() {
            return None;
        }
        row = row * 10 + u32::from(digit - b'0');
    }
    (row <= 1048576).then_some(row)
}

fn cell_address(value: &[u8]) -> Option<(u32, u32)> {
    let mut column = 0;
    let mut letters = 0;
    for &byte in value.iter().take_while(|byte| byte.is_ascii_uppercase()) {
        letters += 1;
        if letters > 3 {
            return None;
        }
        column = column * 26 + u32::from(byte - b'A' + 1);
    }
    if letters == 0 || column > 16384 {
        return None;
    }
    Some((row_number(&value[letters..])?, column))
}

#[derive(Clone, Copy)]
#[repr(i32)]
enum Issue {
    Damaged = 1,
    Limit = 2,
}

struct Cell {
    address: Vec<u8>,
    kind: Vec<u8>,
    formula: bool,
    value: Option<Vec<u8>>,
    inline: Option<Vec<u8>>,
    size: usize,
}

impl Cell {
    fn append_record(self, output: &mut Vec<u8>) {
        output.push(u8::from(self.formula));
        let values = [Some(self.address), Some(self.kind), self.value, self.inline];
        for value in &values {
            let size = value.as_ref().map_or(u32::MAX, |bytes| bytes.len() as u32);
            output.extend_from_slice(&size.to_le_bytes());
        }
        for bytes in values.into_iter().flatten() {
            output.extend(bytes);
        }
    }
}

pub struct Worksheet {
    api: Expat,
    parser: Parser,
    stack: Vec<Tag>,
    seen: HashSet<u64>,
    sheet_data: bool,
    row: Option<u32>,
    cell: Option<Cell>,
    cells: usize,
    max_depth: usize,
    max_cells: usize,
    max_value: usize,
    output: Vec<u8>,
    issue: Option<Issue>,
}

impl Worksheet {
    unsafe fn start(&mut self, name: &[u8], attributes: *const *const c_char) -> Result<(), Issue> {
        use Tag::*;
        let current = tag(name);
        self.stack.push(current);
        if self.stack.len() > self.max_depth {
            return Err(Issue::Limit);
        }
        match self.stack.as_slice() {
            [root] if *root != Worksheet => return Err(Issue::Damaged),
            [Worksheet, SheetData] => {
                if self.sheet_data {
                    return Err(Issue::Damaged);
                }
                self.sheet_data = true;
            }
            [Worksheet, SheetData, Row] => {
                self.row = match unsafe { attribute(attributes, b"r") } {
                    Some(raw) => Some(row_number(raw).ok_or(Issue::Damaged)?),
                    None => None,
                };
            }
            [Worksheet, SheetData, Row, Cell] => {
                self.cells += 1;
                if self.cells > self.max_cells {
                    return Err(Issue::Limit);
                }
                let address = unsafe { attribute(attributes, b"r") }.ok_or(Issue::Damaged)?;
                let (row, column) = cell_address(address).ok_or(Issue::Damaged)?;
                if self.row.is_some_and(|expected| expected != row)
                    || !self
                        .seen
                        .insert((u64::from(row) - 1) * 16384 + u64::from(column) - 1)
                {
                    return Err(Issue::Damaged);
                }
                let kind = unsafe { attribute(attributes, b"t") }.unwrap_or(b"n");
                self.cell = Some(crate::xlsx::Cell {
                    address: address.to_vec(),
                    kind: kind.to_vec(),
                    formula: false,
                    value: None,
                    inline: None,
                    size: 0,
                });
            }
            _ if current == Cell => return Err(Issue::Damaged),
            [Worksheet, SheetData, Row, Cell, leaf] => {
                if let Some(cell) = &mut self.cell {
                    match leaf {
                        Formula if cell.formula => return Err(Issue::Damaged),
                        Formula => cell.formula = true,
                        Value if cell.value.is_some() => return Err(Issue::Damaged),
                        Value => cell.value = Some(Vec::new()),
                        Inline if cell.inline.is_some() => return Err(Issue::Damaged),
                        Inline => cell.inline = Some(Vec::new()),
                        _ => {}
                    }
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn text(&mut self, bytes: &[u8]) -> Result<(), Issue> {
        use Tag::*;
        let Some(cell) = &mut self.cell else {
            return Ok(());
        };
        let selected = match self.stack.as_slice() {
            [Worksheet, SheetData, Row, Cell, Value] => &mut cell.value,
            [Worksheet, SheetData, Row, Cell, Inline, Text]
            | [Worksheet, SheetData, Row, Cell, Inline, Run, Text] => &mut cell.inline,
            _ => return Ok(()),
        };
        if let Some(value) = selected {
            cell.size += bytes.len();
            if cell.size > self.max_value {
                return Err(Issue::Limit);
            }
            value.extend_from_slice(bytes);
        }
        Ok(())
    }

    fn reject(&mut self, issue: Issue) {
        self.issue = Some(issue);
        unsafe { (self.api.stop)(self.parser, 0) };
    }
}

unsafe extern "C" fn start(
    context: Context,
    name: *const c_char,
    attributes: *const *const c_char,
) {
    let sheet = unsafe { &mut *context.cast::<Worksheet>() };
    if sheet.issue.is_none() {
        let name = unsafe { CStr::from_ptr(name) }.to_bytes();
        if let Err(issue) = unsafe { sheet.start(name, attributes) } {
            sheet.reject(issue);
        }
    }
}

unsafe extern "C" fn end(context: Context, _: *const c_char) {
    let sheet = unsafe { &mut *context.cast::<crate::xlsx::Worksheet>() };
    use Tag::*;
    if sheet.issue.is_none() {
        if sheet.stack == [Worksheet, SheetData, Row, Cell] {
            if let Some(cell) = sheet.cell.take() {
                cell.append_record(&mut sheet.output);
            }
        }
        sheet.stack.pop();
    }
}

unsafe extern "C" fn text(context: Context, text: *const c_char, size: c_int) {
    let sheet = unsafe { &mut *context.cast::<Worksheet>() };
    if sheet.issue.is_none() {
        let text = unsafe { slice::from_raw_parts(text.cast::<u8>(), size as usize) };
        if let Err(issue) = sheet.text(text) {
            sheet.reject(issue);
        }
    }
}

unsafe extern "C" fn doctype(
    context: Context,
    _: *const c_char,
    _: *const c_char,
    _: *const c_char,
    _: c_int,
) {
    unsafe { &mut *context.cast::<Worksheet>() }.reject(Issue::Damaged);
}

#[repr(C)]
pub struct Batch {
    data: *const u8,
    size: usize,
    cells: usize,
}

/// # Safety
/// `api` zeigt auf die gültigen Expat-Einstiege. Sie bleiben bis zur Freigabe
/// des zurückgegebenen Lesers verfügbar.
#[no_mangle]
pub unsafe extern "C" fn favenio_xlsx_sheet_new_v1(
    api: *const Expat,
    max_depth: usize,
    max_cells: usize,
    max_value: usize,
) -> *mut Worksheet {
    let api = unsafe { *api };
    let parser = unsafe { (api.create)(ptr::null(), b'}' as c_char) };
    if parser.is_null() {
        return ptr::null_mut();
    }
    let sheet = Box::into_raw(Box::new(Worksheet {
        api,
        parser,
        stack: Vec::new(),
        seen: HashSet::new(),
        sheet_data: false,
        row: None,
        cell: None,
        cells: 0,
        max_depth,
        max_cells,
        max_value,
        output: Vec::new(),
        issue: None,
    }));
    unsafe {
        (api.set_user)(parser, sheet.cast());
        (api.set_element)(parser, start, end);
        (api.set_text)(parser, text);
        (api.set_doctype)(parser, doctype);
    }
    sheet
}

/// # Safety
/// `sheet` ist der lebende Leser. `data` gilt für `size` Bytes und `batch` ist
/// schreibbar. Die Ausgabe gehört dem Leser bis zum nächsten Aufruf.
#[no_mangle]
pub unsafe extern "C" fn favenio_xlsx_sheet_read_v1(
    sheet: *mut Worksheet,
    data: *const u8,
    size: c_int,
    final_chunk: c_int,
    batch: *mut Batch,
) -> c_int {
    // Expat ruft die Rust-Handler synchron zurück. Während Parse gibt es
    // hier keine Referenz, die mit dem Zugriff eines Handlers aliasiert.
    let (parse, parser) = unsafe {
        (*sheet).output.clear();
        ((*sheet).api.parse, (*sheet).parser)
    };
    let parsed = unsafe { parse(parser, data, size, final_chunk) };
    let sheet = unsafe { &mut *sheet };
    unsafe {
        *batch = Batch {
            data: sheet.output.as_ptr(),
            size: sheet.output.len(),
            cells: sheet.cells,
        };
    }
    if let Some(issue) = sheet.issue {
        return issue as c_int;
    }
    if parsed == 0 || (final_chunk != 0 && !sheet.sheet_data) {
        return Issue::Damaged as c_int;
    }
    0
}

/// # Safety
/// `sheet` ist der lebende Leser und wird genau einmal freigegeben.
#[no_mangle]
pub unsafe extern "C" fn favenio_xlsx_sheet_free_v1(sheet: *mut Worksheet) {
    let sheet = unsafe { Box::from_raw(sheet) };
    unsafe { (sheet.api.free)(sheet.parser) };
}
