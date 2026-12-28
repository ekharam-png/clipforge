//! LightCraft's picture part behind a small C interface for ClipForge
//! (lib/media/photos/photo_engine.dart). It gets bytes and gives bytes
//! back: it never opens, writes or sends a file.
//!
//! Every call catches panics, so a broken photo cannot take the app down.

mod faces;
mod hdr;
mod raw;
mod select;

use std::ffi::c_char;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;
use std::sync::Arc;

use craft_metadata::camera_fields;
use lightcraft_codecs::{ChromaSubsampling, DecodeOptions, EncodeImage, EncodeMeta, NamedSpace, decode, encode_jpeg, icc};
use lightcraft_develop::{BrushStroke, DevelopSettings, LocalAdjustments, Mask, MaskComponent, MaskOp, MaskShape, ProcessVersion, SegMask, Spot, SpotMode, WbMode};
use lightcraft_geom::{Orientation, Point, Rect};
use lightcraft_pipeline::mask_space;
use lightcraft_pipeline::visualize::{MaskView, Overlay};
use lightcraft_pipeline::{Downscale, PixelWindow, RenderRequest, SourceInfo, StageCache, native_output_size, render, render_cached, upright};
use lightcraft_raster::Rgb32f;
use serde::Deserialize;

/// 200 million: twice what the largest cameras make.
const MAX_PIXELS: u64 = 200_000_000;

/// A JPEG, decoded and turned the right way up.
pub struct Photo {
    src: Arc<Rgb32f>,
    info: SourceInfo,
    cache: StageCache,
    /// Size of the photo itself, the right way up.
    full: (u32, u32),
    /// Camera, lens, exposure and date: what a saved JPEG gets. No place,
    /// no small picture of the unedited photo.
    camera: Option<Vec<u8>>,
    /// From RAW files: not sharpened by the camera yet.
    sensor: bool,
}

/// What ClipForge keeps for an edited photo (lib/core/photos/photo_edit.dart).
#[derive(Default, Deserialize)]
#[serde(default)]
struct Edit {
    /// The engine's way of drawing this edit was made with; 0: the newest.
    look: u32,
    exposure: f64,
    contrast: f64,
    highlights: f64,
    shadows: f64,
    whites: f64,
    blacks: f64,
    temperature: f64,
    tint: f64,
    vibrance: f64,
    saturation: f64,
    clarity: f64,
    texture: f64,
    dehaze: f64,
    /// Parts of the photo with sliders of their own.
    areas: Vec<Area>,
    /// Removed spots.
    spots: Vec<Touch>,
    /// Quarter turns to the right.
    turns: u8,
    /// Degrees, clockwise.
    angle: f64,
    /// Left, top, right, bottom: 0..1 of the turned photo.
    crop: Option<[f64; 4]>,
}

