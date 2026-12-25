//! Opens a camera's RAW file. The sensor only knows amounts of light; the
//! colors and the brightness are fitted to the picture the camera itself put
//! into the file, so a RAW starts out looking as it did on the camera, with
//! all of its reserves in the shadows and the highlights.

use std::sync::Arc;

use craft_metadata::camera_fields;
use lightcraft_codecs::{DecodeOptions, decode};
use lightcraft_color::{LUMA_2020, Mat3};
use lightcraft_develop::{EmbeddedLens, EmbeddedVignette, EmbeddedWarp};
use lightcraft_geom::Point;
use lightcraft_pipeline::optics::{embedded_vignette_gain, embedded_warp, reorient_lens};
use lightcraft_pipeline::tone::{CameraTone, default_raw_camera_tone};
use lightcraft_pipeline::{SourceInfo, StageCache};
use lightcraft_raster::Rgb32f;
use lightcraft_raster::resample::{Filter, fit};
use lightcraft_raw::{Method, Opcode, RawError, RawImage, color, highlight, spectral};

use crate::{MAX_PIXELS, Photo};

/// Above this a sensor cell is full.
const CLIP: f32 = 0.99;

pub fn is_raw(bytes: &[u8]) -> bool {
    lightcraft_raw::probe(bytes).is_some()
}

/// Why a RAW file cannot be edited, for the user.
pub fn plain(e: &RawError) -> String {
    let e = e.to_string();
    if e.contains("High Efficiency") {
        "This RAW file is saved as Nikon High Efficiency, which ClipForge cannot edit yet. \
         For RAW files you want to edit, set the camera to Lossless compression."
            .into()
    } else if e.contains("unsupported") {
        "ClipForge cannot edit this kind of RAW file yet.".into()
    } else {
        "This RAW file cannot be read. It may be damaged.".into()
    }
}

/// Width and height the right way up, without developing anything.
pub fn size(bytes: &[u8]) -> Result<(usize, usize), String> {
    let i = lightcraft_raw::probe_info(bytes).map_err(|e| plain(&e))?;
    let (w, h) = i.developed_size();
    Ok(if i.orientation.swaps_axes() { (h, w) } else { (w, h) })
}

pub fn open(bytes: &[u8], max_side: u32) -> Result<Photo, String> {
    let known = lightcraft_raw::probe_info(bytes).map_err(|e| plain(&e))?;
    if known.width as u64 * known.height as u64 > MAX_PIXELS {
        return Err("this photo is too large".into());
    }
    let mut raw = lightcraft_raw::decode(bytes).map_err(|e| plain(&e))?;
    raw.suppress_hot_pixels();
    let (w, h) = raw.info().developed_size();
    let long = w.max(h);
    let turn = raw.orientation;
    // The lens is straightened while drawing, as with every other setting;
    // left in the list it would keep the quick way of opening from working.
    let lens = lens(&raw);
    raw.opcodes.list3.retain(|o| !o.is_lens_correction());
    let side = if max_side == 0 { usize::MAX } else { max_side as usize };

    let Colors { wb, matrix, tone } = colors(&mut raw, bytes, lens.as_ref());

    let (mut img, mask) = develop(&mut raw, side, wb)?;
    let white = clipped_white(&matrix);
    match mask {
        Some(m) => highlight::reconstruct_masked(&mut img, wb, CLIP, white, &m),
        None => highlight::reconstruct_with(&mut img, wb, CLIP, white),
    };
    let m = matrix.0.map(|r| r.map(|v| v as f32));
    img.map_in_place(|p| {
        let c = [p[0] * wb[0], p[1] * wb[1], p[2] * wb[2]];
        m.map(|r| {
            let v = r[0] * c[0] + r[1] * c[1] + r[2] * c[2];
            if v.is_finite() { v } else { 0.0 }
        })
    });
    if img.width.max(img.height) > side {
        img = fit(&img, side, side, Filter::Box);
    }
    let src = Arc::new(img.into_oriented(turn));
    let full = if turn.swaps_axes() { (h, w) } else { (w, h) };
    let info = SourceInfo {
        raw: true,
        lens: lens.map(|l| reorient_lens(&l, turn, w as f64, h as f64)),
        relative_wb: true,
        camera_tone: tone,
        native_long: Some(long),
        native_size: Some(full),
        ..SourceInfo::default()
    };
    let camera = camera_fields::try_build(&camera_fields::read(bytes)).ok();
    Ok(Photo { src, info, cache: StageCache::default(), full: (full.0 as u32, full.1 as u32), camera, sensor: true })
}

