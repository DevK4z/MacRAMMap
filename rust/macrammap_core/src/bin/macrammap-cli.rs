//! `macrammap` — the command-line companion of MacRAMMap. Reads the same
//! counters through the same Rust modules as the app; needs no app running.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::io::{self, IsTerminal, Write};
use std::time::Duration;

use macrammap_core::csv::{export_csv, free_bytes, MrmCsvProcessInput};
use macrammap_core::history::MrmHistorySummary;
use macrammap_core::history_store::MrmHistoryStore;
use macrammap_core::insights::{free_leak_list, MrmInsightsStore};
use macrammap_core::process::{
    collect_all_processes, free_process_batch, MrmCpuTracker, MrmProcessBatch,
};
use macrammap_core::system::{
    capture_system_snapshot, gpu_memory, MrmGpuMemory, MrmSystemSnapshot,
};

const VERSION: &str = env!("CARGO_PKG_VERSION");
/// Seconds between 1970-01-01 and 2001-01-01, the app's reference date.
const REFERENCE_DATE: f64 = 978_307_200.0;

// ─── Language ────────────────────────────────────────────────────────────────

#[derive(Clone, Copy, PartialEq, Debug)]
enum Lang {
    Vi,
    En,
}

impl Lang {
    fn from_env() -> Self {
        let locale = ["LC_ALL", "LC_MESSAGES", "LANG"]
            .iter()
            .filter_map(|key| std::env::var(key).ok())
            .find(|value| !value.is_empty())
            .unwrap_or_default();
        if locale.starts_with("vi") {
            Lang::Vi
        } else {
            Lang::En
        }
    }

    fn t(self, vi: &'static str, en: &'static str) -> &'static str {
        match self {
            Lang::Vi => vi,
            Lang::En => en,
        }
    }
}

fn usage(lang: Lang) -> &'static str {
    lang.t(
        "\
macrammap — xem RAM của máy Mac ngay trong Terminal

Cách dùng:
  macrammap status [--json]              tóm tắt RAM, swap, áp lực, GPU, CPU
  macrammap top [--limit 15] [--group]   tiến trình dùng nhiều RAM nhất
  macrammap watch [--interval 2]         như status + top, tự cập nhật (Ctrl-C để dừng)
  macrammap csv > procs.csv              xuất danh sách tiến trình

Tuỳ chọn chung:
  --lang vi|en    ngôn ngữ (mặc định theo LANG)
  -h, --help      hướng dẫn này
  -V, --version   phiên bản
",
        "\
macrammap — your Mac's memory, in the terminal

Usage:
  macrammap status [--json]              RAM, swap, pressure, GPU and CPU summary
  macrammap top [--limit 15] [--group]   processes using the most memory
  macrammap watch [--interval 2]         status + top, refreshed (Ctrl-C to stop)
  macrammap csv > procs.csv              export the process list

Common options:
  --lang vi|en    language (defaults to LANG)
  -h, --help      this help
  -V, --version   version
",
    )
}

// ─── Arguments ───────────────────────────────────────────────────────────────

#[derive(Debug, PartialEq)]
enum Command {
    Status { json: bool },
    Top { limit: usize, group: bool },
    Watch { interval: f64 },
    Csv,
    Help,
    Version,
}

