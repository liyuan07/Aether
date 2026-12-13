// Copyright (C) 2026 Li Yuan. SPDX-License-Identifier: GPL-3.0-or-later
use crate::abi::Bytes;
use crate::storage::{self, Buffer};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::collections::{BTreeMap, HashSet};
use std::io::Read;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileField {
    pub id: String,
    pub label: String,
    pub value: String,
    pub precision: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileEntry {
    pub id: String,
    pub title: String,
    pub fields: Vec<ProfileField>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileSection {
    pub id: String,
    pub title: String,
    pub entries: Vec<ProfileEntry>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProfileDocument {
    pub version: i64,
    pub sections: Vec<ProfileSection>,
}

#[derive(Clone, Debug, Deserialize)]
struct NewProfileField {
    label: String,
    value: String,
    precision: Option<String>,
}

#[derive(Clone, Debug, Deserialize)]
struct ProfileOperation {
    action: String,
    #[serde(rename = "sectionID")]
    section_id: Option<String>,
    #[serde(rename = "entryID")]
    entry_id: Option<String>,
    #[serde(rename = "fieldID")]
    field_id: Option<String>,
    title: Option<String>,
    label: Option<String>,
    value: Option<String>,
    precision: Option<String>,
    fields: Option<Vec<NewProfileField>>,
}

#[derive(Clone, Debug, Deserialize)]
struct ProfileAIReply {
    question: Option<String>,
    #[allow(dead_code)]
    summary: String,
    operations: Option<Vec<ProfileOperation>>,
}

fn new_uuid_v4() -> String {
    let mut b = [0u8; 16];
    if let Ok(mut f) = std::fs::File::open("/dev/urandom") {
        let _ = f.read_exact(&mut b);
    }
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    format!(
        "{:02X}{:02X}{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}-{:02X}{:02X}{:02X}{:02X}{:02X}{:02X}",
        b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
    )
}

fn is_valid_gregorian(year: i32, month: i32, day: i32) -> bool {
    if !(1..=9999).contains(&year) || !(1..=12).contains(&month) {
        return false;
    }
    let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
    let max_day = match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if leap {
                29
            } else {
                28
            }
        }
        _ => return false,
    };
    (1..=max_day).contains(&day)
}

fn validate_date_value(precision: &str, value: &str, label: &str) -> Result<(), String> {
    let format = match precision {
        "年" => "yyyy",
        "月" => "yyyy-MM",
        "日" => "yyyy-MM-dd",
        _ => return Err("日期精度无效。".into()),
    };
    let bytes = value.as_bytes();
    let valid = match precision {
        "年" => {
            bytes.len() == 4
                && bytes.iter().all(|b| b.is_ascii_digit())
                && value.parse::<i32>().is_ok_and(|y| (1..=9999).contains(&y))
        }
        "月" => {
            bytes.len() == 7
                && bytes[4] == b'-'
                && bytes[0..4].iter().all(|b| b.is_ascii_digit())
                && bytes[5..7].iter().all(|b| b.is_ascii_digit())
                && value[0..4]
                    .parse::<i32>()
                    .is_ok_and(|y| (1..=9999).contains(&y))
                && value[5..7]
                    .parse::<i32>()
                    .is_ok_and(|m| (1..=12).contains(&m))
        }
        "日" => {
            bytes.len() == 10
                && bytes[4] == b'-'
                && bytes[7] == b'-'
                && bytes[0..4].iter().all(|b| b.is_ascii_digit())
                && bytes[5..7].iter().all(|b| b.is_ascii_digit())
                && bytes[8..10].iter().all(|b| b.is_ascii_digit())
                && match (
                    value[0..4].parse::<i32>(),
                    value[5..7].parse::<i32>(),
                    value[8..10].parse::<i32>(),
                ) {
                    (Ok(y), Ok(m), Ok(d)) => is_valid_gregorian(y, m, d),
                    _ => false,
                }
        }
        _ => false,
    };
    if !valid {
        return Err(format!(
            "日期“{label}”须采用 {format} 格式；至今等文字请选择文本。"
        ));
    }
    Ok(())
}

fn validate_document(doc: &ProfileDocument) -> Result<(), String> {
    if doc.version != 1 {
        return Err("资料版本较新，请更新 Aether；原文件已保留。".into());
    }
    let mut ids = HashSet::new();
    for s in &doc.sections {
        if !ids.insert(s.id.as_str()) {
            return Err("资料包含重复标识。".into());
        }
        for e in &s.entries {
            if !ids.insert(e.id.as_str()) {
                return Err("资料包含重复标识。".into());
            }
            for f in &e.fields {
                if !ids.insert(f.id.as_str()) {
                    return Err("资料包含重复标识。".into());
                }
                if f.precision != "文本" && !f.value.is_empty() {
                    validate_date_value(&f.precision, &f.value, &f.label)?;
                }
            }
        }
    }
    Ok(())
}

fn precision_rank(p: &str) -> u8 {
    match p {
        "年" => 1,
        "月" => 2,
        "日" => 3,
        _ => 0,
    }
}

fn value_to_string(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

fn infer_date_precision(value: &str) -> &'static str {
    let parts: Vec<&str> = value.split('-').collect();
    let is_date = !parts.is_empty()
        && parts.len() <= 3
        && parts[0].len() == 4
        && parts
            .iter()
            .all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_digit()));
    if !is_date {
        return "文本";
    }
    match parts.len() {
        1 => "年",
        2 => "月",
        3 => "日",
        _ => "文本",
    }
}