/// How the sensor's amounts of light become the camera's picture.
pub struct Colors {
    pub wb: [f32; 3],
    /// Balanced camera RGB to linear Rec.2020.
    pub matrix: Mat3,
    pub tone: Option<CameraTone>,
}

pub fn colors(raw: &mut RawImage, bytes: &[u8], lens: Option<&EmbeddedLens>) -> Colors {
    // A camera without colors in its files, but measured by LightCraft.
    if !color::has_matrix(&raw.color)
        && let Some(c) = raw.metadata.model.as_deref().and_then(|m| spectral::find(raw.metadata.make.as_deref(), m))
    {
        let mut tags = raw.color.clone();
        if c.fill(&mut tags) {
            raw.color = tags;
        }
    }
    let (w, h) = raw.info().developed_size();
    let start = color::camera_transform(raw, color::as_shot_white_xy(raw));
    let wb = raw.wb_multipliers.map_or(start.wb, balanced);
    match camera_picture(bytes, w, h).and_then(|p| Look::of_raw(raw, wb, &start.matrix, lens, &p)) {
        Some(l) => Colors { wb, matrix: l.matrix, tone: Some(l.tone) },
        None => Colors { wb, matrix: start.matrix, tone: default_raw_camera_tone() },
    }
}

/// Multipliers of at least 1: a full cell stays full.
fn balanced(wb: [f32; 3]) -> [f32; 3] {
    let least = wb.iter().copied().fold(f32::MAX, f32::min);
    if least > 0.0 && wb.iter().all(|v| v.is_finite()) { wb.map(|v| v / least) } else { [1.0; 3] }
}

/// Camera RGB, black 0 and full 1, at least about `side` long, and which
/// cells were full.
fn develop(raw: &mut RawImage, side: usize, wb: [f32; 3]) -> Result<(Rgb32f, Option<Vec<u8>>), String> {
    let (w, h) = raw.info().developed_size();
    let k = [8usize, 6, 4, 3, 2].into_iter().find(|k| raw.can_bin(*k) && w.max(h) / k >= side.saturating_mul(9) / 10);
    if let Some(k) = k
        && let Some((img, mask)) = raw.develop_binned_masked(k, CLIP).map_err(|e| e.to_string())?
    {
        return Ok((img, Some(mask)));
    }
    let method = if side <= 600 { Method::Bilinear } else { Method::Ahd };
    raw.take_develop_balanced_masked(method, wb, CLIP).map_err(|e| e.to_string())
}

/// What the file says about its lens, for the picture as the sensor saw it
/// (after LightCraft's `embedded_lens`).
pub fn lens(raw: &RawImage) -> Option<EmbeddedLens> {
    let a = raw.active_area;
    let (aw, ah) = (a.width as f64, a.height as f64);
    let c = raw.crop.clipped(a.width, a.height);
    let (x, y, w, h) = if c.width > 1 && c.height > 1 { (c.x as f64, c.y as f64, c.width as f64, c.height as f64) } else { (0.0, 0.0, aw, ah) };
    // Centers are told within the whole sensor, radii to its farthest corner.
    let place = |at: [f64; 2]| {
        let (px, py) = (at[0] * (aw - 1.0), at[1] * (ah - 1.0));
        let far = px.max(aw - 1.0 - px).hypot(py.max(ah - 1.0 - py)).max(1e-9);
        (Point::new((px + 0.5 - x) / w, (py + 0.5 - y) / h), far / w.max(h))
    };
    let mut lens = EmbeddedLens::default();
    for op in lightcraft_raw::opcodes::applied_ops(&raw.opcodes.list3) {
        match op {
            Opcode::WarpRectilinear { planes, center } if lens.warp.is_none() && !planes.is_empty() => {
                let (center, radius) = place(*center);
                let p = |i: usize| planes[i.min(planes.len() - 1)];
                lens.warp = Some(EmbeddedWarp { planes: [p(0), p(1), p(2)], center, radius });
            }
            Opcode::FixVignetteRadial { k, center } if lens.vignette.is_none() => {
                let (center, radius) = place(*center);
                lens.vignette = Some(EmbeddedVignette { k: (*k).into(), center, radius });
            }
            _ => {}
        }
    }
    (lens.warp.is_some() || lens.vignette.is_some()).then_some(lens)
}

