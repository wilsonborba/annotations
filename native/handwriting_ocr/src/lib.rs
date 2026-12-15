//! Pure-Rust PP-OCRv5 stroke rasterization, CTC decode, archive unpacker and C-ABI bridge.
use anyhow::{Context, Result, anyhow};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use flate2::read::GzDecoder;
use ort::{ep, session::Session, value::Tensor};
use serde_json::{Value, json};
use std::{
    alloc::{Layout, alloc, dealloc},
    collections::HashMap,
    fs::{self, File},
    path::{Path, PathBuf},
    slice,
    sync::{Mutex, OnceLock},
    time::Instant,
};

const STROKE_SAMPLE_VERSION: u8 = 1;
const STROKE_PRESSURE_FLAG: u8 = 1;
const STROKE_TILT_FLAG: u8 = 2;
const READY_MARKER: &str = ".ready";

static ORT_INIT: OnceLock<std::result::Result<(), String>> = OnceLock::new();
static MODEL_CACHE: OnceLock<Mutex<HashMap<PathBuf, &'static PaddleRecognizer>>> = OnceLock::new();

#[derive(Clone, Debug)]
struct Polyline {
    points: Vec<(f32, f32)>,
    stroke_width: f32,
}

#[derive(Clone, Debug)]
struct InkItem {
    polylines: Vec<Polyline>,
    min_x: f32,
    min_y: f32,
    max_x: f32,
    max_y: f32,
}

#[derive(Clone, Debug, PartialEq)]
pub struct LineBitmap {
    pub id: String,
    pub width: usize,
    pub height: usize,
    pub rgb: Vec<u8>,
}

struct ScriptModel {
    session: Mutex<Session>,
    chars: Vec<String>,
}

pub struct PaddleRecognizer {
    latin: ScriptModel,
    thai: ScriptModel,
}