/// A part of the photo (lib/core/photos/photo_area.dart). Places are 0..1 of
/// the photo before it is turned or cropped; sizes are parts of its long side.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Area {
    id: u32,
    kind: String,
    off: bool,
    invert: bool,
    /// linear: x and y where it is full, then where it ends. radial: middle,
    /// the two radii, and the angle in degrees.
    shape: Vec<f64>,
    /// 0..100, for radial.
    soft: f64,
    /// subject, sky, grass and snow: what `pe_select` found.
    found: Option<Arc<str>>,
    strokes: Vec<Stroke>,
    exposure: f64,
    contrast: f64,
    highlights: f64,
    shadows: f64,
    whites: f64,
    blacks: f64,
    temperature: f64,
    tint: f64,
    saturation: f64,
    clarity: f64,
    texture: f64,
    dehaze: f64,
    sharpness: f64,
    /// Background blur; below 0: blurs what is outside the area.
    blur: f64,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Stroke {
    erase: bool,
    size: f64,
    soft: f64,
    flow: Option<f64>,
    /// x, y, x, y …
    points: Vec<f64>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Touch {
    size: f64,
    soft: f64,
    points: Vec<f64>,
    /// Where the new skin or sky comes from, as a way from the spot; None:
    /// the engine looks for a good place.
    from: Option<[f64; 2]>,
    /// Built from the surroundings instead.
    fill: bool,
    /// Not a removed spot but a copy: what lies `from` away, put here.
    copy: bool,
    /// A copy that takes on the light of its new place.
    blend: bool,
}

/// The side of the grid a selection is kept in.
const GRID: usize = 512;

fn points(v: &[f64]) -> Vec<Point> {
    v.as_chunks::<2>().0.iter().filter(|p| p[0].is_finite() && p[1].is_finite()).map(|p| Point::new(p[0], p[1])).collect()
}

fn limited(v: f64, max: f64) -> f64 {
    if v.is_finite() { v.clamp(-max, max) } else { 0.0 }
}

impl Area {
    fn mask(&self, turn: Orientation) -> Mask {
        let c = |v: f64| limited(v, 100.0);
        let part = |op: MaskOp, shape: MaskShape| MaskComponent { name: None, op, invert: false, shape };
        let mut components = Vec::new();
        match (self.kind.as_str(), self.shape.as_slice()) {
            ("linear", [x, y, tx, ty]) => {
                components.push(part(MaskOp::Add, MaskShape::Linear { start: Point::new(*x, *y), end: Point::new(*tx, *ty) }));
            }
            ("radial", [x, y, rx, ry, angle]) => components.push(part(MaskOp::Add, MaskShape::Radial {
                center: Point::new(*x, *y),
                rx: *rx,
                ry: *ry,
                angle: *angle,
                feather: self.soft.clamp(0.0, 100.0),
                invert: false,
            })),
            ("subject" | "sky" | "grass" | "snow", _) => {
                if let Some(data) = &self.found {
                    let seg = SegMask { side: GRID as u32, data: data.clone(), rect: None, grid: None };
                    components.push(part(MaskOp::Add, MaskShape::Object {
                        hint: Vec::new(),
                        exclude: Vec::new(),
                        seg: Some(seg),
                        detail: Vec::new(),
                        edge: 0.0,
                    }));
                }
            }
            _ => {}
        }
        // Strokes add and take away in the order they were painted.
        for run in self.strokes.chunk_by(|a, b| a.erase == b.erase) {
            let strokes = run
                .iter()
                .map(|s| BrushStroke {
                    points: points(&s.points),
                    size: s.size.clamp(0.0005, 1.0),
                    feather: s.soft.clamp(0.0, 100.0),
                    flow: s.flow.unwrap_or(100.0).clamp(1.0, 100.0),
                    ..BrushStroke::default()
                })
                .collect();
            let op = if run[0].erase { MaskOp::Subtract } else { MaskOp::Add };
            components.push(part(op, MaskShape::Brush { strokes }));
        }
        let adjust = LocalAdjustments {
            exposure: limited(self.exposure, 5.0),
            contrast: c(self.contrast),
            highlights: c(self.highlights),
            shadows: c(self.shadows),
            whites: c(self.whites),
            blacks: c(self.blacks),
            temp: c(self.temperature),
            tint: c(self.tint),
            saturation: c(self.saturation),
            clarity: c(self.clarity),
            texture: c(self.texture),
            dehaze: c(self.dehaze),
            sharpness: c(self.sharpness),
            lens_blur: c(self.blur).abs(),
            lens_blur_outside: self.blur < 0.0,
            ..LocalAdjustments::default()
        };
        let mut m = Mask {
            id: self.id,
            name: String::new(),
            visible: !self.off && !components.is_empty(),
            invert: self.invert,
            components,
            adjust,
            ..Mask::default()
        };
        mask_space::turn(&mut m, turn);
        m
    }
}

fn settings(json: &[u8], raw: bool) -> Result<DevelopSettings, String> {
    let e: Edit = serde_json::from_slice(json).map_err(|e| e.to_string())?;
    let mut s = DevelopSettings::default();
    if e.look != 0 {
        s.process = ProcessVersion(e.look);
    }
    if raw {
        // What a camera does to every JPEG it makes, a little of it.
        s.detail.sharpen_amount = 40.0;
        s.detail.nr_color = 25.0;
    }
    let c = |v: f64, max: f64| if v.is_finite() { v.clamp(-max, max) } else { 0.0 };
    s.light.exposure = c(e.exposure, 5.0);
    s.light.contrast = c(e.contrast, 100.0);
    s.light.highlights = c(e.highlights, 100.0);
    s.light.shadows = c(e.shadows, 100.0);
    s.light.whites = c(e.whites, 100.0);
    s.light.blacks = c(e.blacks, 100.0);
    s.color.vibrance = c(e.vibrance, 100.0);
    s.color.saturation = c(e.saturation, 100.0);
    s.effects.clarity = c(e.clarity, 100.0);
    s.effects.texture = c(e.texture, 100.0);
    s.effects.dehaze = c(e.dehaze, 100.0);
    // What a RAW file says about its lens; other photos say nothing.
    s.optics.lens_profile = true;
    let (temp, tint) = (c(e.temperature, 100.0), c(e.tint, 100.0));
    if temp != 0.0 || tint != 0.0 {
        s.wb.mode = WbMode::Custom;
        // LightCraft's own scale for photos that are not RAW.
        s.wb.temp = 1e6 / (1e6 / 6500.0 - temp * 0.8);
        s.wb.tint = tint;
    }
    s.orientation = match e.turns % 4 {
        1 => Orientation::Rotate90,
        2 => Orientation::Rotate180,
        3 => Orientation::Rotate270,
        _ => Orientation::Normal,
    };
    s.crop.geometry.angle = c(e.angle, 45.0);
    if let Some([l, t, r, b]) = e.crop {
        s.crop.geometry.rect = Rect::new(l, t, r, b);
    }
    s.masks = e.areas.iter().map(|a| a.mask(s.orientation)).collect();
    s.spots = e
        .spots
        .iter()
        .map(|t| {
            let way = |p: Point| {
                let (x, y) = s.orientation.map(p.x, p.y, 1.0, 1.0);
                Point::new(x, y)
            };
            let at = points(&t.points);
            let first = at.first().copied().unwrap_or(Point::new(0.5, 0.5));
            Spot {
                mode: match (t.copy, t.fill) {
                    (true, _) if !t.blend => SpotMode::Clone,
                    (false, true) => SpotMode::Fill,
                    _ => SpotMode::Heal,
                },
                size: t.size.clamp(0.0005, 0.5),
                feather: t.soft.clamp(0.0, 100.0),
                opacity: 100.0,
                // (a way is turned by turning both of its ends)
                source_offset: t.from.map(|[dx, dy]| {
                    let (a, b) = (way(first), way(Point::new(first.x + dx, first.y + dy)));
                    Point::new(b.x - a.x, b.y - a.y)
                }),
                points: at.into_iter().map(way).collect(),
            }
        })
        .collect();
    Ok(s)
}

fn open(bytes: &[u8], max_side: u32) -> Result<Photo, String> {
    if raw::is_raw(bytes) {
        return raw::open(bytes, max_side);
    }
    // A photo that needs more memory than a computer has would end the app;
    // no camera ClipForge knows makes one this large.
    let mut o = DecodeOptions { max_pixels: MAX_PIXELS, ..DecodeOptions::default() };
    if max_side > 0 {
        o.max_size = Some((max_side, max_side));
    }
    let d = decode(bytes, o).map_err(|e| e.to_string())?;
    let turn = Orientation::from_exif(d.orientation);
    let (w, h) = (d.source_width, d.source_height);
    let full = if d.orientation >= 5 { (h, w) } else { (w, h) };
    let camera = d.exif.as_deref().map(camera_fields::read).and_then(|i| camera_fields::try_build(&i).ok());
    let src = Arc::new(d.into_working().into_oriented(turn));
    let long = full.0.max(full.1) as usize;
    let info = SourceInfo {
        native_long: Some(long),
        native_size: Some((full.0 as usize, full.1 as usize)),
        ..SourceInfo::default()
    };
    Ok(Photo { src, info, cache: StageCache::default(), full, camera, sensor: false })
}

fn draw(p: &Photo, json: &[u8], a: &PeDraw) -> Result<lightcraft_raster::Rgba8, String> {
    let s = settings(json, p.sensor)?;
    let mut r = RenderRequest::fit(a.width.max(1) as usize, a.height.max(1) as usize);
    r.apply_crop = a.whole == 0;
    if a.show > 0 {
        r.overlay = Overlay::Mask { id: a.show as u16, view: MaskView::Color, color: [255, 40, 60], opacity: 55 };
    }
    if a.window_w > 0 && a.window_h > 0 {
        r.window = Some(PixelWindow {
            x: a.window_x as usize,
            y: a.window_y as usize,
            w: a.window_w as usize,
            h: a.window_h as usize,
        });
    }
    Ok(render_cached(&p.src, &p.info, &s, &r, &p.cache).image)
}

fn save(p: &Photo, json: &[u8], side: u32, quality: u8, mark: Option<Mark>) -> Result<Vec<u8>, String> {
    let s = settings(json, p.sensor)?;
    // Never larger than the photo is.
    let (w, h) = native_output_size(p.full.0 as usize, p.full.1 as usize, &s);
    let k = if side == 0 { 1.0 } else { (f64::from(side) / w.max(h)).min(1.0) };
    let px = |v: f64| (v * k).round().max(1.0) as usize;
    let mut r = RenderRequest::fit(px(w), px(h));
    r.downscale = Downscale::Sharp;
    // Not through the cache: a full-size photo should not stay in memory.
    let mut image = render(&p.src, &p.info, &s, &r).image;
    if let Some(m) = mark {
        m.put_on(&mut image.data, image.width as usize, image.height as usize);
    }
    let srgb = icc::write_named(NamedSpace::Srgb);
    let meta = EncodeMeta { icc: Some(&srgb), exif: p.camera.as_deref(), ..EncodeMeta::default() };
    encode_jpeg(&EncodeImage::rgba8(&image), quality, ChromaSubsampling::S444, &meta).map_err(|e| e.to_string())
}

/// The user's name for the corner of a saved copy: how much of each pixel
/// the letters cover, 0 to 255, drawn large.
struct Mark<'a> {
    cover: &'a [u8],
    width: usize,
    height: usize,
}