fn parse_ojaf_entry(raw: &Map<String, Value>, fallback_title: &str) -> ProfileEntry {
    let mut fields = Vec::new();
    if let Some(Value::Object(values)) = raw.get("values") {
        let mut keys: Vec<&String> = values.keys().collect();
        keys.sort();
        for key in keys {
            let value = values.get(key).map(value_to_string).unwrap_or_default();
            let precision = infer_date_precision(&value).to_owned();
            fields.push(ProfileField {
                id: new_uuid_v4(),
                label: key.clone(),
                value,
                precision,
            });
        }
    }
    if let Some(Value::Array(custom)) = raw.get("custom") {
        for item in custom {
            if let Some(obj) = item.as_object() {
                let label = obj
                    .get("label")
                    .and_then(|v| v.as_str())
                    .unwrap_or("自定义字段")
                    .to_owned();
                let value = obj
                    .get("value")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_owned();
                fields.push(ProfileField {
                    id: new_uuid_v4(),
                    label,
                    value,
                    precision: "文本".into(),
                });
            }
        }
    }
    let title = raw
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or(fallback_title)
        .to_owned();
    ProfileEntry {
        id: new_uuid_v4(),
        title,
        fields,
    }
}

fn import_document(bytes: &[u8]) -> Result<ProfileDocument, String> {
    if let Ok(native) = serde_json::from_slice::<ProfileDocument>(bytes) {
        if native.version == 1 {
            return Ok(native);
        }
    }
    let root: Value = serde_json::from_slice(bytes)
        .map_err(|_| "无法识别资料格式，请选择 Aether 或 OpenJobAutofill JSON。".to_owned())?;
    let Some(root_obj) = root.as_object() else {
        return Err("无法识别资料格式，请选择 Aether 或 OpenJobAutofill JSON。".into());
    };
    let profile = root_obj
        .get("profileV2")
        .and_then(|v| v.as_object())
        .or_else(|| root_obj.contains_key("sections").then_some(root_obj));
    let Some(profile_obj) = profile else {
        return Err("无法识别资料格式，请选择 Aether 或 OpenJobAutofill JSON。".into());
    };
    let Some(sections_obj) = profile_obj.get("sections").and_then(|v| v.as_object()) else {
        return Err("无法识别资料格式，请选择 Aether 或 OpenJobAutofill JSON。".into());
    };

    const ORDER: &[&str] = &[
        "basic",
        "intention",
        "education",
        "internship",
        "work",
        "performance",
        "project",
        "student",
        "awards",
        "language",
        "computer",
        "certificates",
        "family",
        "training",
        "papers",
        "patent",
        "self",
        "declarations",
        "other",
    ];
    let mut keys: Vec<String> = ORDER
        .iter()
        .filter(|&&k| sections_obj.contains_key(k))
        .map(|&k| k.to_owned())
        .collect();
    let mut extra: Vec<String> = sections_obj
        .keys()
        .filter(|k| !ORDER.contains(&k.as_str()))
        .cloned()
        .collect();
    extra.sort();
    keys.extend(extra);

    let mut result = Vec::new();
    for key in keys {
        let Some(raw) = sections_obj.get(&key).and_then(|v| v.as_object()) else {
            continue;
        };
        let title = raw
            .get("title")
            .and_then(|v| v.as_str())
            .unwrap_or(&key)
            .to_owned();
        let entries = if let Some(Value::Array(items)) = raw.get("items") {
            items
                .iter()
                .enumerate()
                .filter_map(|(idx, item)| {
                    item.as_object()
                        .map(|o| parse_ojaf_entry(o, &format!("条目 {}", idx + 1)))
                })
                .collect()
        } else {
            vec![parse_ojaf_entry(raw, &title)]
        };
        result.push(ProfileSection {
            id: new_uuid_v4(),
            title,
            entries,
        });
    }
    if let Some(Value::Array(custom_sections)) = profile_obj.get("customSections") {
        for item in custom_sections {
            let Some(raw) = item.as_object() else {
                continue;
            };
            let title = raw
                .get("title")
                .and_then(|v| v.as_str())
                .unwrap_or("自定义分类")
                .to_owned();
            let entries = if let Some(Value::Array(items)) = raw.get("items") {
                items
                    .iter()
                    .filter_map(|i| i.as_object().map(|o| parse_ojaf_entry(o, &title)))
                    .collect()
            } else {
                vec![parse_ojaf_entry(raw, &title)]
            };
            result.push(ProfileSection {
                id: new_uuid_v4(),
                title,
                entries,
            });
        }
    }
    Ok(ProfileDocument {
        version: 1,
        sections: result,
    })
}

