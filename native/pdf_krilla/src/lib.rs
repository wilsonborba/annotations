use icu_segmenter::LineSegmenter;
use krilla::Data;
use krilla::Document;
use krilla::color::rgb;
use krilla::geom::{PathBuilder, Point, Rect, Transform};
use krilla::num::NormalizedF32;
use krilla::page::PageSettings;
use krilla::paint::{Fill, FillRule, Stroke};
use krilla::text::{Font, TextDirection};
use serde::Deserialize;
use std::slice;

mod text;
pub use text::{Line, Metrics, PdfSpan, layout};

#[derive(Debug, Deserialize)]
pub struct PdfSpikeModel {
    pub pages: Vec<PdfSpikePage>,
}

#[derive(Debug, Deserialize)]
pub struct PdfSpikePage {
    pub width: f32,
    pub height: f32,
    pub runs: Vec<PdfSpikeTextRun>,
    #[serde(default)]
    pub strokes: Vec<Vec<[f32; 2]>>,
}

#[derive(Debug, Deserialize)]
pub struct PdfSpikeTextRun {
    pub text: String,
    pub x: f32,
    pub y: f32,
    pub max_width: f32,
    pub font_size: f32,
    pub line_height: f32,
}

#[derive(Debug, Deserialize)]
pub struct PdfDocumentInput {
    #[serde(default)]
    pub title: Option<String>,
    pub paper_width: f32,
    pub paper_height: f32,
    #[serde(default = "default_margin")]
    pub margin: f32,
    #[serde(default)]
    pub margin_left: Option<f32>,
    #[serde(default)]
    pub margin_top: Option<f32>,
    #[serde(default)]
    pub margin_right: Option<f32>,
    #[serde(default)]
    pub margin_bottom: Option<f32>,
    /// "pages" (Original fixed-position pages) or "flow" (Typed flowing blocks).
    pub mode: String,
    #[serde(default)]
    pub pages: Vec<PdfInputPage>,
    #[serde(default)]
    pub blocks: Vec<PdfFlowBlock>,
}

fn default_margin() -> f32 {
    36.0
}

#[derive(Debug, Deserialize)]
pub struct PdfInputPage {
    #[serde(default)]
    pub rects: Vec<PdfRectItem>,
    #[serde(default)]
    pub strokes: Vec<PdfStrokeItem>,
    #[serde(default)]
    pub fills: Vec<PdfFillItem>,
    #[serde(default)]
    pub runs: Vec<PdfTextRun>,
}

/// One filled ink outline (a stroke or a shape line or fill) drawn as ONE
/// path with the non-zero rule, so a stroke that crosses itself keeps one
/// opacity. `argb` is 0xAARRGGBB with the item opacity already applied.
#[derive(Debug, Deserialize)]
pub struct PdfFillItem {
    pub pieces: Vec<Vec<[f32; 2]>>,
    pub argb: u32,
}

#[derive(Debug, Deserialize)]
pub struct PdfRectItem {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    #[serde(default = "default_border_width")]
    pub stroke_width: f32,
    #[serde(default = "default_border_gray")]
    pub gray: u8,
}

fn default_border_width() -> f32 {
    0.8
}

fn default_border_gray() -> u8 {
    170
}

#[derive(Debug, Deserialize)]
pub struct PdfStrokeItem {
    pub points: Vec<[f32; 2]>,
    #[serde(default = "default_stroke_width")]
    pub width: f32,
}

fn default_stroke_width() -> f32 {
    1.2
}

#[derive(Debug, Deserialize)]
pub struct PdfTextRun {
    pub text: String,
    pub x: f32,
    pub y: f32,
    pub max_width: f32,
    pub font_size: f32,
    pub line_height: f32,
    #[serde(default)]
    pub bold: bool,
    #[serde(default)]
    pub muted: bool,
    /// Styled spans (annotations#42). With spans, [y] is the top of the
    /// first line and line heights come from the font; without, [y] is the
    /// first baseline and [line_height] the line step.
    #[serde(default)]
    pub spans: Vec<PdfSpan>,
}

