//! Finds the faces in a photo, and gives each a row of numbers that is
//! alike for photos of the same person. All of it on this computer.

use std::path::Path;
use std::sync::OnceLock;

use lightcraft_faces::align::{Rgb, align_to_template};
use lightcraft_faces::known;
use lightcraft_faces::runtime::Embedder;
use lightcraft_faces::yunet::{Detector, Face, Options};
use lightcraft_pipeline::{RenderRequest, render};
use lightcraft_raster::Rgb32f;
use serde::Serialize;

/// Finds faces, does not know anyone. MIT, see models/LICENSE.
static YUNET: &[u8] = include_bytes!("../models/face_detection_yunet_2023mar.onnx");

/// The long side of the picture that is searched.
const SIDE: u32 = 1920;

/// Smaller faces (pixels of that picture) are people far away.
const SMALLEST: f32 = 26.0;

pub struct Faces {
    find: Detector,
    tell: Embedder,
}

#[derive(Serialize)]
pub struct Found {
    /// Left, top, right, bottom: 0..1 of the photo the right way up.
    at: [f32; 4],
    /// 0..1: how sure it is a face.
    score: f32,
    /// 128 numbers, together of length 1.
    #[serde(rename = "who")]
    vector: Vec<f32>,
}

impl Faces {
    /// `model`: the file of SFace, which is not part of ClipForge.
    pub fn open(model: &Path) -> Result<Faces, String> {
        let find = Detector::new(YUNET).map_err(|e| e.to_string())?;
        let tell = Embedder::load(model, &known::sface()).map_err(|e| e.to_string())?;
        Ok(Faces { find, tell })
    }

    pub fn find(&self, bytes: &[u8]) -> Result<Vec<Found>, String> {
        let p = crate::open(bytes, SIDE)?;
        let s = crate::settings(b"{}", false)?;
        let (w, h) = (p.src.width, p.src.height);
        let image = render(&p.src, &p.info, &s, &RenderRequest::fit(w, h)).image;
        let (w, h) = (image.width, image.height);
        let rgb: Vec<u8> = image.data.iter().flat_map(|c| [c[0], c[1], c[2]]).collect();
        let picture = Rgb { data: &rgb, width: w, height: h };

        // The whole photo, then squares of it: smaller faces.
        let mut all = self.look(&rgb, w, (0, 0, w, h), (w, h))?;
        let side = w.min(h);
        let long = w.max(h);
        let squares = if long * 10 > side * 11 { long.div_ceil(side) } else { 0 };
        for i in 0..squares {
            let from = (long - side) * i / (squares - 1).max(1);
            let part = if w > h { (from, 0, side, side) } else { (0, from, side, side) };
            all.extend(self.look(&rgb, w, part, (w, h))?);
        }
        all.sort_by(|a, b| b.score.total_cmp(&a.score));
        let mut kept: Vec<Face> = Vec::new();
        for f in all {
            let size = ((f.x1 - f.x0) * w as f32).min((f.y1 - f.y0) * h as f32);
            if size >= SMALLEST && kept.iter().all(|k| shared(k, &f) < 0.4) {
                kept.push(f);
            }
        }
        let mut faces = Vec::new();
        let (mw, mh) = self.tell.input_size();
        for f in kept {
            let marks = f.landmarks.map(|(x, y)| (x * w as f32, y * h as f32));
            let Some(face) = align_to_template(&picture, &marks, mw, mh) else { continue };
            let Some(Ok(vector)) = self.tell.embed_faces(&[&face]).pop() else { continue };
            faces.push(Found { at: [f.x0, f.y0, f.x1, f.y1], score: f.score, vector });
        }
        Ok(faces)
    }