fn merge_dates(
    mut base: ProfileDocument,
    source: ProfileDocument,
) -> Result<ProfileDocument, String> {
    validate_document(&source)?;
    for section in &source.sections {
        let matched_sections: Vec<usize> = base
            .sections
            .iter()
            .enumerate()
            .filter_map(|(i, s)| (s.title == section.title).then_some(i))
            .collect();
        if matched_sections.len() != 1 {
            continue;
        }
        let s_idx = matched_sections[0];
        for entry in &section.entries {
            let matched_entries: Vec<usize> = base.sections[s_idx]
                .entries
                .iter()
                .enumerate()
                .filter_map(|(i, e)| (e.title == entry.title).then_some(i))
                .collect();
            if matched_entries.len() != 1 {
                continue;
            }
            let e_idx = matched_entries[0];
            for field in &entry.fields {
                if field.precision == "文本" || field.value.is_empty() {
                    continue;
                }
                let matched_fields: Vec<usize> = base.sections[s_idx].entries[e_idx]
                    .fields
                    .iter()
                    .enumerate()
                    .filter_map(|(i, f)| (f.label == field.label).then_some(i))
                    .collect();
                if matched_fields.is_empty() {
                    base.sections[s_idx].entries[e_idx]
                        .fields
                        .push(ProfileField {
                            id: new_uuid_v4(),
                            label: field.label.clone(),
                            value: field.value.clone(),
                            precision: field.precision.clone(),
                        });
                } else {
                    for f_idx in matched_fields {
                        let current = &mut base.sections[s_idx].entries[e_idx].fields[f_idx];
                        if precision_rank(&field.precision) >= precision_rank(&current.precision) {
                            current.value = field.value.clone();
                            current.precision = field.precision.clone();
                        }
                    }
                }
            }
        }
    }
    validate_document(&base)?;
    Ok(base)
}