impl Mark<'_> {
    /// White letters with a soft dark edge, at the bottom right: readable on
    /// snow and at night.
    fn put_on(&self, image: &mut [[u8; 4]], w: usize, h: usize) {
        if self.width == 0 || self.height == 0 || self.cover.len() < self.width * self.height {
            return;
        }
        let long = w.max(h) as f64;
        // Never wider than half the picture.
        let tall = (long * 0.032).min(w as f64 * 0.5 * self.height as f64 / self.width as f64).max(4.0);
        let k = self.height as f64 / tall;
        let (mw, mh) = ((self.width as f64 / k) as usize, tall as usize);
        let edge = (long * 0.012) as usize;
        if mw + edge >= w || mh + edge >= h {
            return;
        }
        let (left, top) = (w - edge - mw, h - edge - mh);
        // The mean of the big pixels under a small one.
        let at = |x: f64, y: f64| -> f64 {
            if x < 0.0 || y < 0.0 {
                return 0.0;
            }
            let (x0, y0) = ((x * k) as usize, (y * k) as usize);
            let (x1, y1) = (((x + 1.0) * k).ceil() as usize, ((y + 1.0) * k).ceil() as usize);
            let (x1, y1) = (x1.min(self.width), y1.min(self.height));
            if x0 >= x1 || y0 >= y1 {
                return 0.0;
            }
            let sum: u64 = (y0..y1).flat_map(|y| &self.cover[y * self.width + x0..y * self.width + x1]).map(|&v| u64::from(v)).sum();
            sum as f64 / (255 * (x1 - x0) * (y1 - y0)) as f64
        };
        let d = (tall / 24.0).max(1.0);
        for y in 0..mh {
            for x in 0..mw {
                let (fx, fy) = (x as f64, y as f64);
                let dark = [(d, d), (-d, d), (d, -d), (-d, -d)].iter().map(|(a, b)| at(fx - a, fy - b)).sum::<f64>() / 4.0;
                let light = at(fx, fy);
                let p = &mut image[(top + y) * w + left + x];
                for c in p.iter_mut().take(3) {
                    let v = f64::from(*c) * (1.0 - 0.45 * dark);
                    *c = (v + (255.0 - v) * 0.85 * light).round() as u8;
                }
            }
        }
    }
}