    /// The faces inside `part` (left, top, width, height) of the picture,
    /// told in the whole of it.
    fn look(&self, rgb: &[u8], stride: usize, part: (usize, usize, usize, usize), whole: (usize, usize)) -> Result<Vec<Face>, String> {
        let (x, y, w, h) = part;
        let cut: Vec<u8> = (y..y + h).flat_map(|r| &rgb[(r * stride + x) * 3..(r * stride + x + w) * 3]).copied().collect();
        let found = self.find.detect(&cut, w, h, &Options { score: 0.7, ..Options::default() }).map_err(|e| e.to_string())?;
        let (ww, wh) = (whole.0 as f32, whole.1 as f32);
        let px = |v: f32| (v * w as f32 + x as f32) / ww;
        let py = |v: f32| (v * h as f32 + y as f32) / wh;
        Ok(found
            .into_iter()
            // A face cut by the edge of the square is whole in another one.
            .filter(|f| (x == 0 || f.x0 > 0.0) && (y == 0 || f.y0 > 0.0) && (x + w == whole.0 || f.x1 < 1.0) && (y + h == whole.1 || f.y1 < 1.0))
            .map(|f| Face {
                x0: px(f.x0),
                y0: py(f.y0),
                x1: px(f.x1),
                y1: py(f.y1),
                score: f.score,
                landmarks: f.landmarks.map(|(a, b)| (px(a), py(b))),
            })
            .collect())
    }
}

/// Where a head is, in 0..1 of the photo's width and height.
pub struct Head {
    /// The face: left, top, right, bottom.
    pub face: [f32; 4],
    /// From the mouth to between the eyes.
    pub up: [f32; 2],
}

/// The heads in a photo, to keep them whole when a person is picked. Only
/// where they are: not who it is, and nothing is kept.
pub fn heads(src: &Rgb32f) -> Vec<Head> {
    static FIND: OnceLock<Option<Detector>> = OnceLock::new();
    let Some(find) = FIND.get_or_init(|| Detector::new(YUNET).ok()) else { return Vec::new() };
    let k = (640.0 / src.width.max(src.height) as f32).min(1.0);
    let (w, h) = (((src.width as f32 * k) as usize).max(1), ((src.height as f32 * k) as usize).max(1));
    let mut kept: Vec<Face> = Vec::new();
    // Once as it is, and once with room around it: a face that fills the
    // photo is only found from further away.
    for room in [0, w.max(h) / 2] {
        let (tw, th) = (w + 2 * room, h + 2 * room);
        let mut rgb = vec![128u8; tw * th * 3];
        for y in 0..h {
            for x in 0..w {
                let c = src.data[(y * src.height / h) * src.width + x * src.width / w];
                let to = ((y + room) * tw + x + room) * 3;
                rgb[to..to + 3].copy_from_slice(&shown(c));
            }
        }
        let Ok(found) = find.detect(&rgb, tw, th, &Options { score: 0.6, ..Options::default() }) else { continue };
        let px = |v: f32| (v * tw as f32 - room as f32) / w as f32;
        let py = |v: f32| (v * th as f32 - room as f32) / h as f32;
        for f in found {
            let f = Face { x0: px(f.x0), y0: py(f.y0), x1: px(f.x1), y1: py(f.y1), score: f.score, landmarks: f.landmarks.map(|(a, b)| (px(a), py(b))) };
            if kept.iter().all(|k| shared(k, &f) < 0.4) {
                kept.push(f);
            }
        }
    }
    kept.iter()
        .map(|f| {
            let m = f.landmarks;
            let up = |v: fn(&(f32, f32)) -> f32| (v(&m[0]) + v(&m[1]) - v(&m[3]) - v(&m[4])) / 2.0;
            Head { face: [f.x0, f.y0, f.x1, f.y1], up: [up(|p| p.0), up(|p| p.1)] }
        })
        .collect()
}

/// A color of the working space as a screen shows it.
fn shown([r, g, b]: [f32; 3]) -> [u8; 3] {
    [
        1.6605 * r - 0.5876 * g - 0.0728 * b,
        -0.1246 * r + 1.1329 * g - 0.0083 * b,
        -0.0182 * r - 0.1006 * g + 1.1187 * b,
    ]
    .map(|v| (v.clamp(0.0, 1.0).powf(1.0 / 2.2) * 255.0) as u8)
}

/// How much of the smaller face is inside the other.
fn shared(a: &Face, b: &Face) -> f32 {
    let w = a.x1.min(b.x1) - a.x0.max(b.x0);
    let h = a.y1.min(b.y1) - a.y0.max(b.y0);
    let area = |f: &Face| (f.x1 - f.x0) * (f.y1 - f.y0);
    if w <= 0.0 || h <= 0.0 { 0.0 } else { w * h / area(a).min(area(b)).max(1e-9) }
}
