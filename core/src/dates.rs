use crate::configuration::SearchConfiguration;
use crate::criteria;
use serde::de::{self, Deserialize, Deserializer, MapAccess, SeqAccess, Visitor};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, HashSet};
use std::fmt;
use std::time::{SystemTime, UNIX_EPOCH};

pub const MAXIMUM_BYTES: usize = 65_536;
const PRESETS: [&str; 3] = ["today", "last7CalendarDays", "thisMonth"];

const DUPLICATE_KEY_MARKER: &str = "duplicate JSON field";

struct UniqueKeys;

impl<'de> Deserialize<'de> for UniqueKeys {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        deserializer.deserialize_any(UniqueKeysVisitor)
    }
}

struct UniqueKeysVisitor;

impl<'de> Visitor<'de> for UniqueKeysVisitor {
    type Value = UniqueKeys;

    fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("a JSON value without duplicate fields")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut access: A) -> Result<Self::Value, A::Error> {
        let mut names = HashSet::new();
        while let Some(key) = access.next_key::<String>()? {
            if !names.insert(key) {
                return Err(de::Error::custom(DUPLICATE_KEY_MARKER));
            }
            access.next_value::<UniqueKeys>()?;
        }
        Ok(UniqueKeys)
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut access: A) -> Result<Self::Value, A::Error> {
        while access.next_element::<UniqueKeys>()?.is_some() {}
        Ok(UniqueKeys)
    }

    fn visit_bool<E: de::Error>(self, _: bool) -> Result<Self::Value, E> {
        Ok(UniqueKeys)
    }

    fn visit_i64<E: de::Error>(self, _: i64) -> Result<Self::Value, E> {
        Ok(UniqueKeys)
    }

    fn visit_u64<E: de::Error>(self, _: u64) -> Result<Self::Value, E> {
        Ok(UniqueKeys)
    }

    fn visit_f64<E: de::Error>(self, _: f64) -> Result<Self::Value, E> {
        Ok(UniqueKeys)
    }

    fn visit_str<E: de::Error>(self, _: &str) -> Result<Self::Value, E> {
        Ok(UniqueKeys)
    }

    fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
        Ok(UniqueKeys)
    }
}

pub fn has_duplicate_keys(data: &[u8]) -> bool {
    let result = serde_json::from_slice::<UniqueKeys>(data);
    result.is_err_and(|error| error.to_string().starts_with(DUPLICATE_KEY_MARKER))
}

pub fn integer(value: &Value) -> Option<i64> {
    let n = value.as_f64()?;
    (n.fract() == 0.0 && n.abs() < i64::MAX as f64).then_some(n as i64)
}

fn fields(value: &Value, required: &[&str], optional: &[&str]) -> bool {
    value.as_object().is_some_and(|object| {
        required.iter().all(|k| object.contains_key(*k))
            && object
                .keys()
                .all(|k| required.contains(&k.as_str()) || optional.contains(&k.as_str()))
    })
}

fn digits(text: &[u8]) -> Option<u32> {
    text.iter().try_fold(0, |n, &digit| {
        if digit.is_ascii_digit() {
            Some(n * 10 + u32::from(digit - b'0'))
        } else {
            None
        }
    })
}

fn wall_minute(text: &[u8]) -> bool {
    matches!(
        text,
        [_, _, _, _, b'-', _, _, b'-', _, _, b'T', _, _, b':', _, _]
    ) && [0..4, 5..7, 8..10, 11..13, 14..16]
        .into_iter()
        .all(|part| digits(&text[part]).is_some())
}

fn iso_parts(text: &str) -> Option<(&[u8], i32)> {
    let bytes = text.as_bytes();
    if !(17..=32).contains(&bytes.len()) || !wall_minute(&bytes[..16]) {
        return None;
    }
    let zone_start = if bytes.last() == Some(&b'Z') {
        bytes.len() - 1
    } else {
        bytes.len().checked_sub(6)?
    };
    if zone_start < 16 {
        return None;
    }
    let offset = match &bytes[zone_start..] {
        [b'Z'] => 0,
        [sign @ (b'+' | b'-'), hour @ .., b':', a, b] if hour.len() == 2 => {
            let hours = digits(hour)?;
            let minutes = digits(&[*a, *b])?;
            if hours > 23 || minutes > 59 {
                return None;
            }
            let offset = ((hours * 60 + minutes) * 60) as i32;
            if *sign == b'-' {
                -offset
            } else {
                offset
            }
        }
        _ => return None,
    };
    match &bytes[16..zone_start] {
        [] | [b':', b'0'..=b'9', b'0'..=b'9'] => {}
        [b':', b'0'..=b'9', b'0'..=b'9', b'.', fraction @ ..]
            if (1..=6).contains(&fraction.len()) && digits(fraction).is_some() => {}
        _ => return None,
    }
    Some((&bytes[..zone_start], offset))
}