/// A small picture with its lens straightened, good enough to compare.
fn straight(img: &Rgb32f, lens: &EmbeddedLens) -> Rgb32f {
    let (w, h) = (img.width as f64, img.height as f64);
    let mut out = img.clone();
    for y in 0..img.height {
        for x in 0..img.width {
            let mut p = Point::new(x as f64 + 0.5, y as f64 + 0.5);
            if let Some(warp) = &lens.warp {
                p = embedded_warp(warp, p, 1, w, h);
            }
            let light = lens.vignette.as_ref().map_or(1.0, |v| embedded_vignette_gain(v, p, w, h)) as f32;
            let (sx, sy) = (p.x.clamp(0.0, w - 1.0) as usize, p.y.clamp(0.0, h - 1.0) as usize);
            out.data[y * img.width + x] = img.data[sy * img.width + sx].map(|v| v * light);
        }
    }
    out
}

/// The picture inside the file, small, when it shows the whole photo.
fn camera_picture(bytes: &[u8], w: usize, h: usize) -> Option<Rgb32f> {
    let jpeg = lightcraft_raw::embedded_preview(bytes)?;
    let o = DecodeOptions { max_pixels: MAX_PIXELS, max_size: Some((800, 800)), ..DecodeOptions::default() };
    let d = decode(&jpeg, o).ok()?;
    let (pw, ph) = (f64::from(d.source_width), f64::from(d.source_height));
    let same = pw.max(ph) >= 300.0 && ((pw / ph) / (w as f64 / h as f64) - 1.0).abs() < 0.025;
    same.then(|| d.into_working())
}

/// The camera's own way with colors and brightness.
pub struct Look {
    /// Balanced camera RGB to linear Rec.2020.
    pub matrix: Mat3,
    pub tone: CameraTone,
}

type D3 = [f64; 3];

fn luma(c: D3) -> f64 {
    c[0] * f64::from(LUMA_2020[0]) + c[1] * f64::from(LUMA_2020[1]) + c[2] * f64::from(LUMA_2020[2])
}

impl Look {
    fn of_raw(raw: &RawImage, wb: [f32; 3], start: &Mat3, lens: Option<&EmbeddedLens>, picture: &Rgb32f) -> Option<Look> {
        let (w, h) = raw.info().developed_size();
        let long = w.max(h);
        let k = [8usize, 6, 4, 3, 2].into_iter().find(|k| raw.can_bin(*k) && long / k >= 400);
        let sensor = match k {
            Some(k) => raw.develop_binned(k, CLIP).ok()??,
            None => raw.develop(Method::Bilinear).ok()?,
        };
        let sensor = match lens {
            Some(l) => straight(&sensor, l),
            None => sensor,
        };
        Look::fit(&sensor, wb, start, picture)
    }