/// The command and an explicit --lang, or what is wrong with the arguments.
fn parse_args(args: &[String]) -> Result<(Command, Option<Lang>), String> {
    let mut lang = None;
    let mut name: Option<&str> = None;
    let mut json = false;
    let mut group = false;
    let mut limit = None;
    let mut interval = None;

    let mut iter = args.iter().map(String::as_str);
    while let Some(arg) = iter.next() {
        let (flag, inline) = match arg.split_once('=') {
            Some((flag, value)) if flag.starts_with("--") => (flag, Some(value)),
            _ => (arg, None),
        };
        let mut value = || inline.or_else(|| iter.next()).ok_or(format!("{flag}: ?"));
        match flag {
            "-h" | "--help" | "help" => return Ok((Command::Help, lang)),
            "-V" | "--version" => return Ok((Command::Version, lang)),
            "--lang" => {
                lang = Some(match value()? {
                    "vi" => Lang::Vi,
                    "en" => Lang::En,
                    other => return Err(format!("--lang {other}")),
                })
            }
            "--json" => json = true,
            "--group" | "-g" => group = true,
            "--limit" | "-n" => {
                let raw = value()?;
                let parsed = raw.parse::<usize>().ok().filter(|n| *n > 0);
                limit = Some(parsed.ok_or(format!("--limit {raw}"))?);
            }
            "--interval" | "-i" => {
                let raw = value()?;
                let parsed = raw
                    .parse::<f64>()
                    .ok()
                    .filter(|s| (0.5..=3600.0).contains(s));
                interval = Some(parsed.ok_or(format!("--interval {raw} (0.5–3600)"))?);
            }
            other if other.starts_with('-') || name.is_some() => return Err(other.to_string()),
            other => name = Some(other),
        }
    }

    let command = match name {
        None if args.is_empty() || lang.is_some() => Command::Help,
        Some("status") => Command::Status { json },
        Some("top") => Command::Top {
            limit: limit.unwrap_or(15),
            group,
        },
        Some("watch") => Command::Watch {
            interval: interval.unwrap_or(2.0),
        },
        Some("csv") => Command::Csv,
        other => return Err(other.unwrap_or("").to_string()),
    };
    // An option the command would ignore is a mistake worth pointing out.
    let misplaced = [
        (json, "--json", matches!(command, Command::Status { .. })),
        (group, "--group", matches!(command, Command::Top { .. })),
        (limit.is_some(), "--limit", matches!(command, Command::Top { .. })),
        (
            interval.is_some(),
            "--interval",
            matches!(command, Command::Watch { .. }),
        ),
    ];
    if let Some((_, flag, _)) = misplaced.iter().find(|(set, _, ok)| *set && !ok) {
        return Err(flag.to_string());
    }
    Ok((command, lang))
}

// ─── Formatting ──────────────────────────────────────────────────────────────

/// 1 GB = 1024³ bytes, like the app and Activity Monitor.
fn bytes(value: u64) -> String {
    const KB: f64 = 1024.0;
    let v = value as f64;
    if v >= KB * KB * KB {
        format!("{:.2} GB", v / (KB * KB * KB))
    } else if v >= KB * KB {
        format!("{:.0} MB", v / (KB * KB))
    } else {
        format!("{:.0} KB", v / KB)
    }
}

fn percent(part: u64, whole: u64) -> f64 {
    if whole == 0 {
        0.0
    } else {
        part as f64 / whole as f64 * 100.0
    }
}

fn json_string(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if (c as u32) < 0x20 => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// Process names may contain control characters, which a terminal would obey.
fn printable(name: &str, width: usize) -> String {
    let clean = name.chars().map(|c| if c.is_control() { '?' } else { c });
    let mut out: String = clean.clone().take(width).collect();
    if clean.count() > width {
        out.pop();
        out.push('…');
    }
    out
}

fn pressure_label(level: i32, lang: Lang) -> &'static str {
    match level {
        1 => lang.t("Bình thường", "Normal"),
        2 => lang.t("Cảnh báo", "Warning"),
        4 => lang.t("Nghiêm trọng", "Critical"),
        _ => lang.t("Không rõ", "Unknown"),
    }
}

fn pressure_id(level: i32) -> &'static str {
    match level {
        1 => "normal",
        2 => "warning",
        4 => "critical",
        _ => "unknown",
    }
}

// ─── System ──────────────────────────────────────────────────────────────────

struct Status {
    system: MrmSystemSnapshot,
    gpu: MrmGpuMemory,
    /// 0…1 over the measured interval.
    cpu: Option<f64>,
    /// What the app recorded over the last 24 hours, if it did.
    day: Option<MrmHistorySummary>,
}

/// The app's figure: app memory (anonymous − purgeable) + wired + compressed.
fn used_bytes(s: &MrmSystemSnapshot) -> u64 {
    let app = s.internal_bytes.saturating_sub(s.purgeable_bytes);
    (app + s.wired_bytes + s.compressor_bytes).min(s.total_physical_memory)
}

fn cpu_load(old: &MrmSystemSnapshot, new: &MrmSystemSnapshot) -> Option<f64> {
    // 32-bit counters that wrap.
    let delta = |a: u32, b: u32| b.wrapping_sub(a) as f64;
    let busy = delta(old.cpu_user, new.cpu_user)
        + delta(old.cpu_nice, new.cpu_nice)
        + delta(old.cpu_system, new.cpu_system);
    let all = busy + delta(old.cpu_idle, new.cpu_idle);
    (all > 0.0).then(|| busy / all)
}

