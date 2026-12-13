// Copyright (C) 2026 Li Yuan. SPDX-License-Identifier: GPL-3.0-or-later
use crate::abi::Bytes;
use crate::storage::{self, Buffer};
use serde::Serialize;
use std::ffi::c_void;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub struct LocalDateTime {
    pub year: i32,
    pub month: i32,
    pub day: i32,
    pub weekday: i32, // 1=Sun, 2=Mon, ..., 7=Sat (matches Foundation Calendar)
    pub hour: i32,
    pub minute: i32,
    pub second: i32,
    pub unix_ms: i64,
    pub valid: u8,
}

#[repr(C)]
pub struct TimeZoneCallbacks {
    pub context: *mut c_void,
    pub local_to_unix: Option<
        unsafe extern "C" fn(
            context: *mut c_void,
            year: i32,
            month: i32,
            day: i32,
            hour: i32,
            minute: i32,
        ) -> LocalDateTime,
    >,
    pub unix_to_local:
        Option<unsafe extern "C" fn(context: *mut c_void, unix_ms: i64) -> LocalDateTime>,
}

struct TzResolver<'a>(&'a TimeZoneCallbacks);

impl<'a> TzResolver<'a> {
    fn local_to_unix(
        &self,
        year: i32,
        month: i32,
        day: i32,
        hour: i32,
        minute: i32,
    ) -> Option<LocalDateTime> {
        let f = self.0.local_to_unix?;
        let dt = unsafe { f(self.0.context, year, month, day, hour, minute) };
        (dt.valid != 0).then_some(dt)
    }

    fn unix_to_local(&self, unix_ms: i64) -> Option<LocalDateTime> {
        let f = self.0.unix_to_local?;
        let dt = unsafe { f(self.0.context, unix_ms) };
        (dt.valid != 0).then_some(dt)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
struct CivilDate {
    year: i32,
    month: i32,
    day: i32,
}

impl CivilDate {
    fn is_leap(y: i32) -> bool {
        (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)
    }

    fn days_in_month(y: i32, m: i32) -> i32 {
        match m {
            1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
            4 | 6 | 9 | 11 => 30,
            2 => {
                if Self::is_leap(y) {
                    29
                } else {
                    28
                }
            }
            _ => 0,
        }
    }

    fn new(year: i32, month: i32, day: i32) -> Option<Self> {
        if !(1..=12).contains(&month) || !(1..=Self::days_in_month(year, month)).contains(&day) {
            return None;
        }
        Some(Self { year, month, day })
    }

    // Howard Hinnant's civil-from-days / days-from-civil algorithm.
    fn to_days(self) -> i64 {
        let y = self.year as i64 - if self.month <= 2 { 1 } else { 0 };
        let era = if y >= 0 { y } else { y - 399 } / 400;
        let yoe = y - era * 400;
        let m = self.month as i64;
        let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + self.day as i64 - 1;
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        era * 146097 + doe - 719468
    }

    fn from_days(z: i64) -> Self {
        let z = z + 719468;
        let era = if z >= 0 { z } else { z - 146096 } / 146097;
        let doe = z - era * 146097;
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
        let y = yoe + era * 400;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = mp + if mp < 10 { 3 } else { -9 };
        Self {
            year: (y + if m <= 2 { 1 } else { 0 }) as i32,
            month: m as i32,
            day: d as i32,
        }
    }

    fn add_days(self, delta: i64) -> Self {
        Self::from_days(self.to_days() + delta)
    }

    // 1=Sun, 2=Mon, ..., 7=Sat (matches Foundation Calendar).
    fn weekday(self) -> i32 {
        // 1970-01-01 (day 0) was Thursday (5).
        let w = (self.to_days() + 4).rem_euclid(7) as i32;
        w + 1
    }
}

fn weekday_zh(weekday: i32) -> &'static str {
    match weekday {
        1 => "周日",
        2 => "周一",
        3 => "周二",
        4 => "周三",
        5 => "周四",
        6 => "周五",
        7 => "周六",
        _ => "周日",
    }
}

#[derive(Clone, Debug)]
struct Schedule {
    start_ms: i64,
    end_ms: i64,
    is_all_day: bool,
    explanation: String,
}

#[derive(Clone, Debug)]
enum Resolution {
    None,
    NeedsReview(String),
    Scheduled(Schedule),
}

struct ParsedContent {
    subject: String,
    day_suffix: char,
}

#[derive(Serialize)]
struct InterpretOutput {
    kind: &'static str,
    reason: String,
    #[serde(rename = "startMs")]
    start_ms: i64,
    #[serde(rename = "endMs")]
    end_ms: i64,
    #[serde(rename = "isAllDay")]
    is_all_day: bool,
    explanation: String,
    title: String,
}

struct ParsingSource {
    original: Vec<char>,
    text: Vec<char>,
    origins: Vec<(usize, usize)>,
}

impl ParsingSource {
    fn new(input: &str) -> Self {
        let original: Vec<char> = input.chars().collect();
        let mut text = Vec::with_capacity(original.len());
        let mut origins = Vec::with_capacity(original.len());
        for (i, &c) in original.iter().enumerate() {
            let norm = match c {
                '\u{FF01}'..='\u{FF5E}' => char::from_u32(c as u32 - 0xFEE0).unwrap_or(c),
                '\u{3000}' => ' ',
                _ => c,
            };
            text.push(norm);
            origins.push((i, i + 1));
        }
        Self {
            original,
            text,
            origins,
        }
    }

    fn replace_range(&mut self, start: usize, end: usize, replacement: &str) {
        if start >= end || end > self.text.len() {
            return;
        }
        let orig_start = self.origins[start].0;
        let orig_end = self.origins[end - 1].1;
        let rep_chars: Vec<char> = replacement.chars().collect();
        let rep_len = rep_chars.len();
        self.text.splice(start..end, rep_chars);
        self.origins
            .splice(start..end, std::iter::repeat_n((orig_start, orig_end), rep_len));
    }

    fn replace_literal(&mut self, needle: &str, replacement: &str) {
        let needle_chars: Vec<char> = needle.chars().collect();
        let n = needle_chars.len();
        if n == 0 {
            return;
        }
        let mut positions = Vec::new();
        let mut i = 0;
        while i + n <= self.text.len() {
            if self.text[i..i + n] == needle_chars[..] {
                positions.push(i);
                i += n;
            } else {
                i += 1;
            }
        }
        for pos in positions.into_iter().rev() {
            self.replace_range(pos, pos + n, replacement);
        }
    }

    fn original_subject(&self, masked: &[char]) -> String {
        let mut retained = vec![false; self.original.len()];
        for (i, &c) in masked.iter().enumerate() {
            if !c.is_whitespace() && i < self.origins.len() {
                let (s, e) = self.origins[i];
                for slot in retained.iter_mut().take(e).skip(s) {
                    *slot = true;
                }
            }
        }
        let mut out = String::with_capacity(self.original.len());
        for (i, &c) in self.original.iter().enumerate() {
            if retained[i] {
                out.push(c);
            } else {
                out.push(' ');
            }
        }
        out
    }
}

fn is_ascii_digit(c: char) -> bool {
    c.is_ascii_digit()
}

fn is_cn_digit(c: char) -> bool {
    matches!(
        c,
        '零' | '〇' | '一' | '二' | '两' | '三' | '四' | '五' | '六' | '七' | '八' | '九'
    )
}

fn is_num_char(c: char) -> bool {
    is_ascii_digit(c) || is_cn_digit(c) || c == '十'
}

fn is_ext_num_char(c: char) -> bool {
    is_num_char(c) || matches!(c, '百' | '千' | '万')
}

fn is_range_sep(c: char) -> bool {
    matches!(c, '-' | '~' | '～' | '—' | '–' | '至' | '到')
}

fn starts_with_str(chars: &[char], pos: usize, s: &str) -> Option<usize> {
    let mut i = pos;
    for sc in s.chars() {
        if i >= chars.len() || chars[i] != sc {
            return None;
        }
        i += 1;
    }
    Some(i)
}

fn starts_with_any<'a>(chars: &[char], pos: usize, list: &[&'a str]) -> Option<(&'a str, usize)> {
    for &s in list {
        if let Some(end) = starts_with_str(chars, pos, s) {
            return Some((s, end));
        }
    }
    None
}

fn skip_ws(chars: &[char], mut pos: usize) -> usize {
    while pos < chars.len() && chars[pos].is_whitespace() {
        pos += 1;
    }
    pos
}

const PERIODS: &[&str] = &[
    "凌晨", "早上", "早晨", "上午", "中午", "下午", "傍晚", "晚上", "晚间",
];

fn match_number(chars: &[char], pos: usize) -> Option<usize> {
    let mut i = pos;
    while i < chars.len() && i - pos < 4 && is_num_char(chars[i]) {
        i += 1;
    }
    (i > pos).then_some(i)
}