pub fn is_iso(text: &str) -> bool {
    iso_parts(text).is_some()
}

fn zone_is_valid(question: &Value) -> bool {
    question["timeZone"]
        .as_str()
        .is_some_and(|zone| !zone.is_empty() && zone.len() <= 128 && !zone.contains('\0'))
}

pub(crate) fn valid_range(value: &Value) -> bool {
    if !zone_is_valid(value) {
        return false;
    }
    match value["kind"].as_str() {
        Some("relative") => {
            fields(value, &["kind", "timeZone", "preset"], &[])
                && value["preset"]
                    .as_str()
                    .is_some_and(|preset| PRESETS.contains(&preset))
        }
        Some("fixed") => {
            fields(value, &["kind", "timeZone", "lower", "upper"], &[])
                && ["lower", "upper"]
                    .iter()
                    .all(|key| value[*key].as_str().is_some_and(is_iso))
        }
        _ => false,
    }
}

pub fn ranges(text: &str) -> Option<Map<String, Value>> {
    if text.len() > MAXIMUM_BYTES || has_duplicate_keys(text.as_bytes()) {
        return None;
    }
    let object = serde_json::from_str::<Value>(text).ok()?;
    if !fields(&object, &["schemaVersion", "ranges"], &[])
        || integer(&object["schemaVersion"]) != Some(1)
    {
        return None;
    }
    let ranges = object["ranges"].as_object()?;
    (!ranges.is_empty()
        && ranges.iter().all(|(name, value)| {
            ["created", "modified"].contains(&name.as_str()) && valid_range(value)
        }))
    .then(|| ranges.clone())
}

