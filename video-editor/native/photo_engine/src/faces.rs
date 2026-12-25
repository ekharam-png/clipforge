//! Finds the faces in a photo, and gives each a row of numbers that is
//! alike for photos of the same person. All of it on this computer.

use std::path::Path;

use lightcraft_faces::align::{Rgb, align_to_template};
use lightcraft_faces::known;
use lightcraft_faces::runtime::Embedder;
use lightcraft_faces::yunet::{Detector, Face, Options};
use lightcraft_pipeline::{RenderRequest, render};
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

/// How much of the smaller face is inside the other.
fn shared(a: &Face, b: &Face) -> f32 {
    let w = a.x1.min(b.x1) - a.x0.max(b.x0);
    let h = a.y1.min(b.y1) - a.y0.max(b.y0);
    let area = |f: &Face| (f.x1 - f.x0) * (f.y1 - f.y0);
    if w <= 0.0 || h <= 0.0 { 0.0 } else { w * h / area(a).min(area(b)).max(1e-9) }
}