fn apply_reply(mut doc: ProfileDocument, reply: ProfileAIReply) -> Result<ProfileDocument, String> {
    if reply.question.as_deref().is_some_and(|q| !q.is_empty()) {
        return Err("请先回答助手的问题。".into());
    }
    for op in reply.operations.unwrap_or_default() {
        if op.action == "addSection" {
            let Some(title) = op.title.filter(|t| !t.is_empty()) else {
                return Err("新分类缺少标题。".into());
            };
            doc.sections.push(ProfileSection {
                id: new_uuid_v4(),
                title,
                entries: Vec::new(),
            });
            continue;
        }
        let Some(si) = doc
            .sections
            .iter()
            .position(|s| op.section_id.as_deref() == Some(s.id.as_str()))
        else {
            return Err("AI 引用了不存在的分类，资料未修改。".into());
        };
        match op.action.as_str() {
            "renameSection" => {
                let Some(title) = op.title else {
                    return Err("缺少分类标题。".into());
                };
                doc.sections[si].title = title;
            }
            "addEntry" => {
                let Some(title) = op.title else {
                    return Err("缺少条目标题。".into());
                };
                let mut fields: Vec<ProfileField> = op
                    .fields
                    .unwrap_or_default()
                    .into_iter()
                    .map(|f| ProfileField {
                        id: new_uuid_v4(),
                        label: f.label,
                        value: f.value,
                        precision: f.precision.unwrap_or_else(|| "文本".into()),
                    })
                    .collect();
                if let Some(label) = op.label {
                    fields.push(ProfileField {
                        id: new_uuid_v4(),
                        label,
                        value: op.value.unwrap_or_default(),
                        precision: op.precision.unwrap_or_else(|| "文本".into()),
                    });
                }
                doc.sections[si].entries.push(ProfileEntry {
                    id: new_uuid_v4(),
                    title,
                    fields,
                });
            }
            other => {
                let Some(ei) = doc.sections[si]
                    .entries
                    .iter()
                    .position(|e| op.entry_id.as_deref() == Some(e.id.as_str()))
                else {
                    return Err("AI 引用了不存在的条目，资料未修改。".into());
                };
                match other {
                    "renameEntry" => {
                        let Some(title) = op.title else {
                            return Err("缺少条目标题。".into());
                        };
                        doc.sections[si].entries[ei].title = title;
                    }
                    "addField" => {
                        let Some(label) = op.label else {
                            return Err("缺少字段名称。".into());
                        };
                        doc.sections[si].entries[ei].fields.push(ProfileField {
                            id: new_uuid_v4(),
                            label,
                            value: op.value.unwrap_or_default(),
                            precision: op.precision.unwrap_or_else(|| "文本".into()),
                        });
                    }
                    "updateField" => {
                        let Some(fi) = doc.sections[si].entries[ei]
                            .fields
                            .iter()
                            .position(|f| op.field_id.as_deref() == Some(f.id.as_str()))
                        else {
                            return Err("AI 引用了不存在的字段，资料未修改。".into());
                        };
                        let field = &mut doc.sections[si].entries[ei].fields[fi];
                        if let Some(label) = op.label {
                            field.label = label;
                        }
                        if let Some(value) = op.value {
                            field.value = value;
                        }
                        if let Some(precision) = op.precision {
                            field.precision = precision;
                        }
                    }
                    _ => return Err("AI 返回不支持的编辑操作，资料未修改。".into()),
                }
            }
        }
    }
    validate_document(&doc)?;
    Ok(doc)
}