// Kalenderregeln und IANA-Zonen löst der Suchkern auf. Hier werden nur die
// bereits gelieferten Zeitpunkte und ihre Genauigkeit gegengeprüft.
fn instant(value: &Value) -> Option<(f64, f64)> {
    let (text, offset) = iso_parts(value.as_str()?)?;
    let year = digits(&text[0..4])? as i32;
    let month = digits(&text[5..7])? as i32;
    let day = digits(&text[8..10])? as i32;
    let hour = digits(&text[11..13])? as i32;
    let minute = digits(&text[14..16])? as i32;
    let second = if text.len() >= 19 {
        digits(&text[17..19])? as i32
    } else {
        0
    };
    if !(1..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || hour >= 24
        || minute >= 60
        || second >= 60
    {
        return None;
    }
    // timegm normalisiert ungültige Kalenderdaten. Der Rückvergleich lehnt sie ab.
    let mut broken: libc::tm = unsafe { std::mem::zeroed() };
    broken.tm_year = year - 1900;
    broken.tm_mon = month - 1;
    broken.tm_mday = day;
    broken.tm_hour = hour;
    broken.tm_min = minute;
    broken.tm_sec = second;
    let whole = unsafe { libc::timegm(&mut broken) };
    if (
        broken.tm_year,
        broken.tm_mon,
        broken.tm_mday,
        broken.tm_hour,
        broken.tm_min,
        broken.tm_sec,
    ) != (year - 1900, month - 1, day, hour, minute, second)
    {
        return None;
    }
    let (fraction, precision) = match text.len() {
        16 => (0.0, 60.0),
        19 => (0.0, 1.0),
        _ => {
            let digits = &text[20..];
            (
                f64::from(self::digits(digits)?) / 10f64.powi(digits.len() as i32),
                0.0,
            )
        }
    };
    Some((whole as f64 - f64::from(offset) + fraction, precision))
}

fn same_instant(actual: f64, expected: f64) -> bool {
    fn ulp(value: f64) -> f64 {
        let magnitude = value.abs();
        if magnitude == f64::MAX {
            magnitude - magnitude.next_down()
        } else {
            magnitude.next_up() - magnitude
        }
    }
    (actual - expected).abs() <= ulp(actual).max(ulp(expected))
}

fn valid_calendar_question(value: &Value) -> bool {
    let folds = ["fold", "fromFold", "toFold"];
    value["kind"] == "calendar"
        && zone_is_valid(value)
        && fields(value, &["kind", "timeZone", "fromLocal", "toLocal"], &folds)
        && (value.get("fold").is_none()
            || (value.get("fromFold").is_none() && value.get("toFold").is_none()))
        && ["fromLocal", "toLocal"].iter().all(|key| {
            value[*key].as_str().is_some_and(|text| {
                let text = text.as_bytes();
                text.len() == 19
                    && wall_minute(&text[..16])
                    && text[16] == b':'
                    && digits(&text[17..]).is_some()
            })
        })
        && folds.iter().all(|key| {
            value
                .get(*key)
                .is_none_or(|value| matches!(integer(value), Some(0 | 1)))
        })
}

pub fn resolution(value: &Value) -> Option<Value> {
    if !fields(
        value,
        &[
            "schemaVersion",
            "referenceTime",
            "referenceInput",
            "referenceISO",
            "entries",
        ],
        &[],
    ) || integer(&value["schemaVersion"]) != Some(1)
    {
        return None;
    }
    let reference = value["referenceTime"].as_f64();
    if let Some(reference) = reference {
        if !same_instant(reference, instant(&value["referenceInput"])?.0)
            || !same_instant(reference, instant(&value["referenceISO"])?.0)
        {
            return None;
        }
    } else if !["referenceTime", "referenceInput", "referenceISO"]
        .iter()
        .all(|key| value[*key].is_null())
    {
        return None;
    }
    let entries = value["entries"].as_array()?;
    if !(1..=130).contains(&entries.len()) {
        return None;
    }
    let mut ids = HashSet::new();
    for entry in entries {
        if !fields(
            entry,
            &[
                "id",
                "question",
                "lowerISO",
                "upperISO",
                "lowerEpoch",
                "upperEpoch",
                "upperExclusiveISO",
            ],
            &[],
        ) {
            return None;
        }
        let id = entry["id"].as_str()?;
        let question = &entry["question"];
        if id.is_empty()
            || id.len() > 80
            || !ids.insert(id)
            || (!valid_range(question) && !valid_calendar_question(question))
        {
            return None;
        }
        let lower = entry["lowerEpoch"].as_f64()?;
        let upper = entry["upperEpoch"].as_f64()?;
        let (low, _) = instant(&entry["lowerISO"])?;
        let (high, precision) = instant(&entry["upperISO"])?;
        if lower > upper || !same_instant(lower, low) {
            return None;
        }
        if precision == 0.0 {
            if !entry["upperExclusiveISO"].is_null() || !same_instant(upper, high) {
                return None;
            }
        } else {
            let (end, _) = instant(&entry["upperExclusiveISO"])?;
            if end != high + precision || upper != end.next_down() {
                return None;
            }
        }
        match question["kind"].as_str()? {
            "relative" if reference.is_none() => return None,
            "fixed"
                if question["lower"] != entry["lowerISO"]
                    || question["upper"] != entry["upperISO"] =>
            {
                return None
            }
            _ => {}
        }
    }
    (serde_json::to_vec(value).ok()?.len() <= MAXIMUM_BYTES).then(|| value.clone())
}

pub fn bound(value: &Value, configuration: &SearchConfiguration) -> bool {
    let Some(reference) = configuration.date_reference_time.as_deref() else {
        return false;
    };
    if value["referenceInput"].as_str() != Some(reference) {
        return false;
    }
    let Some(resolution) = resolution(value) else {
        return false;
    };
    let entries = resolution["entries"]
        .as_array()
        .expect("validated proof list");
    let mut expected: BTreeMap<String, Value> =
        configuration.date_ranges.clone().into_iter().collect();
    expected.extend(criteria::date_questions(
        configuration.criteria_json.as_deref(),
    ));
    entries.len() == expected.len()
        && entries.iter().all(|entry| {
            entry["id"].as_str().and_then(|id| expected.get(id)) == Some(&entry["question"])
        })
}

pub fn reference_now() -> String {
    let elapsed = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("system time after 1970");
    let seconds = elapsed.as_secs() as libc::time_t;
    let mut broken: libc::tm = unsafe { std::mem::zeroed() };
    let converted = unsafe { libc::gmtime_r(&seconds, &mut broken) };
    assert!(
        !converted.is_null(),
        "system time within valid calendar range"
    );
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z",
        broken.tm_year + 1900,
        broken.tm_mon + 1,
        broken.tm_mday,
        broken.tm_hour,
        broken.tm_min,
        broken.tm_sec,
        elapsed.subsec_millis()
    )
}