#[derive(Debug, Deserialize)]
pub struct PdfFlowBlock {
    #[serde(default)]
    pub kind: String,
    pub text: String,
    pub font_size: f32,
    pub line_height: f32,
    #[serde(default)]
    pub bold: bool,
    #[serde(default)]
    pub muted: bool,
    #[serde(default)]
    pub keep_with_next: bool,
    #[serde(default)]
    pub space_after: f32,
    /// Styled spans; empty means [text] in the block style.
    #[serde(default)]
    pub spans: Vec<PdfSpan>,
}

const MUTED_INK: u32 = 0xFF5F_5F5F;

fn plain_spans(text: &str, size: f32, bold: bool, muted: bool) -> Vec<PdfSpan> {
    vec![PdfSpan {
        text: text.to_string(),
        size,
        bold,
        italic: false,
        strike: false,
        argb: if muted {
            MUTED_INK
        } else {
            text::default_ink()
        },
    }]
}

/// Draws one laid out line with its baseline at [baseline]: each piece in
/// its span's font, size and color; italic as an oblique of the embedded
/// face (no italic face is embedded); strikethrough as a filled bar.
fn draw_line(
    surface: &mut krilla::surface::Surface<'_>,
    fonts: (&Font, &Font),
    m: &Metrics,
    spans: &[PdfSpan],
    line: &Line,
    x: f32,
    baseline: f32,
) {
    surface.set_stroke(None);
    for p in &line.pieces {
        let s = &spans[p.span];
        let font = if s.bold { fonts.1 } else { fonts.0 };
        let a = ((s.argb >> 24) & 0xFF) as f32 / 255.0;
        let color = rgb::Color::new(
            ((s.argb >> 16) & 0xFF) as u8,
            ((s.argb >> 8) & 0xFF) as u8,
            (s.argb & 0xFF) as u8,
        );
        let fill = Fill {
            paint: color.into(),
            opacity: NormalizedF32::new(a).unwrap_or(NormalizedF32::ONE),
            rule: FillRule::NonZero,
        };
        surface.set_fill(Some(fill.clone()));
        let px = x + p.x;
        if s.italic {
            // Slant about the baseline: x' = x + 0.2 * (baseline - y).
            surface.push_transform(&Transform::from_row(
                1.0,
                0.0,
                -0.2,
                1.0,
                0.2 * baseline,
                0.0,
            ));
        }
        surface.draw_text(
            Point::from_xy(px, baseline),
            font.clone(),
            s.size,
            &p.text,
            false,
            TextDirection::Auto,
        );
        if s.italic {
            surface.pop();
        }
        if s.strike {
            let (offset, thick) = m.strikeout(s.bold, s.size);
            let mut pb = PathBuilder::new();
            if let Some(r) = Rect::from_xywh(px, baseline - offset - thick / 2.0, p.width, thick) {
                pb.push_rect(r);
                if let Some(path) = pb.finish() {
                    surface.set_fill(Some(fill));
                    surface.draw_path(&path);
                }
            }
        }
    }
}

/// Breaks [text] into lines at ICU/UAX#14 word/line boundaries (supporting Thai without spaces)
/// so no word is cut in the middle when fitting within [max_width].
pub fn break_lines_thai_safe(text: &str, max_width: f32, approx_char_width: f32) -> Vec<String> {
    let segmenter = LineSegmenter::new_auto(Default::default());
    let mut lines = Vec::new();
    for para in text.split('\n') {
        let breaks: Vec<usize> = segmenter.segment_str(para).collect();
        let mut current = String::new();
        let mut prev = 0usize;
        for &b in &breaks {
            if b <= prev {
                continue;
            }
            let seg = &para[prev..b];
            let next_w = (current.chars().count() + seg.chars().count()) as f32 * approx_char_width;
            if !current.is_empty() && next_w > max_width {
                lines.push(current.trim_end().to_string());
                current = seg.to_string();
            } else {
                current.push_str(seg);
            }
            prev = b;
        }
        if !current.is_empty() || para.is_empty() {
            lines.push(current.trim_end().to_string());
        }
    }
    lines
}