#[cfg(not(target_os = "ios"))]
fn find_ort_dylib() -> Option<PathBuf> {
    if let Ok(explicit) = std::env::var("ORT_DYLIB_PATH") {
        let p = PathBuf::from(explicit.trim());
        if p.is_file() {
            return Some(p);
        }
    }
    let candidates = [
        "/usr/lib/x86_64-linux-gnu/libonnxruntime.so",
        "/usr/lib/aarch64-linux-gnu/libonnxruntime.so",
        "/usr/local/lib/libonnxruntime.so",
        "/usr/lib/libonnxruntime.so",
    ];
    for c in candidates {
        let p = Path::new(c);
        if p.is_file() {
            return Some(p.to_path_buf());
        }
    }
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        for rel in [
            "lib/libonnxruntime.so",
            "libonnxruntime.so",
            "../Frameworks/libonnxruntime.dylib",
        ] {
            let p = dir.join(rel);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

fn init_ort() -> Result<()> {
    let res = ORT_INIT.get_or_init(|| {
        #[cfg(target_os = "ios")]
        {
            unsafe extern "C" {
                fn OrtGetApiBase() -> *const ort::sys::OrtApiBase;
            }
            let base = unsafe { OrtGetApiBase() };
            if base.is_null() {
                return Err("ONNX Runtime API is unavailable".to_string());
            }
            let api = unsafe { ((*base).GetApi)(ort::sys::ORT_API_VERSION) };
            if api.is_null() {
                return Err("ONNX Runtime API version is unsupported".to_string());
            }
            ort::set_api(unsafe { (*api).clone() });
            ort::init().commit();
            Ok(())
        }
        #[cfg(not(target_os = "ios"))]
        {
            let Some(dylib) = find_ort_dylib() else {
                return Err("ONNX Runtime dynamic library not found".to_string());
            };
            ort::init_from(&dylib)
                .map(|builder| {
                    builder.commit();
                })
                .map_err(|e| format!("Failed loading ONNX Runtime dynamic library: {e}"))
        }
    });
    res.clone().map_err(|e| anyhow!(e))
}

fn ort_err<R>(err: ort::Error<R>) -> anyhow::Error {
    anyhow!("{err}")
}

fn unzigzag(v: u64) -> i64 {
    ((v >> 1) as i64) ^ -((v & 1) as i64)
}

fn decode_stroke_samples(count: usize, data: &str) -> Result<(Vec<i64>, Vec<i64>)> {
    let bytes = URL_SAFE_NO_PAD
        .decode(data)
        .map_err(|_| anyhow!("Malformed base64 stroke samples"))?;
    if bytes.len() < 2
        || bytes[0] != STROKE_SAMPLE_VERSION
        || bytes[1] & !(STROKE_PRESSURE_FLAG | STROKE_TILT_FLAG) != 0
    {
        return Err(anyhow!("Malformed stroke sample header"));
    }
    let flags = bytes[1];
    let mut at = 2usize;
    let mut column = || -> Result<Vec<i64>> {
        let mut values = Vec::with_capacity(count);
        let mut last = 0i64;
        for _ in 0..count {
            let mut v = 0u64;
            let mut shift = 0u32;
            loop {
                let b = *bytes
                    .get(at)
                    .ok_or_else(|| anyhow!("Truncated stroke sample varint"))?;
                at += 1;
                if shift >= 64 || (shift == 63 && b > 1) {
                    return Err(anyhow!("Overflow in stroke sample varint"));
                }
                v |= u64::from(b & 0x7f) << shift;
                if b & 0x80 == 0 {
                    break;
                }
                shift += 7;
            }
            last = last
                .checked_add(unzigzag(v))
                .ok_or_else(|| anyhow!("Stroke delta overflow"))?;
            values.push(last);
        }
        Ok(values)
    };
    let x = column()?;
    let y = column()?;
    let _t = column()?;
    if flags & STROKE_PRESSURE_FLAG != 0 {
        let _ = column()?;
    }
    if flags & STROKE_TILT_FLAG != 0 {
        let _ = column()?;
    }
    if at != bytes.len() {
        return Err(anyhow!("Trailing bytes in stroke samples"));
    }
    Ok((x, y))
}

fn load_chars(config_path: &Path) -> Result<Vec<String>> {
    let raw = fs::read_to_string(config_path)
        .with_context(|| format!("Missing config {}", config_path.display()))?;
    let val: Value = serde_json::from_str(&raw)?;
    let arr = val["PostProcess"]["character_dict"]
        .as_array()
        .ok_or_else(|| anyhow!("Missing PostProcess.character_dict"))?;
    let mut out = Vec::with_capacity(arr.len());
    for entry in arr {
        out.push(
            entry
                .as_str()
                .ok_or_else(|| anyhow!("Non-string entry in character_dict"))?
                .to_string(),
        );
    }
    Ok(out)
}

fn load_script(script_dir: &Path) -> Result<ScriptModel> {
    let chars = load_chars(&script_dir.join("config.json"))?;
    let onnx_path = script_dir.join("recognizer.onnx");
    let session = Session::builder()
        .map_err(ort_err)?
        .with_execution_providers([ep::CPU::default().build()])
        .map_err(ort_err)?
        .with_intra_threads(4)
        .map_err(ort_err)?
        .commit_from_file(&onnx_path)
        .map_err(ort_err)
        .with_context(|| format!("Failed loading ONNX model {}", onnx_path.display()))?;
    Ok(ScriptModel {
        session: Mutex::new(session),
        chars,
    })
}

impl PaddleRecognizer {
    pub fn load(model_root: &Path) -> Result<Self> {
        init_ort()?;
        Ok(Self {
            latin: load_script(&model_root.join("latin"))?,
            thai: load_script(&model_root.join("thai"))?,
        })
    }

    pub fn recognize_lines(&self, language: &str, lines: &[LineBitmap]) -> Result<Vec<String>> {
        let model = if language == "th" {
            &self.thai
        } else {
            &self.latin
        };
        let mut guard = model
            .session
            .lock()
            .map_err(|_| anyhow!("Model lock poisoned"))?;
        let input_name = guard
            .inputs()
            .first()
            .map(|i| i.name().to_string())
            .ok_or_else(|| anyhow!("ONNX model missing input"))?;
        let mut results = Vec::new();
        for line in lines {
            let (tensor_width, tensor_data) = preprocess_bgr_nchw(line);
            let input_tensor = Tensor::from_array(([1usize, 3, 48, tensor_width], tensor_data))
                .map_err(ort_err)?;
            let outputs = guard
                .run(ort::inputs![input_name.as_str() => input_tensor])
                .map_err(ort_err)?;
            let (_, first) = outputs
                .iter()
                .next()
                .ok_or_else(|| anyhow!("ONNX model produced no outputs"))?;
            let (shape, probs) = first.try_extract_tensor::<f32>().map_err(ort_err)?;
            if shape.len() != 3 || shape[0] != 1 {
                return Err(anyhow!("Unexpected ONNX output shape"));
            }
            let time_steps = usize::try_from(shape[1])?;
            let vocab = usize::try_from(shape[2])?;
            let text = decode_ctc(probs, time_steps, vocab, &model.chars)?;
            let trimmed = text.trim();
            if !trimmed.is_empty() {
                results.push(trimmed.to_string());
            }
        }
        Ok(results)
    }
}

pub fn decode_ctc(
    probs: &[f32],
    time_steps: usize,
    vocab: usize,
    chars: &[String],
) -> Result<String> {
    let expected_vocab = chars.len() + 2;
    if vocab != expected_vocab || probs.len() < time_steps * vocab {
        return Err(anyhow!(
            "Paddle output alphabet does not match pinned metadata"
        ));
    }
    let mut prev: Option<usize> = None;
    let mut out = String::new();
    for t in 0..time_steps {
        let row = &probs[t * vocab..(t + 1) * vocab];
        let mut best_idx = 0usize;
        let mut best_val = f32::NEG_INFINITY;
        for (i, &val) in row.iter().enumerate() {
            if val > best_val {
                best_val = val;
                best_idx = i;
            }
        }
        if best_idx != 0 && prev != Some(best_idx) {
            if best_idx == chars.len() + 1 {
                out.push(' ');
            } else {
                out.push_str(&chars[best_idx - 1]);
            }
        }
        prev = Some(best_idx);
    }
    Ok(out)
}

pub fn preprocess_bgr_nchw(line: &LineBitmap) -> (usize, Vec<f32>) {
    let img_w = line.width.max(1) as f32;
    let img_h = line.height.max(1) as f32;
    let width = ((48.0 * img_w / img_h) as usize).clamp(320, 3200);
    let resized_width = ((48.0 * img_w / img_h).ceil() as usize).min(width).max(1);
    let plane_size = 48 * width;
    let mut out = vec![0.0f32; 3 * plane_size];

    let x_scale =
        (line.width.saturating_sub(1)) as f32 / (resized_width.saturating_sub(1).max(1)) as f32;
    let y_scale = (line.height.saturating_sub(1)) as f32 / 47.0;

    for dy in 0..48 {
        let sy = (dy as f32 * y_scale).clamp(0.0, (line.height - 1) as f32);
        let y0 = sy.floor() as usize;
        let y1 = (y0 + 1).min(line.height - 1);
        let wy = sy - y0 as f32;
        for dx in 0..resized_width {
            let sx = (dx as f32 * x_scale).clamp(0.0, (line.width - 1) as f32);
            let x0 = sx.floor() as usize;
            let x1 = (x0 + 1).min(line.width - 1);
            let wx = sx - x0 as f32;

            let idx00 = (y0 * line.width + x0) * 3;
            let idx10 = (y0 * line.width + x1) * 3;
            let idx01 = (y1 * line.width + x0) * 3;
            let idx11 = (y1 * line.width + x1) * 3;

            for (dst_c, src_c) in [(0usize, 2usize), (1usize, 1usize), (2usize, 0usize)] {
                let p00 = line.rgb[idx00 + src_c] as f32;
                let p10 = line.rgb[idx10 + src_c] as f32;
                let p01 = line.rgb[idx01 + src_c] as f32;
                let p11 = line.rgb[idx11 + src_c] as f32;
                let top = p00 + (p10 - p00) * wx;
                let bot = p01 + (p11 - p01) * wx;
                let val = top + (bot - top) * wy;
                out[dst_c * plane_size + dy * width + dx] = ((val / 255.0) - 0.5) / 0.5;
            }
        }
    }
    (width, out)
}

fn extract_node_points(item: &Value) -> Vec<(f32, f32)> {
    item.get("nodes")
        .and_then(Value::as_array)
        .map(|nodes| {
            nodes
                .iter()
                .filter_map(|n| {
                    let x = n.get("x").and_then(Value::as_f64)? as f32 / 100.0;
                    let y = n.get("y").and_then(Value::as_f64)? as f32 / 100.0;
                    Some((x, y))
                })
                .collect()
        })
        .unwrap_or_default()
}

fn extract_item(item: &Value) -> Option<InkItem> {
    let kind = item.get("kind").and_then(Value::as_str)?;
    let width = item.get("width").and_then(Value::as_f64).unwrap_or(2.0) as f32;
    let mut polylines = Vec::new();
    match kind {
        "stroke" => {
            let mut pts = Vec::new();
            if let Some(samples) = item.get("samples")
                && let (Some(count), Some(data)) = (
                    samples.get("count").and_then(Value::as_u64),
                    samples.get("data").and_then(Value::as_str),
                )
                && let Ok((xs, ys)) = decode_stroke_samples(count as usize, data)
            {
                for (x, y) in xs.iter().zip(ys.iter()) {
                    pts.push((*x as f32 / 100.0, *y as f32 / 100.0));
                }
            }
            if pts.is_empty() {
                pts = extract_node_points(item);
            }
            if pts.is_empty() {
                return None;
            }
            polylines.push(Polyline {
                points: pts,
                stroke_width: width.max(1.5),
            });
        }
        "shape" => {
            let shape = item.get("shape").and_then(Value::as_str).unwrap_or("");
            let pts = match shape {
                "rectangle" => {
                    let x = item.get("x").and_then(Value::as_f64)? as f32;
                    let y = item.get("y").and_then(Value::as_f64)? as f32;
                    let w = item.get("width").and_then(Value::as_f64)? as f32;
                    let h = item.get("height").and_then(Value::as_f64)? as f32;
                    vec![(x, y), (x + w, y), (x + w, y + h), (x, y + h), (x, y)]
                }
                "circle" => {
                    let cx = item["center"].get("x").and_then(Value::as_f64)? as f32;
                    let cy = item["center"].get("y").and_then(Value::as_f64)? as f32;
                    let r = item.get("radius").and_then(Value::as_f64)? as f32;
                    (0..=24)
                        .map(|i| {
                            let angle = (i as f32 / 24.0) * std::f32::consts::TAU;
                            (cx + r * angle.cos(), cy + r * angle.sin())
                        })
                        .collect()
                }
                "triangle" => {
                    let mut p: Vec<(f32, f32)> = item
                        .get("points")
                        .and_then(Value::as_array)?
                        .iter()
                        .filter_map(|pt| {
                            Some((
                                pt.get("x").and_then(Value::as_f64)? as f32,
                                pt.get("y").and_then(Value::as_f64)? as f32,
                            ))
                        })
                        .collect();
                    if let Some(&first) = p.first() {
                        p.push(first);
                    }
                    p
                }
                _ => {
                    let mut p = extract_node_points(item);
                    if item.get("closed").and_then(Value::as_bool) == Some(true)
                        && let Some(&first) = p.first()
                    {
                        p.push(first);
                    }
                    p
                }
            };
            if pts.is_empty() {
                return None;
            }
            polylines.push(Polyline {
                points: pts,
                stroke_width: 2.0,
            });
        }
        _ => return None,
    }

    let (mut min_x, mut min_y, mut max_x, mut max_y) = (
        f32::INFINITY,
        f32::INFINITY,
        f32::NEG_INFINITY,
        f32::NEG_INFINITY,
    );
    for pl in &polylines {
        for &(x, y) in &pl.points {
            min_x = min_x.min(x);
            min_y = min_y.min(y);
            max_x = max_x.max(x);
            max_y = max_y.max(y);
        }
    }
    if !min_x.is_finite() {
        return None;
    }
    Some(InkItem {
        polylines,
        min_x,
        min_y,
        max_x,
        max_y,
    })
}

fn draw_disc(rgb: &mut [u8], w: usize, h: usize, cx: f32, cy: f32, radius: f32) {
    let r_ceil = radius.ceil() as i32;
    let r2 = radius * radius;
    let x0 = (cx.floor() as i32 - r_ceil).max(0);
    let x1 = (cx.ceil() as i32 + r_ceil).min(w as i32 - 1);
    let y0 = (cy.floor() as i32 - r_ceil).max(0);
    let y1 = (cy.ceil() as i32 + r_ceil).min(h as i32 - 1);
    for y in y0..=y1 {
        for x in x0..=x1 {
            let dx = x as f32 - cx;
            let dy = y as f32 - cy;
            if dx * dx + dy * dy <= r2 {
                let idx = ((y as usize) * w + (x as usize)) * 3;
                rgb[idx] = 0;
                rgb[idx + 1] = 0;
                rgb[idx + 2] = 0;
            }
        }
    }
}

fn render_group(id: String, group: &[InkItem]) -> LineBitmap {
    let min_x = group.iter().map(|i| i.min_x).fold(f32::INFINITY, f32::min);
    let min_y = group.iter().map(|i| i.min_y).fold(f32::INFINITY, f32::min);
    let max_x = group
        .iter()
        .map(|i| i.max_x)
        .fold(f32::NEG_INFINITY, f32::max);
    let max_y = group
        .iter()
        .map(|i| i.max_y)
        .fold(f32::NEG_INFINITY, f32::max);

    let span_x = (max_x - min_x).max(4.0);
    let span_y = (max_y - min_y).max(4.0);
    let scale = (36.0 / span_y).clamp(0.5, 4.0);
    let pad = 8.0f32;
    let width = ((span_x * scale + 2.0 * pad).ceil() as usize).clamp(48, 2800);
    let height = ((span_y * scale + 2.0 * pad).ceil() as usize).clamp(48, 256);
    let mut rgb = vec![255u8; width * height * 3];

    for item in group {
        for pl in &item.polylines {
            let radius = ((pl.stroke_width * scale) * 0.5).clamp(1.2, 4.5);
            if pl.points.len() == 1 {
                let (x, y) = pl.points[0];
                draw_disc(
                    &mut rgb,
                    width,
                    height,
                    (x - min_x) * scale + pad,
                    (y - min_y) * scale + pad,
                    radius,
                );
                continue;
            }
            for win in pl.points.windows(2) {
                let x0 = (win[0].0 - min_x) * scale + pad;
                let y0 = (win[0].1 - min_y) * scale + pad;
                let x1 = (win[1].0 - min_x) * scale + pad;
                let y1 = (win[1].1 - min_y) * scale + pad;
                let dist = ((x1 - x0).powi(2) + (y1 - y0).powi(2)).sqrt();
                let steps = (dist / 0.75).ceil().max(1.0) as usize;
                for s in 0..=steps {
                    let t = s as f32 / steps as f32;
                    draw_disc(
                        &mut rgb,
                        width,
                        height,
                        x0 + (x1 - x0) * t,
                        y0 + (y1 - y0) * t,
                        radius,
                    );
                }
            }
        }
    }

    LineBitmap {
        id,
        width,
        height,
        rgb,
    }
}

pub fn parse_ink_lines(doc: &Value) -> Vec<LineBitmap> {
    let mut items: Vec<InkItem> = doc
        .get("items")
        .and_then(Value::as_array)
        .map(|arr| arr.iter().filter_map(extract_item).collect())
        .unwrap_or_default();
    if items.is_empty() {
        return Vec::new();
    }

    items.sort_by(|a, b| {
        let ay = 0.5 * (a.min_y + a.max_y);
        let by = 0.5 * (b.min_y + b.max_y);
        ay.total_cmp(&by).then_with(|| a.min_x.total_cmp(&b.min_x))
    });

    let mut heights: Vec<f32> = items.iter().map(|i| (i.max_y - i.min_y).max(4.0)).collect();
    heights.sort_by(f32::total_cmp);
    let median_h = heights[heights.len() / 2].max(10.0);

    let mut lines: Vec<Vec<InkItem>> = Vec::new();
    let mut line_y_range: Vec<(f32, f32)> = Vec::new();

    for item in items {
        let mut matched = None;
        for (idx, &(ly_min, ly_max)) in line_y_range.iter().enumerate() {
            let overlaps =
                item.min_y <= ly_max + median_h * 0.35 && item.max_y >= ly_min - median_h * 0.35;
            if overlaps {
                matched = Some(idx);
                break;
            }
        }
        if let Some(idx) = matched {
            line_y_range[idx].0 = line_y_range[idx].0.min(item.min_y);
            line_y_range[idx].1 = line_y_range[idx].1.max(item.max_y);
            lines[idx].push(item);
        } else {
            line_y_range.push((item.min_y, item.max_y));
            lines.push(vec![item]);
        }
    }

    lines
        .into_iter()
        .enumerate()
        .map(|(i, mut group)| {
            group.sort_by(|a, b| a.min_x.total_cmp(&b.min_x));
            render_group(format!("line-{}", i + 1), &group)
        })
        .collect()
}

fn ensure_unpacked_archive(archive_path: &Path) -> Result<PathBuf> {
    let dir_name = archive_path
        .file_name()
        .and_then(|n| n.to_str())
        .map(|n| format!("{n}.unpacked"))
        .ok_or_else(|| anyhow!("Invalid model file path"))?;
    let target_dir = archive_path
        .parent()
        .ok_or_else(|| anyhow!("Model file missing parent dir"))?
        .join(dir_name);
    let ready = target_dir.join(READY_MARKER);
    if ready.is_file() {
        return Ok(target_dir);
    }

    let unpack_dir = target_dir.with_extension("unpacking");
    if unpack_dir.exists() {
        fs::remove_dir_all(&unpack_dir)?;
    }
    fs::create_dir_all(&unpack_dir)?;

    let file = File::open(archive_path)?;
    let gz = GzDecoder::new(file);
    let mut archive = tar::Archive::new(gz);
    for entry in archive.entries()? {
        let mut entry = entry?;
        let rel = entry.path()?.to_path_buf();
        if rel.is_absolute()
            || rel
                .components()
                .any(|c| matches!(c, std::path::Component::ParentDir))
        {
            return Err(anyhow!("Unsafe archive entry path"));
        }
        let dest = unpack_dir.join(&rel);
        if entry.header().entry_type().is_dir() {
            fs::create_dir_all(&dest)?;
        } else if entry.header().entry_type().is_file() {
            if let Some(parent) = dest.parent() {
                fs::create_dir_all(parent)?;
            }
            entry.unpack(&dest)?;
        }
    }
    fs::write(unpack_dir.join(READY_MARKER), b"ok\n")?;
    if target_dir.exists() {
        fs::remove_dir_all(&target_dir)?;
    }
    fs::rename(&unpack_dir, &target_dir)?;
    Ok(target_dir)
}

fn recognizer_for(model_root: &Path) -> Result<&'static PaddleRecognizer> {
    let cache = MODEL_CACHE.get_or_init(|| Mutex::new(HashMap::new()));
    let mut guard = cache.lock().map_err(|_| anyhow!("Cache lock poisoned"))?;
    if let Some(&existing) = guard.get(model_root) {
        return Ok(existing);
    }
    let loaded = Box::leak(Box::new(PaddleRecognizer::load(model_root)?));
    guard.insert(model_root.to_path_buf(), loaded);
    Ok(loaded)
}

pub fn recognize_payload(payload_json: &str) -> Result<Value> {
    let input: Value = serde_json::from_str(payload_json)?;
    let model_path = input["model_path"]
        .as_str()
        .ok_or_else(|| anyhow!("Missing model_path"))?;
    let language = input["language"]
        .as_str()
        .ok_or_else(|| anyhow!("Missing language"))?;
    let document = input
        .get("document")
        .ok_or_else(|| anyhow!("Missing document"))?;

    let started = Instant::now();
    let archive = Path::new(model_path);
    let model_root = if archive.is_dir() {
        archive.to_path_buf()
    } else {
        ensure_unpacked_archive(archive)?
    };
    let manifest: Value =
        serde_json::from_str(&fs::read_to_string(model_root.join("manifest.json"))?)?;
    let runtime_version = manifest["release_id"]
        .as_str()
        .or_else(|| manifest["version"].as_str())
        .unwrap_or("1.0.0")
        .to_string();

    let recognizer = recognizer_for(&model_root)?;
    let lines = parse_ink_lines(document);
    let recognized = recognizer.recognize_lines(language, &lines)?;
    let elapsed_ms = i64::try_from(started.elapsed().as_millis()).unwrap_or(i64::MAX);

    let blocks: Vec<Value> = recognized
        .into_iter()
        .enumerate()
        .map(|(i, text)| {
            json!({
                "id": format!("b{}", i + 1),
                "kind": "paragraph",
                "spans": [{"text": text}],
            })
        })
        .collect();

    Ok(json!({
        "document": {"blocks": blocks},
        "runtime_name": "paddleocr-v5",
        "runtime_version": runtime_version,
        "elapsed_ms": elapsed_ms,
    }))
}

#[unsafe(no_mangle)]
pub extern "C" fn asodya_ocr_ping() -> i32 {
    42
}

#[unsafe(no_mangle)]
pub extern "C" fn asodya_ocr_is_available() -> i32 {
    i32::from(init_ort().is_ok())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_ocr_alloc(len: usize) -> *mut u8 {
    let size = len.max(1);
    let layout = Layout::from_size_align(size, 8).unwrap();
    unsafe { alloc(layout) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_ocr_free_buffer(ptr: *mut u8, len: usize) {
    if ptr.is_null() {
        return;
    }
    let size = len.max(1);
    let layout = Layout::from_size_align(size, 8).unwrap();
    unsafe { dealloc(ptr, layout) }
}

/// Runs recognition on a JSON request buffer and returns a heap buffer on success.
/// # Safety
/// Caller must pass valid `payload_ptr` of `payload_len` UTF-8 bytes and non-null `out_ptr`/`out_len`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_ocr_recognize(
    payload_ptr: *const u8,
    payload_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if payload_ptr.is_null() || out_ptr.is_null() || out_len.is_null() {
        return 1;
    }
    let slice = unsafe { slice::from_raw_parts(payload_ptr, payload_len) };
    let Ok(payload) = std::str::from_utf8(slice) else {
        return 2;
    };
    let result = std::panic::catch_unwind(|| recognize_payload(payload));
    match result {
        Ok(Ok(value)) => {
            let bytes = value.to_string().into_bytes();
            let len = bytes.len();
            let buf = unsafe { asodya_ocr_alloc(len) };
            if buf.is_null() {
                return 3;
            }
            unsafe {
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf, len);
                *out_ptr = buf;
                *out_len = len;
            }
            0
        }
        _ => 4,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ctc_decode_collapses_repeats_and_blanks() {
        let dict = vec!["a".to_string(), "b".to_string(), "c".to_string()];
        let vocab = dict.len() + 2;
        let frames = [1usize, 1, 0, 2, 4, 3];
        let mut probs = vec![-10.0f32; frames.len() * vocab];
        for (t, &idx) in frames.iter().enumerate() {
            probs[t * vocab + idx] = 10.0;
        }
        assert_eq!(
            decode_ctc(&probs, frames.len(), vocab, &dict).unwrap(),
            "ab c"
        );
    }

    #[test]
    fn ink_lines_and_preprocessing_shape() {
        let doc = json!({
            "page": {"width": 1000, "background": {"kind": "blank"}},
            "items": [
                {"id": "s1", "kind": "stroke", "tool": "round", "brush_version": 1,
                    "width": 2, "color": "#000000FF", "opacity": 1,
                    "samples": {"count": 2, "data": "AQACAQGAAQAQ"},
                    "nodes": [{"x": 100, "y": 500, "mode": "independent", "corner": false, "sample": 0},
                              {"x": 400, "y": 520, "mode": "independent", "corner": false, "sample": 1}]}
            ]
        });
        let lines = parse_ink_lines(&doc);
        assert_eq!(lines.len(), 1);
        let (w, tensor) = preprocess_bgr_nchw(&lines[0]);
        assert!((320..=3200).contains(&w));
        assert_eq!(tensor.len(), 3 * 48 * w);
    }
}
