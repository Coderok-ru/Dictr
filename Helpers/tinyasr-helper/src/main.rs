//! tinyasr-helper: отдельный процесс Dictr для живого распознавания речи через tinyasr (GPL-3.0-or-later).
//!
//! Протокол (stdin → stdout):
//! - при запуске загружает модели и пишет `{"ok":true,"langs":[...]}` или `{"error":"..."}`;
//! - запрос: строка `transcribe <lang>\n` (`auto` — модель выбирает язык сама);
//! - затем звук: моно f32 LE 16 кГц, до метки `END_MARK` (завершить) или `CANCEL_MARK` (отменить);
//! - ответы: `{"committed":"...","volatile":"..."}` во время речи, `{"final":"..."}` или `{"cancelled":true}` в конце.

use std::fs;
use std::io::{self, BufRead, BufReader, ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Instant;

use tinyasr::{Event, Files, Models, Options, Session, Word};

const END_MARK: u32 = 0x7fc0_dead;
const CANCEL_MARK: u32 = 0x7fc0_beef;
const LEAD_IN_SAMPLES: usize = 3_200;
const PUSH_SAMPLES: usize = 3_200;
const REQUEST_LIMIT: usize = 256;

struct Config {
    models: PathBuf,
    model: String,
    threads: usize,
}

fn parse_args() -> Result<Config, String> {
    let mut config = Config { models: PathBuf::new(), model: "en-ru-uk".into(), threads: 1 };
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        let value = args.next().ok_or_else(|| format!("missing value for {arg}"))?;
        match arg.as_str() {
            "--models" => config.models = PathBuf::from(value),
            "--model" => config.model = value,
            "--threads" => config.threads = value.parse().map_err(|_| "bad --threads".to_string())?,
            _ => return Err(format!("unknown argument {arg}")),
        }
    }
    if config.models.as_os_str().is_empty() {
        return Err("usage: tinyasr-helper --models <dir> [--model en-ru-uk] [--threads n]".into());
    }
    Ok(config)
}

fn load(config: &Config) -> Result<Models, String> {
    let read = |path: &Path| fs::read(path).map_err(|error| format!("{}: {error}", path.display()));
    let asr = read(&config.models.join(format!("{}.tzf", config.model)))?;
    let vad = read(&config.models.join("silero_vad.onnx"))?;
    let mut models = Models::load(Files { asr: &asr, vad: &vad }).map_err(String::from)?;
    if let Ok(para) = fs::read(config.models.join("tinypar.tpar")) {
        if let Err(reason) = models.set_para(Some(&para)) {
            eprintln!("tinyasr-helper: paragraph model ignored: {reason}");
        }
    }
    models.set_threads(config.threads.max(1));
    Ok(models)
}

fn escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('"');
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            ch if (ch as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", ch as u32)),
            ch => out.push(ch),
        }
    }
    out.push('"');
    out
}

fn send(out: &mut impl Write, line: &str) -> io::Result<()> {
    out.write_all(line.as_bytes())?;
    out.write_all(b"\n")?;
    out.flush()
}

fn join(words: &[Word], into: &mut String) {
    for word in words {
        if !into.is_empty() && !word.join && !into.ends_with('\n') {
            into.push(' ');
        }
        into.push_str(&word.text);
    }
}

#[derive(Default)]
struct Transcript {
    committed: String,
    volatile: String,
    sent: Option<(String, String)>,
}

impl Transcript {
    fn apply(&mut self, events: Vec<Event>) {
        for event in events {
            match event {
                Event::Commit(words) => {
                    join(&words, &mut self.committed);
                    self.volatile.clear();
                }
                Event::Replace(words) => {
                    self.committed.clear();
                    join(&words, &mut self.committed);
                    self.volatile.clear();
                }
                Event::Partial { open, tail } => {
                    self.volatile.clear();
                    join(&open, &mut self.volatile);
                    join(&tail, &mut self.volatile);
                }
                Event::Language(_) | Event::Eou { .. } => {}
            }
        }
    }

    fn update(&mut self) -> Option<String> {
        let current = (self.committed.clone(), self.volatile.clone());
        if self.sent.as_ref() == Some(&current) || (self.sent.is_none() && current.0.is_empty() && current.1.is_empty()) {
            return None;
        }
        let line = format!("{{\"committed\":{},\"volatile\":{}}}", escape(&current.0), escape(&current.1));
        self.sent = Some(current);
        Some(line)
    }