fn build_autofill_payload(doc: &ProfileDocument) -> Result<Vec<u8>, String> {
    validate_document(doc)?;
    #[derive(Serialize)]
    struct CustomField<'a> {
        label: &'a str,
        value: &'a str,
    }
    #[derive(Serialize)]
    struct Item<'a> {
        title: &'a str,
        values: BTreeMap<String, String>,
        custom: Vec<CustomField<'a>>,
    }
    #[derive(Serialize)]
    struct Section<'a> {
        title: &'a str,
        kind: &'static str,
        items: Vec<Item<'a>>,
    }
    #[derive(Serialize)]
    struct Payload<'a> {
        #[serde(rename = "schemaVersion")]
        schema_version: u32,
        sections: BTreeMap<String, Section<'a>>,
        #[serde(rename = "customSections")]
        custom_sections: Vec<Value>,
    }
    let mut sections = BTreeMap::new();
    for (idx, s) in doc.sections.iter().enumerate() {
        let items = s
            .entries
            .iter()
            .map(|e| Item {
                title: &e.title,
                values: BTreeMap::new(),
                custom: e
                    .fields
                    .iter()
                    .filter(|f| !f.value.is_empty())
                    .map(|f| CustomField {
                        label: &f.label,
                        value: &f.value,
                    })
                    .collect(),
            })
            .collect();
        sections.insert(
            format!("section-{idx}"),
            Section {
                title: &s.title,
                kind: "repeat",
                items,
            },
        );
    }
    serde_json::to_vec(&Payload {
        schema_version: 2,
        sections,
        custom_sections: Vec::new(),
    })
    .map_err(|_| "资料导出失败。".into())
}

fn redact_messages(
    doc: &ProfileDocument,
    mut messages: Vec<BTreeMap<String, String>>,
) -> Vec<BTreeMap<String, String>> {
    let mut set = HashSet::new();
    for s in &doc.sections {
        for e in &s.entries {
            for f in &e.fields {
                if f.value.chars().count() >= 2 {
                    set.insert(f.value.as_str());
                }
            }
            if e.title != s.title && e.title.chars().count() >= 2 {
                set.insert(e.title.as_str());
            }
        }
    }
    let mut values: Vec<&str> = set.into_iter().collect();
    values.sort_by(|a, b| b.chars().count().cmp(&a.chars().count()).then_with(|| a.cmp(b)));
    for msg in &mut messages {
        if let Some(content) = msg.get_mut("content") {
            for &val in &values {
                if content.contains(val) {
                    *content = content.replace(val, "【本机资料值】");
                }
            }
        }
    }
    messages
}

fn ok_json<T: Serialize>(value: &T) -> *mut Buffer {
    match serde_json::to_vec(value) {
        Ok(bytes) => storage::buffer(bytes, 0),
        Err(_) => storage::buffer("资料序列化失败。".into(), 1),
    }
}

fn err_msg(msg: String) -> *mut Buffer {
    storage::buffer(msg.into_bytes(), 1)
}

/// # Safety
/// `doc_json` must be valid UTF-8 for its length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_profile_validate(doc_json: Bytes) -> *mut Buffer {
    let Some(bytes) = (unsafe { doc_json.slice() }) else {
        return err_msg("资料格式无效。".into());
    };
    let Ok(doc) = serde_json::from_slice::<ProfileDocument>(bytes) else {
        return err_msg("资料格式无效。".into());
    };
    match validate_document(&doc) {
        Ok(()) => storage::buffer(Vec::new(), 0),
        Err(msg) => err_msg(msg),
    }
}

/// # Safety
/// `raw_json` must be readable for its length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_profile_import(raw_json: Bytes) -> *mut Buffer {
    let Some(bytes) = (unsafe { raw_json.slice() }) else {
        return err_msg("无法识别资料格式，请选择 Aether 或 OpenJobAutofill JSON。".into());
    };
    match import_document(bytes) {
        Ok(doc) => ok_json(&doc),
        Err(msg) => err_msg(msg),
    }
}

/// # Safety
/// Both JSON slices must be readable for their lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_profile_merge_dates(
    base_json: Bytes,
    source_json: Bytes,
) -> *mut Buffer {
    let (Some(b), Some(s)) = (unsafe { base_json.slice() }, unsafe { source_json.slice() }) else {
        return err_msg("资料格式无效。".into());
    };
    let (Ok(base), Ok(source)) = (
        serde_json::from_slice::<ProfileDocument>(b),
        serde_json::from_slice::<ProfileDocument>(s),
    ) else {
        return err_msg("资料格式无效。".into());
    };
    match merge_dates(base, source) {
        Ok(doc) => ok_json(&doc),
        Err(msg) => err_msg(msg),
    }
}