fn match_duration_number(chars: &[char], pos: usize) -> Option<usize> {
    if pos >= chars.len() {
        return None;
    }
    if is_ascii_digit(chars[pos]) {
        let mut i = pos;
        while i < chars.len() && i - pos < 4 && is_ascii_digit(chars[i]) {
            i += 1;
        }
        if i < chars.len() && chars[i] == '.' {
            let dot = i;
            let mut j = dot + 1;
            while j < chars.len() && j - (dot + 1) < 2 && is_ascii_digit(chars[j]) {
                j += 1;
            }
            if j > dot + 1 {
                return Some(j);
            }
        }
        return Some(i);
    }
    if is_cn_digit(chars[pos]) || chars[pos] == '十' {
        let mut i = pos;
        while i < chars.len() && i - pos < 4 && (is_cn_digit(chars[i]) || chars[i] == '十') {
            i += 1;
        }
        return Some(i);
    }
    None
}

fn parse_integer(chars: &[char]) -> Option<i32> {
    if chars.is_empty() {
        return None;
    }
    if chars.iter().all(|&c| is_ascii_digit(c)) {
        let s: String = chars.iter().collect();
        return s.parse::<i32>().ok();
    }
    let digit = |c: char| -> Option<i32> {
        match c {
            '零' | '〇' => Some(0),
            '一' => Some(1),
            '二' | '两' => Some(2),
            '三' => Some(3),
            '四' => Some(4),
            '五' => Some(5),
            '六' => Some(6),
            '七' => Some(7),
            '八' => Some(8),
            '九' => Some(9),
            _ => None,
        }
    };
    if let Some(ten_pos) = chars.iter().position(|&c| c == '十') {
        if chars[ten_pos + 1..].contains(&'十') {
            return None;
        }
        let left = &chars[..ten_pos];
        let right = &chars[ten_pos + 1..];
        if left.len() > 1 || right.len() > 1 {
            return None;
        }
        let tens = if left.is_empty() {
            1
        } else {
            digit(left[0])?
        };
        let units = if right.is_empty() {
            0
        } else {
            digit(right[0])?
        };
        return Some(tens * 10 + units);
    }
    let mut result = 0i32;
    for &c in chars {
        result = result.checked_mul(10)?.checked_add(digit(c)?)?;
    }
    Some(result)
}

fn contains_any_str(chars: &[char], list: &[&str]) -> bool {
    for i in 0..chars.len() {
        if starts_with_any(chars, i, list).is_some() {
            return true;
        }
    }
    false
}

fn spans_overlap(a: (usize, usize), b: (usize, usize)) -> bool {
    a.0 < b.1 && b.0 < a.1
}

fn span_contains(outer: (usize, usize), inner: (usize, usize)) -> bool {
    outer.0 <= inner.0 && inner.1 <= outer.1
}

fn mask_range(chars: &mut [char], start: usize, end: usize) {
    for c in chars.iter_mut().take(end).skip(start) {
        *c = ' ';
    }
}

fn match_day_context(chars: &[char], pos: usize) -> Option<usize> {
    if let Some((_, end)) = starts_with_any(chars, pos, &["今天", "今日", "明天", "明日", "后天"])
    {
        return Some(end);
    }
    // (?:本|这|下|上)?(?:周|星期|礼拜)[一二三四五六日天1-7]
    {
        let mut i = pos;
        if i < chars.len() && matches!(chars[i], '本' | '这' | '下' | '上') {
            i += 1;
        }
        if let Some((_, j)) = starts_with_any(chars, i, &["周", "星期", "礼拜"]) {
            if j < chars.len()
                && matches!(
                    chars[j],
                    '一' | '二' | '三' | '四' | '五' | '六' | '日' | '天' | '1'..='7'
                )
            {
                return Some(j + 1);
            }
        }
    }
    // {number}[日号]
    if let Some(end) = match_number(chars, pos) {
        if end < chars.len() && matches!(chars[end], '日' | '号') {
            return Some(end + 1);
        }
    }
    None
}

fn normalize_dotted_clocks(source: &mut ParsingSource) {
    // Pass 1: ({period}\s*)([0-9]{1,2})\.([0-9]{2})(?![0-9./])
    let mut dots = Vec::new();
    let t = &source.text;
    for i in 0..t.len() {
        if let Some((_, p_end)) = starts_with_any(t, i, PERIODS) {
            let j = skip_ws(t, p_end);
            if let Some(dot) = match_dotted_hhmm(t, j, false) {
                dots.push(dot);
            }
        }
    }
    for dot in dots {
        source.text[dot] = ':';
    }

    // Pass 2: ({dayContext}\s*)(1[3-9]|2[0-3])\.([0-9]{2})(?![0-9./])
    let mut dots = Vec::new();
    let t = &source.text;
    for i in 0..t.len() {
        if let Some(d_end) = match_day_context(t, i) {
            let j = skip_ws(t, d_end);
            if let Some(dot) = match_dotted_hhmm(t, j, true) {
                dots.push(dot);
            }
        }
    }
    for dot in dots {
        source.text[dot] = ':';
    }

    // Pass 3: ([0-9]{1,2}(?::[0-9]{2}|[点时])\s*[-~～—–至到]\s*(?:(?:次日|第二天)\s*)?)([0-9]{1,2})\.([0-9]{2})(?![0-9./])
    let mut dots = Vec::new();
    let t = &source.text;
    for i in 0..t.len() {
        if !is_ascii_digit(t[i]) {
            continue;
        }
        let mut j = i;
        while j < t.len() && j - i < 2 && is_ascii_digit(t[j]) {
            j += 1;
        }
        if j >= t.len() {
            continue;
        }
        let after_first = if t[j] == ':' {
            if j + 2 < t.len() && is_ascii_digit(t[j + 1]) && is_ascii_digit(t[j + 2]) {
                j + 3
            } else {
                continue;
            }
        } else if matches!(t[j], '点' | '时') {
            j + 1
        } else {
            continue;
        };
        let k = skip_ws(t, after_first);
        if k >= t.len() || !is_range_sep(t[k]) {
            continue;
        }
        let mut m = skip_ws(t, k + 1);
        if let Some((_, next_m)) = starts_with_any(t, m, &["次日", "第二天"]) {
            m = skip_ws(t, next_m);
        }
        if let Some(dot) = match_dotted_hhmm(t, m, false) {
            dots.push(dot);
        }
    }
    for dot in dots {
        source.text[dot] = ':';
    }
}

fn match_dotted_hhmm(t: &[char], pos: usize, afternoon_24h_only: bool) -> Option<usize> {
    if pos >= t.len() || !is_ascii_digit(t[pos]) {
        return None;
    }
    let mut h_end = pos;
    while h_end < t.len() && h_end - pos < 2 && is_ascii_digit(t[h_end]) {
        h_end += 1;
    }
    if afternoon_24h_only {
        if h_end - pos != 2 {
            return None;
        }
        let h = (t[pos] as u32 - '0' as u32) * 10 + (t[pos + 1] as u32 - '0' as u32);
        if !(13..=23).contains(&h) {
            return None;
        }
    }
    if h_end + 2 >= t.len() || t[h_end] != '.' {
        return None;
    }
    if !is_ascii_digit(t[h_end + 1]) || !is_ascii_digit(t[h_end + 2]) {
        return None;
    }
    let after = h_end + 3;
    if after < t.len() && (is_ascii_digit(t[after]) || t[after] == '.' || t[after] == '/') {
        return None;
    }
    Some(h_end)
}

fn expand_relative_years_and_months(source: &mut ParsingSource, now_year: i32, now_month: i32) {
    for &(word, offset) in &[("今年", 0), ("明年", 1), ("后年", 2), ("去年", -1)] {
        let wlen = word.chars().count();
        let mut hits = Vec::new();
        let t = &source.text;
        let mut i = 0;
        while i + wlen <= t.len() {
            if starts_with_str(t, i, word).is_some() {
                let j = skip_ws(t, i + wlen);
                if let Some(n_end) = match_number(t, j) {
                    let k = skip_ws(t, n_end);
                    if k < t.len() && matches!(t[k], '月' | '/' | '.') {
                        hits.push(i);
                        i += wlen;
                        continue;
                    }
                }
            }
            i += 1;
        }
        let rep = format!("{}年", now_year + offset);
        for pos in hits.into_iter().rev() {
            source.replace_range(pos, pos + wlen, &rep);
        }
    }
    for &(word, offset) in &[("这个月", 0), ("本月", 0), ("下个月", 1), ("下月", 1)] {
        let wlen = word.chars().count();
        let (ty, tm) = if now_month + offset > 12 {
            (now_year + 1, now_month + offset - 12)
        } else {
            (now_year, now_month + offset)
        };
        let rep = format!("{ty}年{tm}月");
        let mut hits = Vec::new();
        let t = &source.text;
        let mut i = 0;
        while i + wlen <= t.len() {
            if starts_with_str(t, i, word).is_some() {
                let j = skip_ws(t, i + wlen);
                if let Some(n_end) = match_number(t, j) {
                    let k = skip_ws(t, n_end);
                    if k < t.len() && matches!(t[k], '日' | '号') {
                        hits.push(i);
                        i += wlen;
                        continue;
                    }
                }
            }
            i += 1;
        }
        for pos in hits.into_iter().rev() {
            source.replace_range(pos, pos + wlen, &rep);
        }
    }
}

