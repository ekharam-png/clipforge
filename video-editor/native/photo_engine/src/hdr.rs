//! One photo out of several of the same scene, darker and brighter ones:
//! every part comes from the photos that show it best. LightCraft lines the
//! photos up and adds their light; here the sum gets the colors and the
//! brightness of the middle photo, so it starts out looking like that one,
//! with far more left in the shadows and the highlights.

use std::sync::Arc;

use craft_metadata::camera_fields;
use lightcraft_codecs::{DecodeOptions, decode};
use lightcraft_color::{D50, D65, Mat3, REC2020, bradford};
use lightcraft_merge::{Deghost, Frame, FrameColor, HdrOptions, MergeError, load_frame_with, merge_hdr};
use lightcraft_pipeline::optics::reorient_lens;
use lightcraft_pipeline::{SourceInfo, StageCache};
use lightcraft_raw::highlight;

use crate::{MAX_PIXELS, Photo, raw};

const MOST: usize = 9;

/// Pixels of all photos together: 12 bytes each while they are added. Above
/// it all of them are made smaller.
const TOGETHER: f64 = 230e6;

fn plain(e: MergeError) -> String {
    match e {
        MergeError::Mismatch(_) => "These photos do not have the same size. HDR needs photos of one scene, taken one after the other.".into(),
        MergeError::Decode(_) => "One of the photos cannot be read.".into(),
        e => e.to_string(),
    }
}

/// Width and height as they are in the file.
fn size(bytes: &[u8]) -> Result<(usize, usize), String> {
    if raw::is_raw(bytes) {
        let i = lightcraft_raw::probe_info(bytes).map_err(|e| raw::plain(&e))?;
        return Ok(i.developed_size());
    }
    let d = decode(bytes, DecodeOptions { max_pixels: MAX_PIXELS, max_size: Some((64, 64)), ..DecodeOptions::default() })
        .map_err(|_| "One of the photos cannot be read.".to_string())?;
    Ok((d.source_width as usize, d.source_height as usize))
}

pub fn merge(files: &[&[u8]], max_side: u32) -> Result<Photo, String> {
    if files.len() < 2 || files.len() > MOST {
        return Err(format!("HDR takes 2 to {MOST} photos."));
    }
    let sizes = files.iter().map(|f| size(f)).collect::<Result<Vec<_>, _>>()?;
    let (w, h) = sizes[0];
    if sizes.iter().any(|s| *s != sizes[0]) {
        return Err(plain(MergeError::Mismatch(String::new())));
    }
    if files.iter().any(|f| raw::is_raw(f) != raw::is_raw(files[0])) {
        return Err("HDR needs either only RAW files or only JPEGs.".into());
    }
    if (w * h) as u64 > MAX_PIXELS {
        return Err("this photo is too large".into());
    }
    let long = w.max(h);
    let room = (long as f64 * (TOGETHER / (w * h * files.len()) as f64).sqrt().min(1.0)) as usize;
    let side = if max_side == 0 { room } else { room.min(max_side as usize) };
    let edge = (side < long).then_some(side);

    let frames = files
        .iter()
        .map(|f| {
            // (its answer: the colors stay as the file says)
            load_frame_with(f, edge, false, false, &|raw, _| {
                raw.suppress_hot_pixels();
                None
            })
            .map_err(plain)
        })
        .collect::<Result<Vec<Frame>, _>>()?;
    let clip: Vec<f32> = frames.iter().map(|f| f.clip).collect();
    // Things that moved between the photos come from one of them.
    let o = HdrOptions { align: true, deghost: Deghost::Medium };
    let r = merge_hdr(frames, &o, &|_, _| true).map_err(plain)?;
    let middle = files[r.reference];
    let turn = r.orientation;
    let mut img = r.radiance;

    let (wb, matrix, tone, lens);
    if r.raw {
        let mut file = lightcraft_raw::decode(middle).map_err(|e| raw::plain(&e))?;
        lens = raw::lens(&file);
        file.opcodes.list3.retain(|o| !o.is_lens_correction());
        let c = raw::colors(&mut file, middle, lens.as_ref());
        (wb, matrix, tone) = (c.wb, c.matrix, c.tone);
        // What was too bright even in the darkest photo.
        let (dark, ev) = r.ev.iter().copied().enumerate().min_by(|a, b| a.1.total_cmp(&b.1)).unwrap_or((0, 0.0));
        let full = clip[dark] * 2f64.powf(-ev) as f32;
        if full.is_finite() && full > 0.0 {
            img.map_in_place(|p| p.map(|v| v / full));
            highlight::reconstruct_with(&mut img, wb, 0.95, raw::clipped_white(&matrix));
            img.map_in_place(|p| p.map(|v| v * full));
        }
    } else {
        lens = None;
        wb = [1.0; 3];
        let from = match &r.color {
            FrameColor::Linear { to_xyz_d50 } => REC2020.from_xyz().mul(&bradford(D50, D65)).mul(to_xyz_d50),
            FrameColor::Camera(_) => Mat3::IDENTITY,
        };
        let o = DecodeOptions { max_pixels: MAX_PIXELS, max_size: Some((800, 800)), ..DecodeOptions::default() };
        let picture = decode(middle, o).map_err(|e| e.to_string())?.into_working();
        let look = raw::Look::fit(&img, wb, &from, &picture);
        (matrix, tone) = look.map_or((from, None), |l| (l.matrix, Some(l.tone)));
    }
    let m = matrix.0.map(|r| r.map(|v| v as f32));
    img.map_in_place(|p| {
        let c = [p[0] * wb[0], p[1] * wb[1], p[2] * wb[2]];
        m.map(|r| {
            let v = r[0] * c[0] + r[1] * c[1] + r[2] * c[2];
            if v.is_finite() { v } else { 0.0 }
        })
    });
    let (fw, fh) = if max_side == 0 { (img.width, img.height) } else { let k = room as f64 / long as f64; ((w as f64 * k).round() as usize, (h as f64 * k).round() as usize) };
    let full = if turn.swaps_axes() { (fh, fw) } else { (fw, fh) };
    let info = SourceInfo {
        raw: true,
        lens: lens.map(|l| reorient_lens(&l, turn, fw as f64, fh as f64)),
        relative_wb: true,
        camera_tone: tone,
        native_long: Some(fw.max(fh)),
        native_size: Some(full),
        ..SourceInfo::default()
    };
    let camera = camera_fields::try_build(&camera_fields::read(middle)).ok();
    Ok(Photo {
        src: Arc::new(img.into_oriented(turn)),
        info,
        cache: StageCache::default(),
        full: (full.0 as u32, full.1 as u32),
        camera,
        sensor: r.raw,
    })
}