// The C interface -------------------------------------------------------------

/// Bytes handed to Dart: given back with `pe_free`. For a picture
/// width × height × 4 (RGBA); for text and files width and height are 0.
#[repr(C)]
pub struct PeBytes {
    data: *mut u8,
    len: usize,
    width: u32,
    height: u32,
}

#[repr(C)]
pub struct PeDraw {
    /// The box the picture has to fit in.
    width: u32,
    height: u32,
    /// Only this part of it; a width of 0: all.
    window_x: u32,
    window_y: u32,
    window_w: u32,
    window_h: u32,
    /// 1: without the crop and the straightening (while they are chosen).
    whole: u32,
    /// The id of an area that is shown in red; 0: none.
    show: u32,
}

impl PeBytes {
    fn put(out: *mut PeBytes, v: Vec<u8>, width: u32, height: u32) {
        let b = v.into_boxed_slice();
        let len = b.len();
        // SAFETY: `out` is a PeBytes the caller made, or null.
        unsafe {
            if !out.is_null() {
                *out = PeBytes { data: Box::into_raw(b).cast(), len, width, height };
            }
        }
    }
}

/// Runs `f`; what went wrong goes to `out` as text. 1: well.
fn guarded(out: *mut PeBytes, f: impl FnOnce() -> Result<(), String>) -> i32 {
    let wrong = match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(())) => return 1,
        Ok(Err(e)) => e,
        Err(_) => "the photo engine stopped".into(),
    };
    PeBytes::put(out, wrong.into_bytes(), 0, 0);
    0
}