fn match_explicit_endpoint(chars: &[char], pos: usize) -> Option<usize> {
    let mut i = pos;
    // optional [0-9]{4}年
    if i + 4 < chars.len()
        && chars[i..i + 4].iter().all(|&c| is_ascii_digit(c))
        && chars[i + 4] == '年'
    {
        i += 5;
    }
    // [0-9]{1,2}月
    let ms = i;
    while i < chars.len() && i - ms < 2 && is_ascii_digit(chars[i]) {
        i += 1;
    }
    if i == ms || i >= chars.len() || chars[i] != '月' {
        return None;
    }
    i += 1;
    // [0-9]{1,2}[日号]
    let ds = i;
    while i < chars.len() && i - ds < 2 && is_ascii_digit(chars[i]) {
        i += 1;
    }
    if i == ds || i >= chars.len() || !matches!(chars[i], '日' | '号') {
        return None;
    }
    i += 1;
    // \(周[一二三四五六日]\)
    if i + 3 >= chars.len()
        || chars[i] != '('
        || chars[i + 1] != '周'
        || !matches!(chars[i + 2], '一' | '二' | '三' | '四' | '五' | '六' | '日')
        || chars[i + 3] != ')'
    {
        return None;
    }
    i += 4;
    // \s+[0-9]{2}:[0-9]{2}
    let ws_start = i;
    i = skip_ws(chars, i);
    if i == ws_start || i + 4 >= chars.len() {
        return None;
    }
    if is_ascii_digit(chars[i])
        && is_ascii_digit(chars[i + 1])
        && chars[i + 2] == ':'
        && is_ascii_digit(chars[i + 3])
        && is_ascii_digit(chars[i + 4])
    {
        Some(i + 5)
    } else {
        None
    }
}

fn try_explicit_multiday(
    source: &ParsingSource,
    now: LocalDateTime,
    allow_past: bool,
    tz: &TzResolver<'_>,
) -> Option<(Resolution, Option<ParsedContent>)> {
    let t = &source.text;
    let s1 = skip_ws(t, 0);
    let e1 = match_explicit_endpoint(t, s1)?;
    let sep = skip_ws(t, e1);
    if sep >= t.len() || !matches!(t[sep], '-' | '–' | '—' | '至' | '到') {
        return None;
    }
    let s2 = skip_ws(t, sep + 1);
    let e2 = match_explicit_endpoint(t, s2)?;
    if e2 < t.len() && !t[e2].is_whitespace() {
        return None;
    }

    let mut start_token: String = t[s1..e1].iter().collect();
    let end_token: String = t[s2..e2].iter().collect();
    let has_start_year = t[s1..e1].len() >= 5
        && t[s1..s1 + 4].iter().all(|&c| is_ascii_digit(c))
        && t[s1 + 4] == '年';
    if !has_start_year {
        let mut year = now.year;
        let has_end_year = t[s2..e2].len() >= 5
            && t[s2..s2 + 4].iter().all(|&c| is_ascii_digit(c))
            && t[s2 + 4] == '年';
        if has_end_year {
            let end_year: i32 = t[s2..s2 + 4].iter().collect::<String>().parse().unwrap_or(year);
            let mut em_end = s2 + 5;
            while em_end < e2 && is_ascii_digit(t[em_end]) {
                em_end += 1;
            }
            let mut sm_end = s1;
            while sm_end < e1 && is_ascii_digit(t[sm_end]) {
                sm_end += 1;
            }
            if let (Ok(end_m), Ok(start_m)) = (
                t[s2 + 5..em_end].iter().collect::<String>().parse::<i32>(),
                t[s1..sm_end].iter().collect::<String>().parse::<i32>(),
            ) {
                year = end_year - if start_m > end_m { 1 } else { 0 };
            }
        }
        start_token = format!("{year}年{start_token}");
    }

    let (first_res, _) = parse_internal(&start_token, now, true, tz);
    let start = match first_res {
        Resolution::Scheduled(s) if !s.is_all_day => s,
        _ => return Some((Resolution::NeedsReview("开始日期或时间无效，请手动确认".into()), None)),
    };
    let start_local = tz.unix_to_local(start.start_ms)?;
    let (last_res, _) = parse_internal(&end_token, start_local, true, tz);
    let end = match last_res {
        Resolution::Scheduled(s)
            if !s.is_all_day
                && s.start_ms > start.start_ms
                && (s.start_ms - start.start_ms) <= 365 * 86_400_000
                && (allow_past || s.start_ms > now.unix_ms) =>
        {
            s
        }
        _ => {
            return Some((
                Resolution::NeedsReview("结束日期或时间无效，或持续时间超过一年".into()),
                None,
            ));
        }
    };
    let mut masked = t.clone();
    mask_range(&mut masked, s1, e2);
    let subject = source.original_subject(&masked).trim().to_owned();
    let day_suffix = if t[s1..e1].contains(&'号') { '号' } else { '日' };
    Some((
        Resolution::Scheduled(Schedule {
            start_ms: start.start_ms,
            end_ms: end.start_ms,
            is_all_day: false,
            explanation: "明确起止日期".into(),
        }),
        Some(ParsedContent {
            subject,
            day_suffix,
        }),
    ))
}

#[derive(Clone, Debug)]
struct DurationMatch {
    start: usize,
    end: usize,
    num_start: usize,
    num_end: usize,
    unit: &'static str,
}

fn ends_with_clock(prefix: &[char]) -> bool {
    let mut end = prefix.len();
    while end > 0
        && (prefix[end - 1].is_whitespace() || matches!(prefix[end - 1], ',' | '，' | ';' | '；'))
    {
        end -= 1;
    }
    if end == 0 {
        return false;
    }
    let slice = &prefix[..end];
    // {number}\s*(?::[0-9]{1,2}|[点时]\s*(?:半|一刻|三刻|{number}\s*分?)?)$
    for i in 0..slice.len() {
        let Some(num_end) = match_number(slice, i) else {
            continue;
        };
        let j = skip_ws(slice, num_end);
        if j >= slice.len() {
            continue;
        }
        if slice[j] == ':' {
            let mut k = j + 1;
            while k < slice.len() && k - (j + 1) < 2 && is_ascii_digit(slice[k]) {
                k += 1;
            }
            if k > j + 1 && k == slice.len() {
                return true;
            }
        } else if matches!(slice[j], '点' | '时') {
            let k = skip_ws(slice, j + 1);
            if k == slice.len() {
                return true;
            }
            if let Some((_, m)) = starts_with_any(slice, k, &["半", "一刻", "三刻"]) {
                if m == slice.len() {
                    return true;
                }
            }
            if let Some(m) = match_number(slice, k) {
                let n = skip_ws(slice, m);
                if n == slice.len() || (n + 1 == slice.len() && slice[n] == '分') {
                    return true;
                }
            }
        }
    }
    false
}

fn match_duration_unit(chars: &[char], pos: usize) -> Option<(&'static str, usize)> {
    let (unit, end) = starts_with_any(chars, pos, &["小时", "分钟", "天"])?;
    if starts_with_any(chars, end, &["之内", "以内", "内", "后"]).is_some() {
        return None;
    }
    Some((unit, end))
}

fn find_explicit_durations(chars: &[char]) -> Vec<DurationMatch> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        let after_prefix = if let Some((_, j)) = starts_with_str(chars, i, "开始").map(|e| ("", e))
        {
            let k = skip_ws(chars, j);
            starts_with_any(chars, k, &["持续", "为期"]).map_or(k, |(_, m)| m)
        } else if chars[i] == '起' {
            let k = skip_ws(chars, i + 1);
            starts_with_any(chars, k, &["持续", "为期"]).map_or(k, |(_, m)| m)
        } else if let Some((_, j)) = starts_with_any(chars, i, &["持续", "为期"]) {
            j
        } else {
            i += 1;
            continue;
        };
        let num_start = skip_ws(chars, after_prefix);
        if let Some(num_end) = match_duration_number(chars, num_start) {
            let mut u_pos = skip_ws(chars, num_end);
            if u_pos < chars.len() && chars[u_pos] == '个' {
                u_pos = skip_ws(chars, u_pos + 1);
            }
            if let Some((unit, end)) = match_duration_unit(chars, u_pos) {
                out.push(DurationMatch {
                    start: i,
                    end,
                    num_start,
                    num_end,
                    unit,
                });
                i = end;
                continue;
            }
        }
        i += 1;
    }
    out
}

fn find_bare_durations(chars: &[char]) -> Vec<DurationMatch> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if i > 0 && (is_ext_num_char(chars[i - 1]) || matches!(chars[i - 1], '-' | '−' | '.')) {
            i += 1;
            continue;
        }
        if let Some(num_end) = match_duration_number(chars, i) {
            let mut u_pos = skip_ws(chars, num_end);
            if u_pos < chars.len() && chars[u_pos] == '个' {
                u_pos = skip_ws(chars, u_pos + 1);
            }
            if let Some((unit, end)) = match_duration_unit(chars, u_pos) {
                out.push(DurationMatch {
                    start: i,
                    end,
                    num_start: i,
                    num_end,
                    unit,
                });
                i = end;
                continue;
            }
        }
        i += 1;
    }
    out
}