fn snapshot() -> Result<MrmSystemSnapshot, String> {
    capture_system_snapshot().map_err(|kr| format!("host_statistics64: {kr}"))
}

fn now_ref_secs() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
        - REFERENCE_DATE
}

/// The history file the app keeps, read only.
fn day_summary() -> Option<MrmHistorySummary> {
    let home = std::env::var_os("HOME")?;
    let path = std::path::Path::new(&home)
        .join("Library/Application Support/com.macrammap.app/history.bin");
    let store = MrmHistoryStore::decode(&std::fs::read(path).ok()?).ok()?;
    let summary = store.summary(now_ref_secs() - 86_400.0);
    (summary.coverage > 0.0).then_some(summary)
}

fn read_status() -> Result<Status, String> {
    let first = snapshot()?;
    std::thread::sleep(Duration::from_millis(250));
    let system = snapshot()?;
    Ok(Status {
        cpu: cpu_load(&first, &system),
        system,
        gpu: gpu_memory(),
        day: day_summary(),
    })
}

fn status_text(status: &Status, lang: Lang) -> String {
    let s = &status.system;
    let total = s.total_physical_memory;
    let used = used_bytes(s);
    let mut out = String::new();
    let mut row = |label: &str, value: String| {
        // Padded by characters, not bytes: labels have Vietnamese letters.
        let pad = 16usize.saturating_sub(label.chars().count());
        let _ = writeln!(out, "{label}{:pad$}{value}", "");
    };
    row(
        lang.t("RAM đang dùng", "Memory used"),
        format!(
            "{} / {} ({:.0}%)",
            bytes(used),
            bytes(total),
            percent(used, total)
        ),
    );
    row(
        lang.t("  Ứng dụng", "  App memory"),
        bytes(s.internal_bytes.saturating_sub(s.purgeable_bytes)),
    );
    row(lang.t("  Cố định", "  Wired"), bytes(s.wired_bytes));
    row(lang.t("  Đã nén", "  Compressed"), bytes(s.compressor_bytes));
    row(
        lang.t("Bộ nhớ đệm", "Cached files"),
        bytes(s.external_bytes + s.purgeable_bytes),
    );
    row(lang.t("Trống", "Free"), bytes(s.free_bytes));
    row("Swap", format!("{} / {}", bytes(s.swap_used), bytes(s.swap_total)));
    row(
        lang.t("Áp lực bộ nhớ", "Pressure"),
        pressure_label(s.pressure_level, lang).to_string(),
    );
    if status.gpu.available != 0 {
        let gpu = &status.gpu;
        let mut value = format!(
            "{} ({} {})",
            bytes(gpu.in_use_bytes),
            lang.t("đã cấp", "allocated"),
            bytes(gpu.allocated_bytes)
        );
        if gpu.utilization >= 0 {
            let _ = write!(value, " · {}%", gpu.utilization);
        }
        row("GPU", value);
    }
    if let Some(cpu) = status.cpu {
        row("CPU", format!("{:.0}%", cpu * 100.0));
    }
    if let Some(day) = &status.day {
        let verdict = match day.verdict {
            1 => lang.t("RAM đủ", "enough RAM"),
            2 => lang.t("RAM đôi khi không đủ", "RAM sometimes short"),
            3 => lang.t("hay thiếu RAM", "often short of RAM"),
            _ => lang.t("đang thu thập dữ liệu", "still collecting"),
        };
        row(
            lang.t("24 giờ qua", "Last 24 hours"),
            format!(
                "{verdict} · {} {}",
                lang.t("cao nhất", "peak"),
                bytes(day.peak_used)
            ),
        );
    }
    out
}