    fn text(&self) -> String {
        let mut text = self.committed.clone();
        if !self.volatile.is_empty() {
            if !text.is_empty() {
                text.push(' ');
            }
            text.push_str(&self.volatile);
        }
        text.trim().to_string()
    }
}

enum Outcome {
    Finished,
    Cancelled,
}

/// Читает запрос `transcribe <lang>`; `None` — stdin закрыт.
fn read_request(input: &mut impl BufRead) -> io::Result<Option<String>> {
    let mut line = String::new();
    if input.by_ref().take(REQUEST_LIMIT as u64).read_line(&mut line)? == 0 {
        return Ok(None);
    }
    Ok(Some(line.trim().to_string()))
}

fn run_session(models: &Models, lang: &str, input: &mut impl Read, out: &mut impl Write) -> io::Result<()> {
    let started = Instant::now();
    let options = Options { clock: Some(Box::new(move || started.elapsed().as_secs_f64())), ..Options::default() };
    let langs: Vec<&str> = if lang == "auto" { Vec::new() } else { vec![lang] };
    let mut session = Session::new(models, &langs, options);
    let mut transcript = Transcript::default();
    transcript.apply(session.push(&[0.0; LEAD_IN_SAMPLES]));

    let mut samples: Vec<f32> = Vec::with_capacity(PUSH_SAMPLES);
    let mut word = [0u8; 4];
    let outcome = loop {
        if let Err(error) = input.read_exact(&mut word) {
            return Err(error);
        }
        let bits = u32::from_le_bytes(word);
        match bits {
            END_MARK => break Outcome::Finished,
            CANCEL_MARK => break Outcome::Cancelled,
            _ => {
                let sample = f32::from_bits(bits);
                samples.push(if sample.is_finite() { sample.clamp(-1.0, 1.0) } else { 0.0 });
            }
        }
        if samples.len() >= PUSH_SAMPLES {
            transcript.apply(session.push(&samples));
            samples.clear();
            if let Some(line) = transcript.update() {
                send(out, &line)?;
            }
        }
    };

    match outcome {
        Outcome::Cancelled => send(out, "{\"cancelled\":true}"),
        Outcome::Finished => {
            if !samples.is_empty() {
                transcript.apply(session.push(&samples));
            }
            transcript.apply(session.finish());
            send(out, &format!("{{\"final\":{}}}", escape(&transcript.text())))
        }
    }
}

fn main() -> ExitCode {
    let stdout = io::stdout();
    let mut out = stdout.lock();

    let config = match parse_args() {
        Ok(config) => config,
        Err(message) => {
            let _ = send(&mut out, &format!("{{\"error\":{}}}", escape(&message)));
            return ExitCode::FAILURE;
        }
    };
    let models = match load(&config) {
        Ok(models) => models,
        Err(message) => {
            let _ = send(&mut out, &format!("{{\"error\":{}}}", escape(&message)));
            return ExitCode::FAILURE;
        }
    };
    let langs: Vec<String> = models.langs().iter().map(|code| escape(code)).collect();
    if send(&mut out, &format!("{{\"ok\":true,\"langs\":[{}]}}", langs.join(","))).is_err() {
        return ExitCode::FAILURE;
    }

    let mut input = BufReader::with_capacity(64 * 1024, io::stdin().lock());
    loop {
        let request = match read_request(&mut input) {
            Ok(Some(request)) => request,
            Ok(None) => return ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("tinyasr-helper: stdin: {error}");
                return ExitCode::FAILURE;
            }
        };
        let Some(lang) = request.strip_prefix("transcribe ").map(str::trim).filter(|lang| !lang.is_empty()) else {
            eprintln!("tinyasr-helper: bad request {request:?}");
            return ExitCode::FAILURE;
        };
        match run_session(&models, lang, &mut input, &mut out) {
            Ok(()) => {}
            Err(error) if error.kind() == ErrorKind::UnexpectedEof => return ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("tinyasr-helper: {error}");
                return ExitCode::FAILURE;
            }
        }
    }
}