fn find_duration_like(chars: &[char]) -> Vec<(usize, usize)> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if !(is_ext_num_char(chars[i]) || matches!(chars[i], '.' | '−' | '-')) {
            i += 1;
            continue;
        }
        let mut j = i;
        while j < chars.len() && (is_ext_num_char(chars[j]) || matches!(chars[j], '.' | '−' | '-'))
        {
            j += 1;
        }
        let mut k = skip_ws(chars, j);
        if k < chars.len() && chars[k] == '个' {
            k = skip_ws(chars, k + 1);
        }
        if let Some((unit, end)) = starts_with_any(chars, k, &["小时", "分钟", "天"]) {
            let excluded = if unit == "天" {
                starts_with_any(chars, end, &["之内", "以内", "内", "后"]).is_some()
            } else {
                starts_with_str(chars, end, "后").is_some()
            };
            if !excluded {
                out.push((i, end));
                i = end;
                continue;
            }
        }
        i = j;
    }
    out
}

#[derive(Clone, Debug)]
struct LimitMatch {
    start: usize,
    end: usize,
    num_start: usize,
    num_end: usize,
    unit: &'static str,
}

fn find_limit_matches(chars: &[char]) -> Vec<LimitMatch> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if i > 0 && (is_ext_num_char(chars[i - 1]) || matches!(chars[i - 1], '-' | '−' | '.')) {
            i += 1;
            continue;
        }
        let mut cur = i;
        if cur < chars.len() && chars[cur] == '在' {
            cur = skip_ws(chars, cur + 1);
        }
        if let Some((_, next)) = starts_with_any(chars, cur, &["从今天", "从今日"]) {
            let next = starts_with_any(chars, next, &["开始", "起"]).map_or(next, |(_, e)| e);
            cur = skip_ws(chars, next);
        } else if let Some((_, next)) = starts_with_any(chars, cur, &["未来", "今后", "接下来"])
        {
            cur = skip_ws(chars, next);
        }
        if let Some(num_end) = match_number(chars, cur) {
            let mut u = skip_ws(chars, num_end);
            if u < chars.len() && chars[u] == '个' {
                u = skip_ws(chars, u + 1);
            }
            if let Some((unit, after_u)) =
                starts_with_any(chars, u, &["自然日", "星期", "天", "日", "周"])
            {
                let s = skip_ws(chars, after_u);
                if let Some((_, end)) = starts_with_any(chars, s, &["之内", "以内", "内"]) {
                    out.push(LimitMatch {
                        start: i,
                        end,
                        num_start: cur,
                        num_end,
                        unit,
                    });
                    i = end;
                    continue;
                }
            }
        }
        i += 1;
    }
    out
}

fn find_limit_like(chars: &[char]) -> Vec<(usize, usize)> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if !is_ext_num_char(chars[i]) {
            i += 1;
            continue;
        }
        let mut j = i;
        while j < chars.len() && is_ext_num_char(chars[j]) {
            j += 1;
        }
        let mut u = skip_ws(chars, j);
        if u < chars.len() && chars[u] == '个' {
            u = skip_ws(chars, u + 1);
        }
        if let Some((_, after_u)) = starts_with_any(chars, u, &["自然日", "星期", "天", "日", "周"])
        {
            let s = skip_ws(chars, after_u);
            if let Some((_, end)) = starts_with_any(chars, s, &["之内", "以内", "内"]) {
                out.push((i, end));
                i = end;
                continue;
            }
        }
        i = j;
    }
    out
}

fn has_recurring_interval(chars: &[char]) -> bool {
    for i in 0..chars.len() {
        if !matches!(chars[i], '每' | '隔') {
            continue;
        }
        let j = skip_ws(chars, i + 1);
        if let Some(n_end) = match_number(chars, j) {
            let k = skip_ws(chars, n_end);
            if starts_with_any(chars, k, &["自然日", "星期", "天", "日", "周"]).is_some() {
                return true;
            }
        }
    }
    false
}

fn has_unsupported_words(chars: &[char]) -> bool {
    const LITERALS: &[&str] = &[
        "农历", "阴历", "每天", "每日", "每周", "每星期", "每月", "每年", "工作日", "周末",
        "隔周", "月底", "月初", "下旬", "中旬", "上旬", "大后天", "大前天", "下下", "上上",
        "时区", "UTC", "GMT", "北京时间", "美东", "美西",
    ];
    if contains_any_str(chars, LITERALS) {
        return true;
    }
    for i in 0..chars.len() {
        if is_ascii_digit(chars[i]) {
            let j = skip_ws(chars, i + 1);
            if starts_with_any(chars, j, &["分钟后", "小时后", "天后", "周后", "个月后"]).is_some()
            {
                return true;
            }
        }
    }
    false
}

#[derive(Clone, Debug)]
struct DateMatch {
    start: usize,
    end: usize,
    year: Option<(usize, usize)>,
    month: Option<(usize, usize)>,
    day: (usize, usize),
}

fn is_date_prev_blocked(c: char) -> bool {
    c.is_ascii_alphanumeric() || matches!(c, '.' | '/' | ':' | '-')
}

fn find_date_matches(chars: &[char]) -> Vec<DateMatch> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if i > 0 && is_date_prev_blocked(chars[i - 1]) {
            i += 1;
            continue;
        }
        // Try [year] month day
        if let Some(dm) = try_match_ymd(chars, i) {
            i = dm.end;
            out.push(dm);
            continue;
        }
        // Try onlyDay: {number}\s*[日号]
        if let Some(n_end) = match_number(chars, i) {
            let k = skip_ws(chars, n_end);
            if k < chars.len() && matches!(chars[k], '日' | '号') {
                out.push(DateMatch {
                    start: i,
                    end: k + 1,
                    year: None,
                    month: None,
                    day: (i, n_end),
                });
                i = k + 1;
                continue;
            }
        }
        i += 1;
    }
    out
}

fn try_match_ymd(chars: &[char], pos: usize) -> Option<DateMatch> {
    // Optional 4-digit year (ASCII or Chinese without 十)
    if pos + 4 < chars.len() {
        let all_ascii = chars[pos..pos + 4].iter().all(|&c| is_ascii_digit(c));
        let all_cn = chars[pos..pos + 4].iter().all(|&c| is_cn_digit(c));
        if all_ascii || all_cn {
            let s = skip_ws(chars, pos + 4);
            if s < chars.len() && matches!(chars[s], '年' | '-' | '/' | '.') {
                let next = skip_ws(chars, s + 1);
                if let Some(dm) = try_match_md(chars, next, pos, Some((pos, pos + 4))) {
                    return Some(dm);
                }
            }
        }
    }
    try_match_md(chars, pos, pos, None)
}

fn try_match_md(
    chars: &[char],
    m_start: usize,
    match_start: usize,
    year: Option<(usize, usize)>,
) -> Option<DateMatch> {
    let m_end = match_number(chars, m_start)?;
    let sep = skip_ws(chars, m_end);
    if sep >= chars.len() || !matches!(chars[sep], '月' | '-' | '/' | '.') {
        return None;
    }
    let d_start = skip_ws(chars, sep + 1);
    let d_end = match_number(chars, d_start)?;
    let after_d = skip_ws(chars, d_end);
    if after_d < chars.len() && matches!(chars[after_d], '日' | '号') {
        return Some(DateMatch {
            start: match_start,
            end: after_d + 1,
            year,
            month: Some((m_start, m_end)),
            day: (d_start, d_end),
        });
    }
    // (?![0-9点时:]) checked right after the day digits (before any whitespace).
    if d_end < chars.len()
        && (is_ascii_digit(chars[d_end]) || matches!(chars[d_end], '点' | '时' | ':'))
    {
        return None;
    }
    Some(DateMatch {
        start: match_start,
        end: d_end,
        year,
        month: Some((m_start, m_end)),
        day: (d_start, d_end),
    })
}

fn find_relative_matches(chars: &[char]) -> Vec<(usize, usize, i64)> {
    const TOKENS: &[(&str, i64)] = &[
        ("今天", 0),
        ("今日", 0),
        ("明天", 1),
        ("明日", 1),
        ("后天", 2),
        ("昨天", -1),
        ("昨日", -1),
        ("前天", -2),
    ];
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        let mut matched = false;
        for &(tok, offset) in TOKENS {
            if let Some(end) = starts_with_str(chars, i, tok) {
                out.push((i, end, offset));
                i = end;
                matched = true;
                break;
            }
        }
        if !matched {
            i += 1;
        }
    }
    out
}

#[derive(Clone, Debug)]
struct WeekMatch {
    start: usize,
    end: usize,
    prefix: Option<char>,
    weekday: i32,
}

fn find_week_matches(chars: &[char]) -> Vec<WeekMatch> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        let mut cur = i;
        let prefix = if matches!(chars[cur], '本' | '这' | '下' | '上') {
            let p = chars[cur];
            cur += 1;
            Some(p)
        } else {
            None
        };
        if let Some((_, j)) = starts_with_any(chars, cur, &["周", "星期", "礼拜"]) {
            if j < chars.len() {
                let wd = match chars[j] {
                    '日' | '天' | '7' => Some(1),
                    '一' | '1' => Some(2),
                    '二' | '2' => Some(3),
                    '三' | '3' => Some(4),
                    '四' | '4' => Some(5),
                    '五' | '5' => Some(6),
                    '六' | '6' => Some(7),
                    _ => None,
                };
                if let Some(weekday) = wd {
                    out.push(WeekMatch {
                        start: i,
                        end: j + 1,
                        prefix,
                        weekday,
                    });
                    i = j + 1;
                    continue;
                }
            }
        }
        i += 1;
    }
    out
}