fn draw_rect_border(surface: &mut krilla::surface::Surface<'_>, r: &PdfRectItem) {
    let mut pb = PathBuilder::new();
    pb.move_to(r.x, r.y);
    pb.line_to(r.x + r.width, r.y);
    pb.line_to(r.x + r.width, r.y + r.height);
    pb.line_to(r.x, r.y + r.height);
    pb.close();
    if let Some(path) = pb.finish() {
        surface.set_fill(None);
        surface.set_stroke(Some(Stroke {
            paint: rgb::Color::new(r.gray, r.gray, r.gray).into(),
            width: r.stroke_width,
            ..Default::default()
        }));
        surface.draw_path(&path);
    }
}

fn draw_stroke_poly(surface: &mut krilla::surface::Surface<'_>, s: &PdfStrokeItem) {
    if s.points.len() < 2 {
        return;
    }
    let mut pb = PathBuilder::new();
    pb.move_to(s.points[0][0], s.points[0][1]);
    for pt in &s.points[1..] {
        pb.line_to(pt[0], pt[1]);
    }
    if let Some(path) = pb.finish() {
        surface.set_fill(None);
        surface.set_stroke(Some(Stroke {
            paint: rgb::Color::new(45, 58, 72).into(),
            width: s.width,
            ..Default::default()
        }));
        surface.draw_path(&path);
    }
}

fn draw_fill(surface: &mut krilla::surface::Surface<'_>, f: &PdfFillItem) {
    let mut pb = PathBuilder::new();
    for piece in &f.pieces {
        if piece.len() < 3 {
            continue;
        }
        pb.move_to(piece[0][0], piece[0][1]);
        for pt in &piece[1..] {
            pb.line_to(pt[0], pt[1]);
        }
        pb.close();
    }
    let alpha = ((f.argb >> 24) & 0xFF) as f32 / 255.0;
    let (r, g, b) = (
        ((f.argb >> 16) & 0xFF) as u8,
        ((f.argb >> 8) & 0xFF) as u8,
        (f.argb & 0xFF) as u8,
    );
    if let (Some(path), Some(opacity)) = (pb.finish(), NormalizedF32::new(alpha)) {
        surface.set_stroke(None);
        surface.set_fill(Some(Fill {
            paint: rgb::Color::new(r, g, b).into(),
            opacity,
            rule: FillRule::NonZero,
        }));
        surface.draw_path(&path);
    }
}

fn draw_text_line(
    surface: &mut krilla::surface::Surface<'_>,
    font: &Font,
    font_size: f32,
    x: f32,
    y: f32,
    line: &str,
    muted: bool,
) {
    // Clear stroke so glyphs are filled at true Regular/Bold weight instead of
    // inheriting a path stroke (which made text appear artificially heavy).
    surface.set_stroke(None);
    let color = if muted {
        rgb::Color::new(95, 95, 95)
    } else {
        rgb::Color::new(22, 22, 22)
    };
    surface.set_fill(Some(Fill {
        paint: color.into(),
        ..Default::default()
    }));
    surface.draw_text(
        Point::from_xy(x, y),
        font.clone(),
        font_size,
        line,
        false,
        TextDirection::Auto,
    );
}