    /// What makes `sensor` (1: full) look like `picture`.
    pub fn fit(sensor: &Rgb32f, wb: [f32; 3], start: &Mat3, picture: &Rgb32f) -> Option<Look> {
        // Cells of a grid: small differences in place do not matter then.
        const GRID: usize = 150;
        let a = fit(sensor, GRID, GRID, Filter::Box);
        let b = lightcraft_raster::resample::resize(picture, a.width, a.height, Filter::Box);
        let pairs: Vec<(D3, D3)> = a
            .data
            .iter()
            .zip(&b.data)
            .filter(|(s, p)| s.iter().all(|v| *v > 0.0 && *v < 0.85) && p.iter().all(|v| *v > 0.0005 && *v < 0.93))
            .map(|(s, p)| ([0, 1, 2].map(|i| f64::from(s[i] * wb[i])), p.map(f64::from)))
            .collect();
        if pairs.len() < 400 {
            return None;
        }
        let mut m = *start;
        for _ in 0..8 {
            m = matrix(&pairs, &m, start)?;
        }
        let mut points: Vec<(f64, f64)> =
            pairs.iter().map(|(s, p)| (luma(m.apply(*s)), luma(*p))).filter(|(x, y)| *x > 1e-6 && *y > 1e-6).collect();
        points.sort_by(|a, b| a.0.total_cmp(&b.0));
        let curve = Curve::fit(&points)?;
        // Middle gray before the curve is middle gray after it, so that the
        // sliders for shadows and highlights find what they are named after.
        let gain = (0.18 / curve.back(0.18)).clamp(0.2, 12.0);
        let tone = CameraTone::new(curve.knots(gain))?;
        let m = Mat3(m.0.map(|r| r.map(|v| v * gain)));
        let tone = tone.with_chroma(chroma(&pairs, &m, &tone)).unwrap_or(tone);
        Some(Look { matrix: m, tone })
    }
}

/// The matrix that turns the sensor's colors into the picture's, brightness
/// aside; `near` tells the brightness, `prior` holds what the photo does not
/// tell (a gray day says nothing about red).
fn matrix(pairs: &[(D3, D3)], near: &Mat3, prior: &Mat3) -> Option<Mat3> {
    let mut a = [[0f64; 3]; 3];
    let mut b = [[0f64; 3]; 3];
    let mut total = 0.0;
    for (s, p) in pairs {
        let (now, y) = (near.apply(*s), luma(*p));
        let scale = y / luma(now).max(1e-9);
        let x = s.map(|v| v * scale / y);
        let t = p.map(|v| v / y);
        let off = (0..3).map(|i| (now[i] * scale / y - t[i]).powi(2)).sum::<f64>();
        // Dark cells are noise; cells that do not fit are something else.
        let weight = (y / (y + 0.01)) / (1.0 + off);
        for i in 0..3 {
            for j in 0..3 {
                a[i][j] += weight * x[i] * x[j];
                b[i][j] += weight * t[i] * x[j];
            }
        }
        total += weight;
    }
    let hold = total * 0.001;
    for i in 0..3 {
        a[i][i] += hold;
        for j in 0..3 {
            b[i][j] += hold * prior.0[i][j];
        }
    }
    let m = Mat3(b).mul(&Mat3(a).inverse()?);
    m.0.iter().flatten().all(|v| v.is_finite() && v.abs() < 20.0).then_some(m)
}

/// Display brightness by scene brightness, steps of a quarter stop.
struct Curve {
    /// (log2 of the scene, display), both rising.
    at: Vec<(f64, f64)>,
}

impl Curve {
    fn fit(points: &[(f64, f64)]) -> Option<Curve> {
        let mut steps: Vec<(f64, f64, f64)> = Vec::new();
        let mut i = 0;
        while i < points.len() {
            let from = points[i].0.log2();
            let mut j = i;
            while j < points.len() && points[j].0.log2() < from + 0.25 {
                j += 1;
            }
            if j - i >= 8 {
                let mut ys: Vec<f64> = points[i..j].iter().map(|p| p.1).collect();
                ys.sort_by(f64::total_cmp);
                let x = points[i..j].iter().map(|p| p.0.log2()).sum::<f64>() / (j - i) as f64;
                steps.push((x, ys[ys.len() / 2], (j - i) as f64));
            }
            i = j;
        }
        if steps.len() < 5 {
            return None;
        }
        // Never falling: neighbors that do are joined.
        let mut joined: Vec<(f64, f64, f64)> = Vec::new();
        for s in steps {
            joined.push(s);
            while let [.., a, b] = joined[..]
                && b.1 <= a.1
            {
                let n = a.2 + b.2;
                joined.truncate(joined.len() - 2);
                joined.push(((a.0 * a.2 + b.0 * b.2) / n, (a.1 * a.2 + b.1 * b.2) / n, n));
            }
        }
        (joined.len() >= 4).then(|| Curve { at: joined.into_iter().map(|(x, y, _)| (x, y)).collect() })
    }