fn remove_weekday(chars: &mut [char], wm: &WeekMatch) {
    let mut start = wm.start;
    let mut end = wm.end;
    if start > 0 && end < chars.len() {
        let b = chars[start - 1];
        let a = chars[end];
        if (b == '(' && a == ')') || (b == '（' && a == '）') {
            start -= 1;
            end += 1;
        }
    }
    mask_range(chars, start, end);
}

fn has_ambiguous_syntax(chars: &[char]) -> bool {
    if contains_any_str(chars, &["比分", "比例", "版本"]) {
        return true;
    }
    let n = chars.len();
    for i in 0..n {
        // https?://\S*\d[:/.]\d
        if let Some((_, mut j)) = starts_with_any(chars, i, &["https://", "http://"]) {
            while j < n && !chars[j].is_whitespace() {
                if j + 2 < n
                    && is_ascii_digit(chars[j])
                    && matches!(chars[j + 1], ':' | '/' | '.')
                    && is_ascii_digit(chars[j + 2])
                {
                    return true;
                }
                j += 1;
            }
        }
        // \d+:\d+:\d+
        if is_ascii_digit(chars[i]) {
            let mut j = i;
            while j < n && is_ascii_digit(chars[j]) {
                j += 1;
            }
            if j < n && chars[j] == ':' {
                let mut k = j + 1;
                while k < n && is_ascii_digit(chars[k]) {
                    k += 1;
                }
                if k > j + 1 && k < n && chars[k] == ':' && k + 1 < n && is_ascii_digit(chars[k + 1])
                {
                    return true;
                }
            }
            // \d+\s*(?:月|日|号)\s*(?:或|和|、|/)
            let s = skip_ws(chars, j);
            if s < n && matches!(chars[s], '月' | '日' | '号') {
                let t = skip_ws(chars, s + 1);
                if t < n && matches!(chars[t], '或' | '和' | '、' | '/') {
                    return true;
                }
            }
        }
        // (?:今天|明天|后天|周[一二三四五六日天])\s*(?:或|和|、)
        let after_day = if let Some((_, e)) = starts_with_any(chars, i, &["今天", "明天", "后天"])
        {
            Some(e)
        } else if chars[i] == '周'
            && i + 1 < n
            && matches!(chars[i + 1], '一' | '二' | '三' | '四' | '五' | '六' | '日' | '天')
        {
            Some(i + 2)
        } else {
            None
        };
        if let Some(e) = after_day {
            let t = skip_ws(chars, e);
            if t < n && matches!(chars[t], '或' | '和' | '、') {
                return true;
            }
        }
    }
    false
}

fn expand_abbreviated_first_endpoint(source: &mut ParsingSource) {
    // (?<![0-9])([0-9]{1,2})\s*([-~～—–至到])\s*(?=[0-9]{1,2}\s*[点时]) -> $1点$2
    let mut edits = Vec::new();
    let t = &source.text;
    let n = t.len();
    let mut i = 0;
    while i < n {
        if (i > 0 && is_ascii_digit(t[i - 1])) || !is_ascii_digit(t[i]) {
            i += 1;
            continue;
        }
        let mut h_end = i;
        while h_end < n && h_end - i < 2 && is_ascii_digit(t[h_end]) {
            h_end += 1;
        }
        let sep = skip_ws(t, h_end);
        if sep < n && is_range_sep(t[sep]) {
            let s2 = skip_ws(t, sep + 1);
            let mut h2_end = s2;
            while h2_end < n && h2_end - s2 < 2 && is_ascii_digit(t[h2_end]) {
                h2_end += 1;
            }
            if h2_end > s2 {
                let unit = skip_ws(t, h2_end);
                if unit < n && matches!(t[unit], '点' | '时') {
                    edits.push((i, sep + 1, t[i..h_end].iter().collect::<String>(), t[sep]));
                    i = sep + 1;
                    continue;
                }
            }
        }
        i += 1;
    }
    for (start, end, digits, sep) in edits.into_iter().rev() {
        let rep = format!("{digits}点{sep}");
        source.replace_range(start, end, &rep);
    }
}

#[derive(Clone, Debug)]
struct TimeMatch {
    start: usize,
    end: usize,
    period: &'static str,
    hour: (usize, usize),
    colon_min: Option<(usize, usize)>,
    part_min: Option<(usize, usize)>,
}

fn is_time_prev_blocked(c: char) -> bool {
    c.is_ascii_alphanumeric() || matches!(c, ':' | '/' | '.')
}

fn find_time_matches(chars: &[char]) -> Vec<TimeMatch> {
    let mut out = Vec::new();
    let n = chars.len();
    let mut i = 0;
    while i < n {
        if i > 0 && is_time_prev_blocked(chars[i - 1]) {
            i += 1;
            continue;
        }
        let mut cur = i;
        let mut period = "";
        if let Some((p, p_end)) = starts_with_any(chars, cur, PERIODS) {
            period = p;
            cur = skip_ws(chars, p_end);
        }
        let Some(h_end) = match_number(chars, cur) else {
            i += 1;
            continue;
        };
        let sep = skip_ws(chars, h_end);
        if sep >= n {
            i += 1;
            continue;
        }
        if chars[sep] == ':' {
            let m_start = skip_ws(chars, sep + 1);
            let mut m_end = m_start;
            while m_end < n && m_end - m_start < 2 && is_ascii_digit(chars[m_end]) {
                m_end += 1;
            }
            if m_end > m_start && (m_end >= n || !is_ascii_digit(chars[m_end])) {
                out.push(TimeMatch {
                    start: i,
                    end: m_end,
                    period,
                    hour: (cur, h_end),
                    colon_min: Some((m_start, m_end)),
                    part_min: None,
                });
                i = m_end;
                continue;
            }
        } else if matches!(chars[sep], '点' | '时') {
            let p_start = skip_ws(chars, sep + 1);
            let mut end = p_start;
            let mut part_min = None;
            if let Some((_, pe)) = starts_with_any(chars, p_start, &["半", "一刻", "三刻"]) {
                if pe >= n || !is_ascii_digit(chars[pe]) {
                    part_min = Some((p_start, pe));
                    end = pe;
                }
            } else if let Some(ne) = match_number(chars, p_start) {
                let after_n = skip_ws(chars, ne);
                let final_e = if after_n < n && chars[after_n] == '分' {
                    after_n + 1
                } else {
                    ne
                };
                if final_e >= n || !is_ascii_digit(chars[final_e]) {
                    part_min = Some((p_start, final_e));
                    end = final_e;
                }
            }
            if end >= n || !is_ascii_digit(chars[end]) {
                out.push(TimeMatch {
                    start: i,
                    end,
                    period,
                    hour: (cur, h_end),
                    colon_min: None,
                    part_min,
                });
                i = end;
                continue;
            }
        }
        i += 1;
    }
    out
}

fn is_valid_time_between(chars: &[char]) -> (bool, bool) {
    let mut i = skip_ws(chars, 0);
    if i >= chars.len() || !is_range_sep(chars[i]) {
        return (false, false);
    }
    i = skip_ws(chars, i + 1);
    let mut next_day = false;
    if let Some((_, e)) = starts_with_any(chars, i, &["次日", "第二天"]) {
        next_day = true;
        i = skip_ws(chars, e);
    }
    (i == chars.len(), next_day)
}

fn has_leftover_temporal(chars: &[char]) -> bool {
    const WORDS: &[&str] = &[
        "下午", "上午", "晚上", "中午", "凌晨", "明年", "今年", "去年", "下月", "下个月", "本月",
        "这月", "AM", "PM", "am", "pm",
    ];
    if contains_any_str(chars, WORDS) {
        return true;
    }
    let n = chars.len();
    for i in 0..n {
        if is_ascii_digit(chars[i]) {
            let j = skip_ws(chars, i + 1);
            if j < n && matches!(chars[j], ':' | '：' | '/' | '点' | '时' | '月' | '号') {
                return true;
            }
            if i + 5 < n
                && chars[i..i + 4].iter().all(|&c| is_ascii_digit(c))
                && matches!(chars[i + 4], '-' | '/' | '.')
                && is_ascii_digit(chars[i + 5])
            {
                return true;
            }
        }
        if matches!(chars[i], '.' | '/') {
            let j = skip_ws(chars, i + 1);
            if j < n && is_ascii_digit(chars[j]) {
                return true;
            }
        }
    }
    false
}