/// Renders a [PdfSpikeModel] using krilla (OpenType shaping + font embedding + vector strokes).
pub fn render_pdf_bytes(
    model: &PdfSpikeModel,
    thai_font_bytes: Vec<u8>,
) -> Result<Vec<u8>, String> {
    let font = Font::new(Data::from(thai_font_bytes), 0)
        .ok_or_else(|| "failed to load TTF font".to_string())?;
    let mut doc = Document::new();
    for page_in in &model.pages {
        let mut page = doc.start_page_with(
            PageSettings::from_wh(page_in.width, page_in.height)
                .ok_or_else(|| "invalid page size".to_string())?,
        );
        let mut surface = page.surface();

        for pts in &page_in.strokes {
            draw_stroke_poly(
                &mut surface,
                &PdfStrokeItem {
                    points: pts.clone(),
                    width: 1.5,
                },
            );
        }

        for run in &page_in.runs {
            let approx_cw = run.font_size * 0.52;
            let lines = break_lines_thai_safe(&run.text, run.max_width, approx_cw);
            for (idx, line) in lines.iter().enumerate() {
                let y = run.y + (idx as f32) * run.line_height;
                draw_text_line(&mut surface, &font, run.font_size, run.x, y, line, false);
            }
        }
        surface.finish();
        page.finish();
    }
    let _ = Rect::from_xywh(0.0, 0.0, 1.0, 1.0);
    doc.finish()
        .map_err(|e| format!("krilla finish error: {e:?}"))
}

/// Renders a full [PdfDocumentInput] (Original fixed pages or Typed flowing blocks).
pub fn render_document_pdf_bytes(
    input: &PdfDocumentInput,
    regular_font_bytes: Vec<u8>,
    bold_font_bytes: Vec<u8>,
) -> Result<Vec<u8>, String> {
    let bold_font_bytes = if bold_font_bytes.is_empty() {
        regular_font_bytes.clone()
    } else {
        bold_font_bytes
    };
    let regular = Font::new(Data::from(regular_font_bytes.clone()), 0)
        .ok_or_else(|| "failed to load regular font".to_string())?;
    let bold = Font::new(Data::from(bold_font_bytes.clone()), 0).unwrap_or_else(|| regular.clone());
    // The same faces measured with the shaper Krilla draws with.
    let regular_face = rustybuzz::Face::from_slice(&regular_font_bytes, 0)
        .ok_or_else(|| "failed to read regular font".to_string())?;
    let metrics = Metrics {
        bold: rustybuzz::Face::from_slice(&bold_font_bytes, 0)
            .unwrap_or_else(|| regular_face.clone()),
        regular: regular_face,
    };
    let fonts = (&regular, &bold);

    let mut doc = Document::new();
    let settings = PageSettings::from_wh(input.paper_width, input.paper_height)
        .ok_or_else(|| "invalid paper size".to_string())?;

    if input.mode == "flow" {
        let margin = |value: Option<f32>, extent: f32| {
            value
                .filter(|v| v.is_finite() && *v >= 0.0 && *v < extent / 2.0)
                .unwrap_or(input.margin)
        };
        let left = margin(input.margin_left, input.paper_width);
        let right = margin(input.margin_right, input.paper_width);
        let top = margin(input.margin_top, input.paper_height);
        let bottom = margin(input.margin_bottom, input.paper_height);
        let printable_w = (input.paper_width - left - right).max(80.0);
        let max_y = input.paper_height - bottom;
        let mut page = doc.start_page_with(settings.clone());
        let mut surface = page.surface();
        let mut y = top + 18.0;

        if let Some(title) = &input.title {
            if !title.is_empty() {
                let spans = plain_spans(title, 18.0, true, false);
                for line in &layout(&spans, printable_w, &metrics) {
                    draw_line(&mut surface, fonts, &metrics, &spans, line, left, y);
                    y += 24.0;
                }
                y += 8.0;
            }
        }

        for (bi, block) in input.blocks.iter().enumerate() {
            let spans = if block.spans.is_empty() {
                plain_spans(&block.text, block.font_size, block.bold, block.muted)
            } else {
                block.spans.clone()
            };
            let lines = layout(&spans, printable_w, &metrics);
            let step = |line: &Line| block.line_height.max(line.height);
            let min_needed = if block.keep_with_next && bi + 1 < input.blocks.len() {
                lines.iter().map(step).sum::<f32>() + block.space_after + 24.0
            } else {
                lines.first().map_or(block.line_height, step)
            };
            if y + min_needed > max_y && y > top + 24.0 {
                surface.finish();
                page.finish();
                page = doc.start_page_with(settings.clone());
                surface = page.surface();
                y = top + block.font_size;
            }
            for line in &lines {
                if y > max_y {
                    surface.finish();
                    page.finish();
                    page = doc.start_page_with(settings.clone());
                    surface = page.surface();
                    y = top + block.font_size;
                }
                draw_line(&mut surface, fonts, &metrics, &spans, line, left, y);
                y += step(line);
            }
            y += block.space_after;
        }
        surface.finish();
        page.finish();
    } else {
        if input.pages.is_empty() {
            let mut page = doc.start_page_with(settings);
            let surface = page.surface();
            surface.finish();
            page.finish();
        } else {
            for page_in in &input.pages {
                let mut page = doc.start_page_with(settings.clone());
                let mut surface = page.surface();
                for r in &page_in.rects {
                    draw_rect_border(&mut surface, r);
                }
                for f in &page_in.fills {
                    draw_fill(&mut surface, f);
                }
                for s in &page_in.strokes {
                    draw_stroke_poly(&mut surface, s);
                }
                for run in &page_in.runs {
                    if run.spans.is_empty() {
                        let spans = plain_spans(&run.text, run.font_size, run.bold, run.muted);
                        let lines = layout(&spans, run.max_width, &metrics);
                        for (idx, line) in lines.iter().enumerate() {
                            let y = run.y + (idx as f32) * run.line_height;
                            draw_line(&mut surface, fonts, &metrics, &spans, line, run.x, y);
                        }
                    } else {
                        let mut top = run.y;
                        for line in &layout(&run.spans, run.max_width, &metrics) {
                            let baseline = top + line.ascent;
                            draw_line(
                                &mut surface,
                                fonts,
                                &metrics,
                                &run.spans,
                                line,
                                run.x,
                                baseline,
                            );
                            top += line.height;
                        }
                    }
                }
                surface.finish();
                page.finish();
            }
        }
    }

    doc.finish()
        .map_err(|e| format!("krilla finish error: {e:?}"))
}