/// SAFETY: `data` points to `len` bytes that live as long as the call.
unsafe fn slice<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 { &[] } else { unsafe { std::slice::from_raw_parts(data, len) } }
}

/// The version of LightCraft's drawing new edits get.
#[unsafe(no_mangle)]
pub extern "C" fn pe_look() -> u32 {
    ProcessVersion::LATEST.0
}

/// The size of a RAW file the right way up, quickly; 0: it cannot be edited,
/// and `out` says why.
///
/// # Safety
/// `data` holds `len` bytes; `out` is a `PeBytes`; `size` is two `u32`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_raw_size(data: *const u8, len: usize, size: *mut u32, out: *mut PeBytes) -> i32 {
    guarded(out, || {
        let (w, h) = raw::size(unsafe { slice(data, len) })?;
        unsafe {
            *size = w as u32;
            *size.add(1) = h as u32;
        }
        Ok(())
    })
}

/// Opens a JPEG or a camera's RAW file, made smaller to `max_side` (0: every pixel). Null when it
/// cannot be read; `out` then says why.
///
/// # Safety
/// `data` holds `len` bytes; `out` is a `PeBytes`; `size` is two `u32`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_open(data: *const u8, len: usize, max_side: u32, size: *mut u32, out: *mut PeBytes) -> *mut Photo {
    let mut photo = ptr::null_mut();
    guarded(out, || {
        let p = open(unsafe { slice(data, len) }, max_side)?;
        unsafe {
            *size = p.full.0;
            *size.add(1) = p.full.1;
        }
        photo = Box::into_raw(Box::new(p));
        Ok(())
    });
    photo
}

/// One photo out of `n` of the same scene, darker and brighter ones, as
/// `pe_open` gives it.
///
/// # Safety
/// `data` and `lens` hold `n` entries, each as for `pe_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_hdr(data: *const *const u8, lens: *const usize, n: usize, max_side: u32, size: *mut u32, out: *mut PeBytes) -> *mut Photo {
    let mut photo = ptr::null_mut();
    guarded(out, || {
        let files: Vec<&[u8]> = (0..n).map(|i| unsafe { slice(*data.add(i), *lens.add(i)) }).collect();
        let p = hdr::merge(&files, max_side)?;
        unsafe {
            *size = p.full.0;
            *size.add(1) = p.full.1;
        }
        photo = Box::into_raw(Box::new(p));
        Ok(())
    });
    photo
}

/// # Safety
/// `photo` came from `pe_open` or `pe_hdr` and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_close(photo: *mut Photo) {
    if !photo.is_null() {
        drop(unsafe { Box::from_raw(photo) });
    }
}

/// # Safety
/// As for `pe_open`; `json` holds `json_len` bytes, `how` a `PeDraw`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_draw(photo: *const Photo, json: *const c_char, json_len: usize, how: *const PeDraw, out: *mut PeBytes) -> i32 {
    guarded(out, || {
        let i = unsafe { draw(&*photo, slice(json.cast(), json_len), &*how)? };
        let (w, h) = (i.width as u32, i.height as u32);
        PeBytes::put(out, i.data.into_iter().flatten().collect(), w, h);
        Ok(())
    })
}

/// The edited photo as a JPEG file, at most `side` long (0: every pixel).
///
/// # Safety
/// As for `pe_draw`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_save(photo: *const Photo, json: *const c_char, json_len: usize, side: u32, quality: u8, out: *mut PeBytes) -> i32 {
    guarded(out, || {
        let v = unsafe { save(&*photo, slice(json.cast(), json_len), side, quality, None)? };
        PeBytes::put(out, v, 0, 0);
        Ok(())
    })
}

/// As `pe_save`, with the name of the user in the corner (`Mark`).
///
/// # Safety
/// As `pe_save`; `cover` points to `mark_w` × `mark_h` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_save_marked(photo: *const Photo, json: *const c_char, json_len: usize, side: u32, quality: u8, cover: *const u8, mark_w: u32, mark_h: u32, out: *mut PeBytes) -> i32 {
    guarded(out, || {
        let (width, height) = (mark_w as usize, mark_h as usize);
        let v = unsafe {
            let mark = Mark { cover: slice(cover, width * height), width, height };
            save(&*photo, slice(json.cast(), json_len), side, quality, Some(mark))?
        };
        PeBytes::put(out, v, 0, 0);
        Ok(())
    })
}