fn has_incomplete_time_range(chars: &[char]) -> bool {
    let n = chars.len();
    for i in 0..n {
        if is_range_sep(chars[i]) {
            let mut j = skip_ws(chars, i + 1);
            if let Some((_, e)) = starts_with_any(chars, j, &["次日", "第二天"]) {
                j = skip_ws(chars, e);
            }
            if j < n && (is_ascii_digit(chars[j]) || matches!(chars[j], '零' | '一' | '二' | '三' | '四' | '五' | '六' | '七' | '八' | '九' | '十')) {
                return true;
            }
        }
        if is_ascii_digit(chars[i]) {
            let j = skip_ws(chars, i + 1);
            if j < n && is_range_sep(chars[j]) {
                return true;
            }
        }
    }
    false
}

fn decode_clock(
    tm: &TimeMatch,
    chars: &[char],
    inherited: &str,
    is_end: bool,
) -> Option<(i32, i32)> {
    let mut hour = parse_integer(&chars[tm.hour.0..tm.hour.1])?;
    let p = if tm.period.is_empty() {
        inherited
    } else {
        tm.period
    };
    let minute = if let Some((ms, me)) = tm.colon_min {
        let s: String = chars[ms..me].iter().collect();
        s.parse::<i32>().ok()?
    } else if let Some((ps, pe)) = tm.part_min {
        let part: Vec<char> = chars[ps..pe]
            .iter()
            .copied()
            .filter(|&c| c != '分' && !c.is_whitespace())
            .collect();
        let s: String = part.iter().collect();
        match s.as_str() {
            "" => 0,
            "半" => 30,
            "一刻" => 15,
            "三刻" => 45,
            _ => parse_integer(&part)?,
        }
    } else {
        0
    };
    if !p.is_empty() {
        if !(0..=23).contains(&hour) {
            return None;
        }
        let pm_like = matches!(p, "下午" | "傍晚" | "晚上" | "晚间");
        if hour > 12 && !pm_like {
            return None;
        }
        if matches!(p, "晚上" | "晚间" | "傍晚") && hour == 12 {
            return None;
        }
        if pm_like && hour < 12 {
            hour += 12;
        }
        if p == "中午" && hour < 11 {
            hour += 12;
        }
        if matches!(p, "早上" | "早晨" | "上午") && hour == 12 {
            if !(is_end && tm.period.is_empty() && minute == 0) {
                return None;
            }
        }
        if p == "凌晨" && hour == 12 {
            hour = 0;
        }
    }
    if !(0..=23).contains(&hour) || !(0..=59).contains(&minute) {
        return None;
    }
    Some((hour, minute))
}

fn clean_subject(raw: &str) -> String {
    let is_edge = |c: char| {
        c.is_whitespace() || matches!(c, ',' | '，' | ';' | '；' | ':' | '：' | '、')
    };
    let trimmed = raw.trim_matches(is_edge);
    let mut out = String::with_capacity(trimmed.len());
    let mut prev_ws = false;
    for c in trimmed.chars() {
        if c.is_whitespace() {
            if !prev_ws {
                out.push(' ');
                prev_ws = true;
            }
        } else {
            out.push(c);
            prev_ws = false;
        }
    }
    out
}

fn format_title(
    schedule: &Schedule,
    content: &ParsedContent,
    reference: LocalDateTime,
    tz: &TzResolver<'_>,
) -> Option<String> {
    let s = tz.unix_to_local(schedule.start_ms)?;
    let mut title = if s.year == reference.year {
        format!(
            "{}月{}{suffix}({})",
            s.month,
            s.day,
            weekday_zh(s.weekday),
            suffix = content.day_suffix
        )
    } else {
        format!(
            "{:04}年{}月{}{suffix}({})",
            s.year,
            s.month,
            s.day,
            weekday_zh(s.weekday),
            suffix = content.day_suffix
        )
    };
    if !schedule.is_all_day {
        let e = tz.unix_to_local(schedule.end_ms)?;
        title.push_str(&format!(" {:02}:{:02}-", s.hour, s.minute));
        let same_day = s.year == e.year && s.month == e.month && s.day == e.day;
        if same_day {
            title.push_str(&format!("{:02}:{:02}", e.hour, e.minute));
        } else {
            let s_civil = CivilDate {
                year: s.year,
                month: s.month,
                day: s.day,
            };
            let e_civil = CivilDate {
                year: e.year,
                month: e.month,
                day: e.day,
            };
            let day_diff = e_civil.to_days() - s_civil.to_days();
            if day_diff == 1 && (schedule.end_ms - schedule.start_ms) <= 24 * 3_600_000 {
                title.push_str(&format!("次日{:02}:{:02}", e.hour, e.minute));
            } else if s.year == e.year {
                title.push_str(&format!(
                    "{}月{}日({}) {:02}:{:02}",
                    e.month,
                    e.day,
                    weekday_zh(e.weekday),
                    e.hour,
                    e.minute
                ));
            } else {
                title.push_str(&format!(
                    "{:04}年{}月{}日({}) {:02}:{:02}",
                    e.year,
                    e.month,
                    e.day,
                    weekday_zh(e.weekday),
                    e.hour,
                    e.minute
                ));
            }
        }
    }
    if !content.subject.is_empty() {
        if !(schedule.is_all_day && content.subject.starts_with("截止")) {
            title.push(' ');
        }
        title.push_str(&content.subject);
    }
    Some(title)
}