/// C-ABI entry point for Flutter FFI. Returns 0 on success, negative on error.
/// Caller must free `*out_ptr` with `asodya_krilla_free_buffer(*out_ptr, *out_len)`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_krilla_render_pdf(
    model_json_ptr: *const u8,
    model_json_len: usize,
    regular_font_ptr: *const u8,
    regular_font_len: usize,
    bold_font_ptr: *const u8,
    bold_font_len: usize,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    if model_json_ptr.is_null()
        || regular_font_ptr.is_null()
        || out_ptr.is_null()
        || out_len.is_null()
    {
        return -1;
    }
    let json_bytes = unsafe { slice::from_raw_parts(model_json_ptr, model_json_len) };
    let input: PdfDocumentInput = match serde_json::from_slice(json_bytes) {
        Ok(v) => v,
        Err(_) => return -2,
    };
    let regular_font =
        unsafe { slice::from_raw_parts(regular_font_ptr, regular_font_len) }.to_vec();
    let bold_font = if bold_font_ptr.is_null() || bold_font_len == 0 {
        Vec::new()
    } else {
        unsafe { slice::from_raw_parts(bold_font_ptr, bold_font_len) }.to_vec()
    };

    let pdf = match render_document_pdf_bytes(&input, regular_font, bold_font) {
        Ok(b) => b,
        Err(_) => return -3,
    };

    let mut boxed = pdf.into_boxed_slice();
    let len = boxed.len();
    let ptr = boxed.as_mut_ptr();
    std::mem::forget(boxed);
    unsafe {
        *out_ptr = ptr;
        *out_len = len;
    }
    0
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_krilla_free_buffer(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        unsafe {
            let _ = Box::from_raw(slice::from_raw_parts_mut(ptr, len));
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn asodya_krilla_alloc(size: usize) -> *mut u8 {
    let mut buf = vec![0u8; size].into_boxed_slice();
    let ptr = buf.as_mut_ptr();
    std::mem::forget(buf);
    ptr
}

#[unsafe(no_mangle)]
pub extern "C" fn asodya_krilla_ping() -> i32 {
    41
}

#[cfg(target_arch = "wasm32")]
#[unsafe(no_mangle)]
pub extern "C" fn asodya_krilla_wasm_alloc(size: usize) -> *mut u8 {
    asodya_krilla_alloc(size)
}

#[cfg(target_arch = "wasm32")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_krilla_wasm_free(ptr: *mut u8, size: usize) {
    unsafe { asodya_krilla_free_buffer(ptr, size) };
}

/// WASM32 entry point: packs `(ptr << 32) | len` into u64 (0 on error).
/// Writes `[out_ptr, out_len]` into linear memory; JS/Dart reads bytes then frees both.
#[cfg(target_arch = "wasm32")]
#[unsafe(no_mangle)]
pub unsafe extern "C" fn asodya_krilla_wasm_render_pdf(
    model_json_ptr: *const u8,
    model_json_len: usize,
    regular_font_ptr: *const u8,
    regular_font_len: usize,
    bold_font_ptr: *const u8,
    bold_font_len: usize,
) -> u64 {
    let mut out_ptr: *mut u8 = std::ptr::null_mut();
    let mut out_len: usize = 0;
    let rc = unsafe {
        asodya_krilla_render_pdf(
            model_json_ptr,
            model_json_len,
            regular_font_ptr,
            regular_font_len,
            bold_font_ptr,
            bold_font_len,
            &mut out_ptr,
            &mut out_len,
        )
    };
    if rc != 0 || out_ptr.is_null() {
        return 0;
    }
    ((out_ptr as usize as u64) << 32) | (out_len as u64)
}

#[cfg(test)]
mod margin_tests {
    use super::*;

    #[test]
    fn flow_keeps_legacy_margin_and_accepts_formal_asymmetric_margins() {
        let font = std::fs::read("../../common/annotations_shared/lib/presentation/frontend/assets/fonts/IBMPlexSansThai-Regular.ttf").unwrap();
        for (name, margins, expected_left) in [
            ("legacy", serde_json::json!({}), 36.0_f32),
            (
                "formal",
                serde_json::json!({"margin_left":85.04,"margin_top":85.04,"margin_right":56.69,"margin_bottom":56.69}),
                85.04_f32,
            ),
        ] {
            let mut model = serde_json::json!({"title":"Margin fixture", "paper_width":595.28,"paper_height":841.89,"mode":"flow","blocks":[]});
            model
                .as_object_mut()
                .unwrap()
                .extend(margins.as_object().unwrap().clone());
            let input: PdfDocumentInput = serde_json::from_value(model).unwrap();
            let bytes = render_document_pdf_bytes(&input, font.clone(), Vec::new()).unwrap();
            let path = std::env::temp_dir().join(format!(
                "annotations-margin-{name}-{}.pdf",
                std::process::id()
            ));
            std::fs::write(&path, bytes).unwrap();
            let output = std::process::Command::new("pdftotext")
                .args(["-bbox", path.to_str().unwrap(), "-"])
                .output()
                .unwrap();
            std::fs::remove_file(path).unwrap();
            assert!(output.status.success());
            let bbox = String::from_utf8(output.stdout).unwrap();
            let first = bbox
                .split("xMin=\"")
                .nth(1)
                .unwrap()
                .split('"')
                .next()
                .unwrap()
                .parse::<f32>()
                .unwrap();
            assert!(
                (first - expected_left).abs() < 1.0,
                "{name}: first x={first}"
            );
        }
    }
}