/// # Safety
/// Both JSON slices must be readable for their lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_profile_apply_reply(
    doc_json: Bytes,
    reply_json: Bytes,
) -> *mut Buffer {
    let (Some(d), Some(r)) = (unsafe { doc_json.slice() }, unsafe { reply_json.slice() }) else {
        return err_msg("资料或编辑内容无效。".into());
    };
    let Ok(doc) = serde_json::from_slice::<ProfileDocument>(d) else {
        return err_msg("资料格式无效。".into());
    };
    let Ok(reply) = serde_json::from_slice::<ProfileAIReply>(r) else {
        return err_msg("AI 未返回有效的编辑 JSON，资料未修改。".into());
    };
    match apply_reply(doc, reply) {
        Ok(updated) => ok_json(&updated),
        Err(msg) => err_msg(msg),
    }
}

/// # Safety
/// `doc_json` must be readable for its length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_profile_autofill_payload(doc_json: Bytes) -> *mut Buffer {
    let Some(d) = (unsafe { doc_json.slice() }) else {
        return err_msg("资料格式无效。".into());
    };
    let Ok(doc) = serde_json::from_slice::<ProfileDocument>(d) else {
        return err_msg("资料格式无效。".into());
    };
    match build_autofill_payload(&doc) {
        Ok(bytes) => storage::buffer(bytes, 0),
        Err(msg) => err_msg(msg),
    }
}

/// # Safety
/// Both JSON slices must be readable for their lengths.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_profile_redact_messages(
    doc_json: Bytes,
    messages_json: Bytes,
) -> *mut Buffer {
    let (Some(d), Some(m)) = (unsafe { doc_json.slice() }, unsafe {
        messages_json.slice()
    }) else {
        return err_msg("消息格式无效。".into());
    };
    let (Ok(doc), Ok(messages)) = (
        serde_json::from_slice::<ProfileDocument>(d),
        serde_json::from_slice::<Vec<BTreeMap<String, String>>>(m),
    ) else {
        return err_msg("消息格式无效。".into());
    };
    ok_json(&redact_messages(&doc, messages))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn validates_leap_dates_and_duplicate_ids() {
        let mut doc = ProfileDocument {
            version: 1,
            sections: vec![ProfileSection {
                id: "s1".into(),
                title: "日期".into(),
                entries: vec![ProfileEntry {
                    id: "e1".into(),
                    title: "条目".into(),
                    fields: vec![ProfileField {
                        id: "f1".into(),
                        label: "开始".into(),
                        value: "2024-02-29".into(),
                        precision: "日".into(),
                    }],
                }],
            }],
        };
        assert!(validate_document(&doc).is_ok());
        doc.sections[0].entries[0].fields[0].value = "2024-02-30".into();
        assert!(validate_document(&doc).is_err());
        doc.sections[0].entries[0].fields[0].value = "2024-02-29".into();
        doc.sections[0].entries[0].fields[0].id = "s1".into();
        assert!(validate_document(&doc).is_err());
    }

    #[test]
    fn redacts_longest_values_first() {
        let doc = ProfileDocument {
            version: 1,
            sections: vec![ProfileSection {
                id: "s1".into(),
                title: "教育经历".into(),
                entries: vec![ProfileEntry {
                    id: "e1".into(),
                    title: "某某学校硕士".into(),
                    fields: vec![ProfileField {
                        id: "f1".into(),
                        label: "学校".into(),
                        value: "某某学校".into(),
                        precision: "文本".into(),
                    }],
                }],
            }],
        };
        let mut msg = BTreeMap::new();
        msg.insert("role".into(), "user".into());
        msg.insert("content".into(), "教育经历 某某学校硕士".into());
        let out = redact_messages(&doc, vec![msg]);
        assert_eq!(out[0]["content"], "教育经历 【本机资料值】");
    }
}