fn parse_internal(
    input: &str,
    now: LocalDateTime,
    allow_past: bool,
    tz: &TzResolver<'_>,
) -> (Resolution, Option<ParsedContent>) {
    let mut source = ParsingSource::new(input);
    for &(short, full) in &[
        ("今晚", "今天晚上"),
        ("明晚", "明天晚上"),
        ("今早", "今天早上"),
        ("明早", "明天早上"),
        ("今晨", "今天早晨"),
    ] {
        source.replace_literal(short, full);
    }
    normalize_dotted_clocks(&mut source);
    if contains_any_str(&source.text, &["大后天", "大前天", "下下", "上上"]) {
        return (Resolution::NeedsReview("该相对日期请手动设置".into()), None);
    }
    expand_relative_years_and_months(&mut source, now.year, now.month);

    if let Some(res) = try_explicit_multiday(&source, now, allow_past, tz) {
        return res;
    }

    let text = source.text.clone();
    let mut duration_matches = find_explicit_durations(&text);
    for candidate in find_bare_durations(&text) {
        if ends_with_clock(&text[..candidate.start])
            && duration_matches
                .iter()
                .all(|m| !spans_overlap((m.start, m.end), (candidate.start, candidate.end)))
        {
            duration_matches.push(candidate);
        }
    }
    duration_matches.sort_by_key(|m| m.start);
    let duration_like = find_duration_like(&text);
    if duration_matches.len() > 1
        || duration_like.iter().any(|&cand| {
            if duration_matches.is_empty() && !ends_with_clock(&text[..cand.0]) {
                return false;
            }
            !duration_matches
                .iter()
                .any(|m| span_contains((m.start, m.end), cand))
        })
    {
        return (
            Resolution::NeedsReview("持续时间不明确，请只写一个有效时长".into()),
            None,
        );
    }

    let mut duration_ms: Option<i64> = None;
    if let Some(m) = duration_matches.first() {
        let raw_slice = &text[m.num_start..m.num_end];
        let raw_str: String = raw_slice.iter().collect();
        let count = raw_str
            .parse::<f64>()
            .ok()
            .or_else(|| parse_integer(raw_slice).map(|v| v as f64));
        let factor = match m.unit {
            "小时" => 3600.0,
            "分钟" => 60.0,
            _ => 86400.0,
        };
        let Some(count) = count else {
            return (
                Resolution::NeedsReview("持续时间需为正数、精确到分钟且不超过一年".into()),
                None,
            );
        };
        let secs = count * factor;
        if !(count > 0.0 && secs <= 365.0 * 86400.0 && (secs % 60.0) == 0.0) {
            return (
                Resolution::NeedsReview("持续时间需为正数、精确到分钟且不超过一年".into()),
                None,
            );
        }
        duration_ms = Some((secs as i64) * 1000);
    } else if !duration_like.is_empty() && contains_any_str(&text, &["开始", "持续", "为期"]) {
        return (
            Resolution::NeedsReview("持续时间无效，请明确开始时刻与正数时长".into()),
            None,
        );
    }

    let limit_matches = find_limit_matches(&text);
    if duration_ms.is_some() && !limit_matches.is_empty() {
        return (
            Resolution::NeedsReview("限期与持续时间同时出现，请明确起止时间".into()),
            None,
        );
    }
    let limit_like = find_limit_like(&text);
    if limit_like.iter().any(|&cand| {
        !limit_matches
            .iter()
            .any(|m| span_contains((m.start, m.end), cand))
    }) {
        return (
            Resolution::NeedsReview("限期天数无效，请使用正整数天数".into()),
            None,
        );
    }
    if has_recurring_interval(&text) {
        return (Resolution::NeedsReview("周期请手动设置时间".into()), None);
    }
    if has_unsupported_words(&text) {
        return (
            Resolution::NeedsReview("周期、农历、模糊日期或时区请手动设置时间".into()),
            None,
        );
    }

    let outside_limit_or_dur = |span: (usize, usize)| -> bool {
        limit_matches
            .iter()
            .all(|m| !spans_overlap((m.start, m.end), span))
            && duration_matches
                .iter()
                .all(|m| !spans_overlap((m.start, m.end), span))
    };
    let date_matches: Vec<_> = find_date_matches(&text)
        .into_iter()
        .filter(|m| outside_limit_or_dur((m.start, m.end)))
        .collect();
    let relative_matches: Vec<_> = find_relative_matches(&text)
        .into_iter()
        .filter(|&(s, e, _)| outside_limit_or_dur((s, e)))
        .collect();
    let week_matches = find_week_matches(&text);
    if date_matches.len() + relative_matches.len() + limit_matches.len() > 1
        || week_matches.len() > 1
    {
        return (
            Resolution::NeedsReview("检测到多个日期，请拆成多条备忘录或手动设置".into()),
            None,
        );
    }

    let mut notes: Vec<String> = Vec::new();
    let today = CivilDate {
        year: now.year,
        month: now.month,
        day: now.day,
    };
    let mut day = today;
    let mut has_day = false;
    let mut time_text = text.clone();
    let mut day_suffix = '日';

    if let Some(dm) = date_matches.first() {
        day_suffix = if text[dm.start..dm.end].contains(&'号') {
            '号'
        } else {
            '日'
        };
        has_day = true;
        let requested_month = match dm.month {
            Some((ms, me)) => parse_integer(&text[ms..me]).unwrap_or(0),
            None => now.month,
        };
        let requested_day = parse_integer(&text[dm.day.0..dm.day.1]).unwrap_or(0);
        let infer_year = dm.year.is_none() && dm.month.is_some();
        let infer_month = dm.month.is_none();
        let requested_year = match dm.year {
            Some((ys, ye)) => parse_integer(&text[ys..ye]).unwrap_or(0),
            None => now.year,
        };
        if !(1..=12).contains(&requested_month)
            || !(1..=31).contains(&requested_day)
            || !(1900..=9999).contains(&requested_year)
        {
            return (
                Resolution::NeedsReview("日期超出有效范围，请手动设置".into()),
                None,
            );
        }
        let limit = if infer_month {
            24
        } else if infer_year {
            8
        } else {
            1
        };
        let mut found = None;
        for offset in 0..limit {
            let (mut y, mut m) = (requested_year, requested_month);
            if infer_month {
                let idx = m - 1 + offset;
                y += idx / 12;
                m = idx % 12 + 1;
            } else if infer_year {
                y += offset;
            }
            if let Some(cand) = CivilDate::new(y, m, requested_day) {
                if (!infer_year && !infer_month) || cand >= today {
                    found = Some(cand);
                    break;
                }
            }
        }
        let Some(found) = found else {
            return (
                Resolution::NeedsReview("日期不存在，请检查月份、天数和闰年".into()),
                None,
            );
        };
        day = found;
        if infer_year {
            notes.push("未写年份，取最近的该日期".into());
        }
        if infer_month {
            notes.push("未写年月，取最近的该日".into());
        }
        mask_range(&mut time_text, dm.start, dm.end);
    } else if let Some(lm) = limit_matches.first() {
        let Some(count) = parse_integer(&text[lm.num_start..lm.num_end]).filter(|&c| c > 0) else {
            return (
                Resolution::NeedsReview("限期天数无效，请使用正整数天数".into()),
                None,
            );
        };
        let days = count * if matches!(lm.unit, "周" | "星期") { 7 } else { 1 };
        if days > 3650 {
            return (
                Resolution::NeedsReview("限期超出支持范围，请手动设置日期".into()),
                None,
            );
        }
        day = today.add_days(days as i64);
        has_day = true;
        notes.push(format!("从今天往后推{days}个自然日，取该日为截止日"));
        mask_range(&mut time_text, lm.start, lm.end);
    } else if let Some(&(s, e, offset)) = relative_matches.first() {
        has_day = true;
        day = today.add_days(offset);
        mask_range(&mut time_text, s, e);
    }

    if let Some(wm) = week_matches.first() {
        if has_day {
            if day.weekday() != wm.weekday {
                return (
                    Resolution::NeedsReview("日期与星期不一致，请手动确认".into()),
                    None,
                );
            }
            if let Some(prefix) = wm.prefix {
                let monday_index = (today.weekday() + 5) % 7;
                let week_offset = match prefix {
                    '下' => 7,
                    '上' => -7,
                    _ => 0,
                };
                let expected = today.add_days(((wm.weekday + 5) % 7 - monday_index + week_offset) as i64);
                if expected != day {
                    return (
                        Resolution::NeedsReview("日期与指定周次不一致，请手动确认".into()),
                        None,
                    );
                }
            }
            remove_weekday(&mut time_text, wm);
        } else {
            let monday_index = (day.weekday() + 5) % 7;
            let target_index = (wm.weekday + 5) % 7;
            let mut offset = target_index - monday_index;
            match wm.prefix {
                Some('下') => offset += 7,
                Some('上') => offset -= 7,
                None if offset < 0 => offset += 7,
                _ => {}
            }
            day = day.add_days(offset as i64);
            has_day = true;
            notes.push(
                if wm.prefix.is_none() {
                    "未写哪一周，取最近的该星期"
                } else {
                    "按周一至周日计算自然周"
                }
                .into(),
            );
            remove_weekday(&mut time_text, wm);
        }
    }

    if has_ambiguous_syntax(&text) {
        return (
            Resolution::NeedsReview("时间表达可能有歧义，请手动设置".into()),
            None,
        );
    }

    for dm in &duration_matches {
        mask_range(&mut time_text, dm.start, dm.end);
    }
    source.text = time_text;
    expand_abbreviated_first_endpoint(&mut source);
    let time_text = source.text.clone();
    let times = find_time_matches(&time_text);
    if duration_ms.is_some() && times.len() != 1 {
        return (
            Resolution::NeedsReview("请写一个明确的开始时刻，持续时长不能与结束时刻混用".into()),
            None,
        );
    }
    if times.len() > 2 {
        return (
            Resolution::NeedsReview("检测到多个时间，请拆成多条备忘录".into()),
            None,
        );
    }
    let mut explicit_next_day = false;
    if times.len() == 2 {
        let between = &time_text[times[0].end..times[1].start];
        let (ok, nd) = is_valid_time_between(between);
        if !ok {
            return (
                Resolution::NeedsReview("多个时间未构成时间段，请手动设置".into()),
                None,
            );
        }
        explicit_next_day = nd;
    }

    let mut remainder = time_text.clone();
    for tm in times.iter().rev() {
        remainder.splice(tm.start..tm.end, std::iter::once(' '));
    }
    if has_leftover_temporal(&remainder) {
        return (
            Resolution::NeedsReview("日期或时间不完整，或尚不支持此写法，请手动设置".into()),
            None,
        );
    }
    if !times.is_empty() && has_incomplete_time_range(&remainder) {
        return (
            Resolution::NeedsReview("时间段不完整，请为起止时间都写上点或分钟".into()),
            None,
        );
    }
    if !has_day && times.is_empty() {
        return (Resolution::None, None);
    }

    let mut subject_masked = time_text.clone();
    if let (Some(first), Some(last)) = (times.first(), times.last()) {
        mask_range(&mut subject_masked, first.start, last.end);
    }
    let mut cleaned_subject = clean_subject(&source.original_subject(&subject_masked));
    if !limit_matches.is_empty() && !cleaned_subject.contains("截止") {
        cleaned_subject = if cleaned_subject.is_empty() {
            "截止".into()
        } else {
            format!("截止 {cleaned_subject}")
        };
    }

    if times.is_empty() {
        if !allow_past && day < today {
            return (
                Resolution::NeedsReview("日期已过去，请确认后手动设置".into()),
                None,
            );
        }
        let Some(start_dt) = tz.local_to_unix(day.year, day.month, day.day, 0, 0) else {
            return (
                Resolution::NeedsReview("日期不存在，请检查月份、天数和闰年".into()),
                None,
            );
        };
        let next_day = day.add_days(1);
        let Some(end_dt) = tz.local_to_unix(next_day.year, next_day.month, next_day.day, 0, 0)
        else {
            return (
                Resolution::NeedsReview("日期不存在，请检查月份、天数和闰年".into()),
                None,
            );
        };
        notes.push("未写小时，创建全天日程".into());
        return (
            Resolution::Scheduled(Schedule {
                start_ms: start_dt.unix_ms,
                end_ms: end_dt.unix_ms,
                is_all_day: true,
                explanation: notes.join("；"),
            }),
            Some(ParsedContent {
                subject: cleaned_subject,
                day_suffix,
            }),
        );
    }

    let first = &times[0];
    let Some((hour, minute)) = decode_clock(first, &time_text, "", false) else {
        return (
            Resolution::NeedsReview("时间不存在或超出范围，请手动设置".into()),
            None,
        );
    };
    let Some(mut start_dt) = tz.local_to_unix(day.year, day.month, day.day, hour, minute) else {
        return (
            Resolution::NeedsReview("时间不存在或超出范围，请手动设置".into()),
            None,
        );
    };
    if !has_day && start_dt.unix_ms < now.unix_ms {
        day = day.add_days(1);
        let Some(next) = tz.local_to_unix(day.year, day.month, day.day, hour, minute) else {
            return (
                Resolution::NeedsReview("该时间在本地时区不存在，请手动设置".into()),
                None,
            );
        };
        start_dt = next;
    }
    if !has_day {
        notes.push("只写时间，取下一次该时刻".into());
    }

    let end_ms = if times.len() == 2 {
        let mut inherited = first.period;
        if matches!(inherited, "晚上" | "晚间" | "傍晚") && hour >= 18 {
            if let Some(raw_end) = parse_integer(&time_text[times[1].hour.0..times[1].hour.1]) {
                if raw_end <= 6 {
                    inherited = "凌晨";
                }
            }
        }
        let Some((eh, em)) = decode_clock(&times[1], &time_text, inherited, true) else {
            return (
                Resolution::NeedsReview("结束时间无效，请手动设置".into()),
                None,
            );
        };
        let Some(mut last_dt) = tz.local_to_unix(day.year, day.month, day.day, eh, em) else {
            return (
                Resolution::NeedsReview("结束时间无效，请手动设置".into()),
                None,
            );
        };
        if last_dt.unix_ms < start_dt.unix_ms
            && !explicit_next_day
            && (last_dt.unix_ms + 86_400_000 - start_dt.unix_ms) > 12 * 3_600_000
        {
            return (
                Resolution::NeedsReview("结束早于开始且跨日时间较长，请明确写次日或手动设置".into()),
                None,
            );
        }
        if explicit_next_day || last_dt.unix_ms < start_dt.unix_ms {
            let next_day = day.add_days(1);
            let Some(nd) = tz.local_to_unix(next_day.year, next_day.month, next_day.day, eh, em)
            else {
                return (
                    Resolution::NeedsReview("结束时间在本地时区不存在，请手动设置".into()),
                    None,
                );
            };
            last_dt = nd;
            notes.push("结束时间在次日".into());
        }
        if last_dt.unix_ms <= start_dt.unix_ms
            || (last_dt.unix_ms - start_dt.unix_ms) > 24 * 3_600_000
        {
            return (
                Resolution::NeedsReview("时间段为空或超过一天，请手动设置".into()),
                None,
            );
        }
        last_dt.unix_ms
    } else if let Some(dur) = duration_ms {
        notes.push("按实际经过时长计算结束时刻".into());
        start_dt.unix_ms + dur
    } else {
        notes.push("未写结束时间，默认一小时".into());
        start_dt.unix_ms + 3_600_000
    };

    if !allow_past && start_dt.unix_ms < now.unix_ms && !(duration_ms.is_some() && end_ms > now.unix_ms) {
        return (
            Resolution::NeedsReview("时间已过去，请确认后手动设置".into()),
            None,
        );
    }

    (
        Resolution::Scheduled(Schedule {
            start_ms: start_dt.unix_ms,
            end_ms,
            is_all_day: false,
            explanation: notes.join("；"),
        }),
        Some(ParsedContent {
            subject: cleaned_subject,
            day_suffix,
        }),
    )
}