    fn eval(&self, scene: f64) -> f64 {
        let x = scene.max(1e-9).log2();
        let (first, last) = (self.at[0], self.at[self.at.len() - 1]);
        if x <= first.0 {
            // Darker than anything in the photo: straight to black.
            return first.1 * 2f64.powf(x - first.0);
        }
        if x >= last.0 {
            // Brighter: on in the same direction, softly to white.
            let before = self.at[self.at.len() - 3];
            let (sx, sl) = (2f64.powf(last.0), 2f64.powf(before.0));
            let slope = ((last.1 - before.1) / (sx - sl)).max(0.05);
            let room = (1.0 - last.1).max(1e-3);
            return 1.0 - room * (-(scene - sx) * slope / room).exp();
        }
        let i = self.at.partition_point(|p| p.0 < x).clamp(1, self.at.len() - 1);
        let (a, b) = (self.at[i - 1], self.at[i]);
        let t = (x - a.0) / (b.0 - a.0).max(1e-9);
        // (in logarithms: a straight line between them is what light does)
        (a.1.ln() + (b.1.ln() - a.1.ln()) * t).exp()
    }

    /// The scene brightness that is shown as `y`.
    fn back(&self, y: f64) -> f64 {
        let (mut low, mut high) = (-20.0, 6.0);
        for _ in 0..50 {
            let mid = (low + high) / 2.0;
            if self.eval(2f64.powf(mid)) < y { low = mid } else { high = mid }
        }
        2f64.powf(f64::midpoint(low, high))
    }

    fn knots(&self, gain: f64) -> [[f32; 2]; 32] {
        let mut last = 0f32;
        std::array::from_fn(|i| {
            // 11 stops below white to 2 above it.
            let x = 2f64.powf(-11.0 + 13.0 * i as f64 / 31.0);
            // (a little smoothing: neighbors half a step away)
            let y = [0.88, 1.0, 1.14].map(|k| self.eval(x * k / gain)).iter().sum::<f64>() / 3.0;
            last = (y as f32).clamp(last, 0.9995);
            [x as f32, last]
        })
    }
}

/// How much color the picture has at eight steps of brightness, against what
/// the matrix alone gives.
fn chroma(pairs: &[(D3, D3)], m: &Mat3, tone: &CameraTone) -> [f32; 8] {
    let mut top = [8f64; 8];
    let mut low = [8f64; 8];
    // (starts with some weight at 1, in the units of the sums below)
    top.iter_mut().chain(low.iter_mut()).for_each(|v| *v *= 0.01);
    for (s, p) in pairs {
        let c = m.apply(*s);
        let (y, to) = (luma(c), luma(*p));
        if y <= 0.0 {
            continue;
        }
        let shown = f64::from(tone.apply(y as f32));
        let place = to * 7.0;
        let i = (place.floor() as usize).min(6);
        for (n, weight) in [(i, 1.0 - (place - i as f64)), (i + 1, place - i as f64)] {
            for k in 0..3 {
                let (mine, theirs) = ((c[k] / y - 1.0) * shown, p[k] - to);
                top[n] += weight.max(0.0) * mine * theirs;
                low[n] += weight.max(0.0) * mine * mine;
            }
        }
    }
    std::array::from_fn(|i| (top[i] / low[i]).clamp(0.4, 1.8) as f32)
}

/// Camera RGB that `m` turns into white: what full cells become.
pub fn clipped_white(m: &Mat3) -> [f32; 3] {
    let Some(inverse) = m.inverse() else { return [1.0; 3] };
    let n = inverse.apply([1.0; 3]);
    let k = luma(m.apply([1.0; 3])) / luma(m.apply(n)).max(1e-9);
    let white = n.map(|v| (v * k) as f32);
    if white.iter().all(|v| (0.4..2.5).contains(v)) { white } else { [1.0; 3] }
}