fn status_json(status: &Status) -> String {
    let s = &status.system;
    let gpu = if status.gpu.available != 0 {
        let utilization = match status.gpu.utilization {
            -1 => "null".to_string(),
            u => u.to_string(),
        };
        format!(
            "{{\"in_use_bytes\":{},\"allocated_bytes\":{},\"utilization_percent\":{utilization}}}",
            status.gpu.in_use_bytes, status.gpu.allocated_bytes
        )
    } else {
        "null".into()
    };
    let cpu = status
        .cpu
        .map_or("null".into(), |c| format!("{:.1}", c * 100.0));
    let day = status.day.map_or("null".into(), |d| {
        format!(
            "{{\"verdict\":{},\"covered_seconds\":{:.0},\"peak_used_bytes\":{},\"average_used_bytes\":{},\"peak_swap_bytes\":{}}}",
            json_string(["collecting", "enough", "tight", "short"][d.verdict.min(3) as usize]),
            d.coverage, d.peak_used, d.average_used, d.peak_swap
        )
    });
    format!(
        concat!(
            "{{\"memory\":{{\"total_bytes\":{},\"used_bytes\":{},\"app_bytes\":{},\"wired_bytes\":{},",
            "\"compressed_bytes\":{},\"cached_bytes\":{},\"free_bytes\":{}}},",
            "\"swap\":{{\"used_bytes\":{},\"total_bytes\":{}}},",
            "\"pressure\":{},\"gpu\":{},\"cpu_percent\":{},\"last_24h\":{}}}\n"
        ),
        s.total_physical_memory,
        used_bytes(s),
        s.internal_bytes.saturating_sub(s.purgeable_bytes),
        s.wired_bytes,
        s.compressor_bytes,
        s.external_bytes + s.purgeable_bytes,
        s.free_bytes,
        s.swap_used,
        s.swap_total,
        json_string(pressure_id(s.pressure_level)),
        gpu,
        cpu,
        day
    )
}

// ─── Processes ───────────────────────────────────────────────────────────────

/// A process list that frees itself.
struct Batch(Option<MrmProcessBatch>);

impl Batch {
    fn collect(tracker: &mut MrmCpuTracker) -> Self {
        Batch(Some(collect_all_processes(Some(tracker))))
    }

    /// CPU % needs two readings, at least a second apart.
    fn collect_with_cpu(tracker: &mut MrmCpuTracker) -> Self {
        drop(Self::collect(tracker));
        std::thread::sleep(Duration::from_millis(1050));
        Self::collect(tracker)
    }

    fn rows(&self) -> Vec<Row<'_>> {
        let Some(batch) = &self.0 else {
            return Vec::new();
        };
        // The strings live as long as the batch, which `self` owns.
        let text = |off, len| unsafe { batch.string(off, len) };
        unsafe { batch.records() }
            .iter()
            .map(|r| Row {
                pid: r.pid,
                name: text(r.name_off, r.name_len).unwrap_or(""),
                app: text(r.app_name_off, r.app_name_len),
                bundle: text(r.bundle_path_off, r.bundle_path_len),
                exe: text(r.exe_path_off, r.exe_path_len),
                user: text(r.user_off, r.user_len).unwrap_or(""),
                footprint: r.physical_footprint,
                resident: r.resident_size,
                compressed: r.compressed_size,
                cpu_percent: r.cpu_percent,
                cpu_nanos: r.cpu_time_nanos,
                members: 1,
            })
            .collect()
    }
}

impl Drop for Batch {
    fn drop(&mut self) {
        if let Some(batch) = self.0.take() {
            unsafe { free_process_batch(batch) };
        }
    }
}

#[derive(Clone, Debug)]
struct Row<'a> {
    pid: i32,
    name: &'a str,
    app: Option<&'a str>,
    bundle: Option<&'a str>,
    exe: Option<&'a str>,
    user: &'a str,
    footprint: u64,
    resident: u64,
    compressed: u64,
    cpu_percent: f64,
    cpu_nanos: u64,
    members: usize,
}