/// The angle that makes the photo level, or NaN when nothing in it tells.
///
/// # Safety
/// As for `pe_draw`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_level(photo: *const Photo, json: *const c_char, json_len: usize) -> f64 {
    let mut angle = f64::NAN;
    guarded(ptr::null_mut(), || {
        let p = unsafe { &*photo };
        let mut s = settings(unsafe { slice(json.cast(), json_len) }, false)?;
        s.crop = Default::default();
        angle = upright::level_degrees(&p.src, &p.info, &s).unwrap_or(f64::NAN);
        Ok(())
    });
    angle
}

/// A good place to cover the spot number `spot` from: 1, and the way there in
/// `way` (two numbers); 0: there is none.
///
/// # Safety
/// As for `pe_level`; `way` has room for two numbers.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_cover(photo: *const Photo, json: *const u8, len: usize, spot: u32, way: *mut f64) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        let s = settings(unsafe { slice(json, len) }, false).ok()?;
        let t = s.spots.get(spot as usize)?;
        let to = {
            let p = unsafe { &*photo };
            lightcraft_pipeline::spots::pick_source(&p.src, &p.info, &s, t, t.source_offset)
        }?;
        // Back to the photo before it was turned.
        let back = s.orientation.inverse();
        let ((ax, ay), (bx, by)) = (back.map(0.0, 0.0, 1.0, 1.0), back.map(to.x, to.y, 1.0, 1.0));
        unsafe { *way.cast::<[f64; 2]>() = [bx - ax, by - ay] };
        Some(())
    }))
    .ok()
    .flatten()
    .map_or(0, |()| 1)
}

/// What `what` says (0: the sky, 1: the thing inside `around`, which is left,
/// top, right, bottom, 0..1; 2: grass, 3: snow), as text for `Area::found`. An empty text: nothing found.
///
/// # Safety
/// As for `pe_open`; `around` is four numbers for 1, else it may be null.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_select(photo: *const Photo, what: u32, around: *const f64, out: *mut PeBytes) -> i32 {
    guarded(out, || {
        let what = match what {
            1 if !around.is_null() => select::What::Inside(unsafe { *around.cast::<[f64; 4]>() }),
            2 => select::What::Grass,
            3 => select::What::Snow,
            _ => select::What::Sky,
        };
        let found = select::select(unsafe { &(*photo).src }, what, GRID);
        let text = found.map(|l| SegMask::from_logits(GRID, &l).data.as_bytes().to_vec()).unwrap_or_default();
        PeBytes::put(out, text, 0, 0);
        Ok(())
    })
}

/// Gets ready to look for faces, with the model file at `path` (UTF-8) that
/// tells people apart: the one file this library opens itself. Null when it
/// cannot be used; `out` then says why.
///
/// # Safety
/// `path` holds `len` bytes; `out` is a `PeBytes`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_faces_open(path: *const u8, len: usize, out: *mut PeBytes) -> *mut faces::Faces {
    let mut faces = ptr::null_mut();
    guarded(out, || {
        let path = std::str::from_utf8(unsafe { slice(path, len) }).map_err(|e| e.to_string())?;
        faces = Box::into_raw(Box::new(faces::Faces::open(path.as_ref())?));
        Ok(())
    });
    faces
}

/// # Safety
/// `faces` came from `pe_faces_open` and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_faces_close(faces: *mut faces::Faces) {
    if !faces.is_null() {
        drop(unsafe { Box::from_raw(faces) });
    }
}

/// The faces in a JPEG, as JSON (`faces::Found`).
///
/// # Safety
/// As for `pe_open`; `faces` came from `pe_faces_open`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_faces(faces: *const faces::Faces, data: *const u8, len: usize, out: *mut PeBytes) -> i32 {
    guarded(out, || {
        let found = unsafe { (*faces).find(slice(data, len))? };
        PeBytes::put(out, serde_json::to_vec(&found).map_err(|e| e.to_string())?, 0, 0);
        Ok(())
    })
}

/// # Safety
/// `bytes` was filled by this library and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pe_free(bytes: *mut PeBytes) {
    unsafe {
        if bytes.is_null() || (*bytes).data.is_null() {
            return;
        }
        drop(Box::from_raw(ptr::slice_from_raw_parts_mut((*bytes).data, (*bytes).len)));
        (*bytes).data = ptr::null_mut();
    }
}