/// # Safety
/// `input` must be valid UTF-8 for its length; `tz` must be a valid pointer to callbacks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_memo_date_interpret(
    input: Bytes,
    now: LocalDateTime,
    allow_past: u8,
    tz: *const TimeZoneCallbacks,
) -> *mut Buffer {
    let Some(text) = (unsafe { input.text() }) else {
        return storage::buffer(vec![], 2);
    };
    let Some(tz_ref) = (unsafe { tz.as_ref() }) else {
        return storage::buffer(vec![], 2);
    };
    let resolver = TzResolver(tz_ref);
    let (res, content) = parse_internal(text, now, allow_past != 0, &resolver);
    let out = match (res, content) {
        (Resolution::Scheduled(s), Some(c)) => {
            let title = format_title(&s, &c, now, &resolver)
                .unwrap_or_else(|| text.trim().to_owned());
            InterpretOutput {
                kind: "scheduled",
                reason: String::new(),
                start_ms: s.start_ms,
                end_ms: s.end_ms,
                is_all_day: s.is_all_day,
                explanation: s.explanation,
                title,
            }
        }
        (Resolution::NeedsReview(reason), _) => InterpretOutput {
            kind: "needsReview",
            reason,
            start_ms: 0,
            end_ms: 0,
            is_all_day: false,
            explanation: String::new(),
            title: text.trim().to_owned(),
        },
        _ => InterpretOutput {
            kind: "none",
            reason: String::new(),
            start_ms: 0,
            end_ms: 0,
            is_all_day: false,
            explanation: String::new(),
            title: text.trim().to_owned(),
        },
    };
    match serde_json::to_vec(&out) {
        Ok(bytes) => storage::buffer(bytes, 0),
        Err(_) => storage::buffer(vec![], 2),
    }
}

/// # Safety
/// `input` must be valid UTF-8 for its length; `tz` must be a valid pointer to callbacks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn aether_memo_date_standardize(
    input: Bytes,
    start_ms: i64,
    end_ms: i64,
    is_all_day: u8,
    reference: LocalDateTime,
    require_matching: u8,
    tz: *const TimeZoneCallbacks,
) -> *mut Buffer {
    let Some(text) = (unsafe { input.text() }) else {
        return storage::buffer(vec![], 2);
    };
    let Some(tz_ref) = (unsafe { tz.as_ref() }) else {
        return storage::buffer(vec![], 2);
    };
    let resolver = TzResolver(tz_ref);
    let (res, mut content) = parse_internal(text, reference, true, &resolver);
    if require_matching != 0 {
        if let Resolution::Scheduled(parsed) = &res {
            if (parsed.start_ms - start_ms).abs() >= 1000
                || (parsed.end_ms - end_ms).abs() >= 1000
                || parsed.is_all_day != (is_all_day != 0)
            {
                return storage::buffer(text.as_bytes().to_vec(), 0);
            }
        }
    }
    if matches!(res, Resolution::None) {
        content = Some(ParsedContent {
            subject: text.trim().to_owned(),
            day_suffix: '日',
        });
    }
    let Some(c) = content else {
        return storage::buffer(text.as_bytes().to_vec(), 0);
    };
    let schedule = Schedule {
        start_ms,
        end_ms,
        is_all_day: is_all_day != 0,
        explanation: String::new(),
    };
    let title = format_title(&schedule, &c, reference, &resolver)
        .unwrap_or_else(|| text.to_owned());
    storage::buffer(title.into_bytes(), 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    // Fixed UTC+8 test resolver for unit tests.
    unsafe extern "C" fn utc8_local_to_unix(
        _ctx: *mut c_void,
        year: i32,
        month: i32,
        day: i32,
        hour: i32,
        minute: i32,
    ) -> LocalDateTime {
        let Some(c) = CivilDate::new(year, month, day) else {
            return LocalDateTime::default();
        };
        if !(0..=23).contains(&hour) || !(0..=59).contains(&minute) {
            return LocalDateTime::default();
        }
        let secs = c.to_days() * 86400 + (hour as i64) * 3600 + (minute as i64) * 60 - 8 * 3600;
        LocalDateTime {
            year,
            month,
            day,
            weekday: c.weekday(),
            hour,
            minute,
            second: 0,
            unix_ms: secs * 1000,
            valid: 1,
        }
    }

    unsafe extern "C" fn utc8_unix_to_local(_ctx: *mut c_void, unix_ms: i64) -> LocalDateTime {
        let local_secs = unix_ms.div_euclid(1000) + 8 * 3600;
        let days = local_secs.div_euclid(86400);
        let rem = local_secs.rem_euclid(86400);
        let c = CivilDate::from_days(days);
        LocalDateTime {
            year: c.year,
            month: c.month,
            day: c.day,
            weekday: c.weekday(),
            hour: (rem / 3600) as i32,
            minute: ((rem % 3600) / 60) as i32,
            second: (rem % 60) as i32,
            unix_ms,
            valid: 1,
        }
    }

    #[test]
    fn civil_date_and_chinese_integers() {
        let d = CivilDate::new(2026, 10, 20).unwrap();
        assert_eq!(d.weekday(), 3); // Tuesday
        assert_eq!(CivilDate::from_days(d.to_days()), d);
        assert!(CivilDate::new(2024, 2, 29).is_some());
        assert!(CivilDate::new(2027, 2, 29).is_none());
        assert_eq!(parse_integer(&['二', '十', '四']), Some(24));
        assert_eq!(parse_integer(&['十']), Some(10));
        assert_eq!(parse_integer(&['二', '〇', '二', '八']), Some(2028));
    }

    #[test]
    fn interpret_basic_and_duration() {
        let cb = TimeZoneCallbacks {
            context: std::ptr::null_mut(),
            local_to_unix: Some(utc8_local_to_unix),
            unix_to_local: Some(utc8_unix_to_local),
        };
        let tz = TzResolver(&cb);
        let now = tz.local_to_unix(2026, 10, 22, 18, 0).unwrap();
        let (res, content) = parse_internal("今天下午五点 72小时 合成测评", now, false, &tz);
        let Resolution::Scheduled(s) = res else {
            panic!("expected scheduled");
        };
        let title = format_title(&s, content.as_ref().unwrap(), now, &tz).unwrap();
        assert_eq!(title, "10月22日(周四) 17:00-10月25日(周日) 17:00 合成测评");
    }
}