/// One row per app, as in the app's "Theo ứng dụng": helpers join their .app,
/// copies of the same command-line binary join each other.
fn group_rows(rows: Vec<Row<'_>>) -> Vec<Row<'_>> {
    let mut index: HashMap<&str, usize> = HashMap::new();
    let mut out: Vec<Row> = Vec::new();
    for row in rows {
        let Some(key) = row.bundle.or(row.exe) else {
            out.push(row);
            continue;
        };
        let Some(&at) = index.get(key) else {
            index.insert(key, out.len());
            out.push(Row {
                name: row.app.unwrap_or(row.name),
                ..row
            });
            continue;
        };
        let group = &mut out[at];
        group.pid = group.pid.min(row.pid);
        group.footprint += row.footprint;
        group.resident += row.resident;
        group.compressed += row.compressed;
        group.cpu_percent += row.cpu_percent;
        group.cpu_nanos += row.cpu_nanos;
        group.members += 1;
    }
    out
}

fn top_text(mut rows: Vec<Row<'_>>, limit: usize, leaking: &[i32], lang: Lang) -> String {
    rows.sort_by(|a, b| b.footprint.cmp(&a.footprint).then(a.pid.cmp(&b.pid)));
    let mut out = String::new();
    let _ = writeln!(
        out,
        "{:>7}  {:>9}  {:>6}  {}",
        "PID",
        lang.t("RAM", "MEMORY"),
        "CPU%",
        lang.t("TÊN", "NAME")
    );
    for row in rows.iter().take(limit) {
        let _ = write!(
            out,
            "{:>7}  {:>9}  {:>6.1}  {}",
            row.pid,
            bytes(row.footprint),
            row.cpu_percent,
            printable(row.name, 48)
        );
        if row.members > 1 {
            let _ = write!(out, " ({})", row.members);
        }
        if leaking.contains(&row.pid) {
            let _ = write!(out, "  ↑ {}", lang.t("RAM tăng liên tục", "memory keeps growing"));
        }
        out.push('\n');
    }
    out
}

fn csv_bytes(rows: &[Row<'_>], lang: Lang) -> Vec<u8> {
    let part = |s: &str| (s.as_ptr(), s.len());
    let inputs: Vec<MrmCsvProcessInput> = rows
        .iter()
        .map(|r| {
            let (name, name_len) = part(r.name);
            let (app_name, app_name_len) = part(r.app.unwrap_or(""));
            let (user, user_len) = part(r.user);
            let (exe_path, exe_path_len) = part(r.exe.unwrap_or(""));
            MrmCsvProcessInput {
                pid: r.pid,
                name,
                name_len,
                app_name,
                app_name_len,
                user,
                user_len,
                exe_path,
                exe_path_len,
                physical_footprint: r.footprint,
                resident_size: r.resident,
                compressed_size: r.compressed,
                cpu_percent: r.cpu_percent,
                cpu_time_nanos: r.cpu_nanos,
            }
        })
        .collect();
    let header = lang.t(
        "Tên,Ứng dụng,PID,Tài khoản,Bộ nhớ (byte),Bộ nhớ (MB),Thường trú (MB),Đã nén (MB),% CPU,Thời gian CPU (giây),Đường dẫn",
        "Name,App,PID,User,Memory (bytes),Memory (MB),Resident (MB),Compressed (MB),% CPU,CPU time (s),Path",
    );
    let buffer = export_csv(&inputs, header.as_bytes(), true);
    unsafe {
        let copy = std::slice::from_raw_parts(buffer.data, buffer.len).to_vec();
        free_bytes(buffer);
        copy
    }
}

/// The app's leak rule: +300 MB and +50% over at least 10 minutes, nearly
/// always rising.
fn leaking_pids(store: &MrmInsightsStore) -> Vec<i32> {
    let list = store.detect_all_leaks(10, 600.0, 300 << 20, 1.5, 0.8, 0.95);
    let pids = if list.records.is_null() || list.count == 0 {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(list.records, list.count) }
            .iter()
            .map(|r| r.pid)
            .collect()
    };
    unsafe { free_leak_list(list) };
    pids
}

fn watch(interval: f64, lang: Lang, out: &mut impl Write) -> Result<(), Failure> {
    let clear = io::stdout().is_terminal();
    let mut tracker = MrmCpuTracker::new();
    let mut insights = MrmInsightsStore::new();
    let mut previous: Option<MrmSystemSnapshot> = None;
    loop {
        let system = snapshot().map_err(Failure::Read)?;
        let status = Status {
            cpu: previous.and_then(|p| cpu_load(&p, &system)),
            system,
            gpu: gpu_memory(),
            day: None,
        };
        previous = Some(system);
        let batch = Batch::collect(&mut tracker);
        let rows = batch.rows();
        let pids: Vec<i32> = rows.iter().map(|r| r.pid).collect();
        let sizes: Vec<u64> = rows.iter().map(|r| r.footprint).collect();
        let names: Vec<&str> = rows.iter().map(|r| r.name).collect();
        insights.record_footprints(now_ref_secs(), &pids, &sizes, &names);

        let mut frame = String::new();
        if clear {
            frame.push_str("\x1b[H\x1b[2J");
        }
        frame.push_str(&status_text(&status, lang));
        frame.push('\n');
        frame.push_str(&top_text(rows, 15, &leaking_pids(&insights), lang));
        if !clear {
            frame.push('\n');
        }
        out.write_all(frame.as_bytes())?;
        out.flush()?;
        std::thread::sleep(Duration::from_secs_f64(interval));
    }
}

// ─── Entry Point ─────────────────────────────────────────────────────────────

enum Failure {
    /// The reader went away (`macrammap top | head`): not an error.
    ClosedPipe,
    Write(io::Error),
    Read(String),
}

impl From<io::Error> for Failure {
    fn from(error: io::Error) -> Self {
        if error.kind() == io::ErrorKind::BrokenPipe {
            Failure::ClosedPipe
        } else {
            Failure::Write(error)
        }
    }
}

fn run(command: Command, lang: Lang) -> Result<(), Failure> {
    let mut out = io::stdout().lock();
    let text = match command {
        Command::Help => usage(lang).to_string(),
        Command::Version => format!("macrammap {VERSION}\n"),
        Command::Status { json } => {
            let status = read_status().map_err(Failure::Read)?;
            if json {
                status_json(&status)
            } else {
                status_text(&status, lang)
            }
        }
        Command::Top { limit, group } => {
            let batch = Batch::collect_with_cpu(&mut MrmCpuTracker::new());
            let rows = batch.rows();
            let rows = if group { group_rows(rows) } else { rows };
            top_text(rows, limit, &[], lang)
        }
        Command::Csv => {
            let batch = Batch::collect_with_cpu(&mut MrmCpuTracker::new());
            out.write_all(&csv_bytes(&batch.rows(), lang))?;
            return Ok(out.flush()?);
        }
        Command::Watch { interval } => return watch(interval, lang, &mut out),
    };
    out.write_all(text.as_bytes())?;
    Ok(out.flush()?)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let env_lang = Lang::from_env();
    let (command, lang) = match parse_args(&args) {
        Ok((command, lang)) => (command, lang.unwrap_or(env_lang)),
        Err(problem) => {
            eprintln!(
                "macrammap: {}: {problem}\n\n{}",
                env_lang.t("tham số không hợp lệ", "invalid argument"),
                usage(env_lang)
            );
            std::process::exit(2);
        }
    };
    match run(command, lang) {
        Ok(()) | Err(Failure::ClosedPipe) => {}
        Err(Failure::Write(error)) => {
            eprintln!("macrammap: {error}");
            std::process::exit(1);
        }
        Err(Failure::Read(problem)) => {
            eprintln!(
                "macrammap: {}: {problem}",
                lang.t("không đọc được số liệu", "cannot read memory statistics")
            );
            std::process::exit(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(line: &str) -> Result<(Command, Option<Lang>), String> {
        parse_args(&line.split_whitespace().map(String::from).collect::<Vec<_>>())
    }

    fn system() -> MrmSystemSnapshot {
        MrmSystemSnapshot {
            total_physical_memory: 16 << 30,
            internal_bytes: 6 << 30,
            purgeable_bytes: 1 << 30,
            wired_bytes: 2 << 30,
            compressor_bytes: 1 << 30,
            external_bytes: 3 << 30,
            swap_used: 512 << 20,
            swap_total: 1 << 30,
            pressure_level: 2,
            cpu_idle: 100,
            ..Default::default()
        }
    }

    fn row<'a>(pid: i32, name: &'a str, bundle: Option<&'a str>, mb: u64) -> Row<'a> {
        Row {
            pid,
            name,
            app: bundle.map(|_| "Browser"),
            bundle,
            exe: Some(name),
            user: "me",
            footprint: mb << 20,
            resident: mb << 20,
            compressed: 0,
            cpu_percent: 1.5,
            cpu_nanos: 0,
            members: 1,
        }
    }

    #[test]
    fn commands_and_options() {
        assert_eq!(parse("").unwrap().0, Command::Help);
        assert_eq!(parse("status").unwrap().0, Command::Status { json: false });
        assert_eq!(parse("status --json").unwrap().0, Command::Status { json: true });
        assert_eq!(parse("top").unwrap().0, Command::Top { limit: 15, group: false });
        assert_eq!(
            parse("top --group --limit 5").unwrap().0,
            Command::Top { limit: 5, group: true }
        );
        assert_eq!(
            parse("--lang=vi top --limit=3").unwrap(),
            (Command::Top { limit: 3, group: false }, Some(Lang::Vi))
        );
        assert_eq!(parse("watch").unwrap().0, Command::Watch { interval: 2.0 });
        assert_eq!(parse("watch -i 0.5").unwrap().0, Command::Watch { interval: 0.5 });
        assert_eq!(parse("csv").unwrap().0, Command::Csv);
        assert_eq!(parse("--version").unwrap().0, Command::Version);
    }

    #[test]
    fn mistakes_are_reported() {
        for bad in [
            "nope", "top extra", "top --limit", "top --limit 0", "top --limit x", "watch -i 0",
            "watch -i nan", "status --group", "csv --json", "--lang fr", "--json", "top --bogus",
        ] {
            assert!(parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn status_output() {
        let mut status = Status {
            system: system(),
            gpu: MrmGpuMemory {
                in_use_bytes: 512 << 20,
                allocated_bytes: 3 << 30,
                utilization: 33,
                available: 1,
            },
            cpu: Some(0.256),
            day: None,
        };
        let text = status_text(&status, Lang::En);
        assert!(text.contains("Memory used     8.00 GB / 16.00 GB (50%)"), "{text}");
        assert!(text.contains("Pressure        Warning"));
        assert!(text.contains("GPU             512 MB (allocated 3.00 GB) · 33%"));
        assert!(status_text(&status, Lang::Vi).contains("RAM đang dùng   8.00 GB"));

        let json = status_json(&status);
        assert!(json.contains("\"used_bytes\":8589934592"));
        assert!(json.contains("\"pressure\":\"warning\""));
        assert!(json.contains("\"utilization_percent\":33"));
        assert!(json.contains("\"cpu_percent\":25.6"));
        assert_eq!(json.matches('{').count(), json.matches('}').count());

        status.gpu = MrmGpuMemory { utilization: -1, ..Default::default() };
        status.cpu = None;
        assert!(!status_text(&status, Lang::En).contains("GPU"));
        assert!(status_json(&status).contains("\"gpu\":null,\"cpu_percent\":null,\"last_24h\":null"));
    }

    #[test]
    fn cpu_counters_may_wrap() {
        let old = MrmSystemSnapshot { cpu_user: u32::MAX - 4, ..Default::default() };
        let new = MrmSystemSnapshot { cpu_user: 5, cpu_idle: 10, ..Default::default() };
        assert_eq!(cpu_load(&old, &new), Some(0.5));
        assert_eq!(cpu_load(&new, &new), None);
    }

    #[test]
    fn rows_are_grouped_sorted_and_limited() {
        let app = Some("/Applications/Browser.app");
        let rows = vec![
            row(30, "Browser Helper", app, 300),
            row(10, "Browser", app, 200),
            row(40, "node", None, 100),
            row(41, "node", None, 50),
            row(50, "zsh", None, 5),
        ];
        let text = top_text(group_rows(rows.clone()), 2, &[], Lang::En);
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines.len(), 3);
        assert!(lines[1].trim_start().starts_with("10 ") && lines[1].ends_with("Browser (2)"));
        assert!(lines[1].contains("500 MB") && lines[1].contains("3.0"));
        assert!(lines[2].contains("150 MB") && lines[2].ends_with("node (2)"));
        assert!(top_text(rows, 9, &[41], Lang::En).contains("node  ↑ memory keeps growing"));
    }

    #[test]
    fn csv_has_every_process() {
        let csv = csv_bytes(&[row(1, "=x", None, 1), row(2, "b", None, 2)], Lang::En);
        let text = String::from_utf8(csv).unwrap();
        let lines: Vec<&str> = text.trim_start_matches('\u{feff}').lines().collect();
        assert!(lines[0].starts_with("Name,App,PID,User,"));
        assert!(lines[1].starts_with("b,,2,me,2097152,"));
        assert!(lines[2].starts_with("'=x,,1,me,"));
    }

    #[test]
    fn names_cannot_control_the_terminal() {
        assert_eq!(printable("a\x1b[2Jb", 20), "a?[2Jb");
        assert_eq!(printable("đường dẫn dài", 6), "đường…");
        assert_eq!(json_string("a\"b\\\n"), "\"a\\\"b\\\\\\u000a\"");
    }

    #[test]
    fn live_processes_include_this_one() {
        let batch = Batch::collect(&mut MrmCpuTracker::new());
        let own = std::process::id() as i32;
        assert!(batch.rows().iter().any(|r| r.pid == own && r.footprint > 0));
    }
}
