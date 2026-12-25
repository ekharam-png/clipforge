//! For looking at HDR by eye: makes darker and brighter photos out of one
//! RAW file, puts them together and writes what the engine draws.
//!   RAW_IN=file.nef RAW_OUT=folder cargo test --release --test hdr_look -- --nocapture
use std::ffi::c_void;
use std::{fs, path::Path, ptr, slice, time::Instant};

use lightcraft_raw::{DngWriteOptions, RawData};
use photo_engine as _;

#[repr(C)]
struct Bytes { data: *mut u8, len: usize, width: u32, height: u32 }
unsafe extern "C" {
    fn pe_open(data: *const u8, len: usize, side: u32, size: *mut u32, out: *mut Bytes) -> *mut c_void;
    fn pe_hdr(data: *const *const u8, lens: *const usize, n: usize, side: u32, size: *mut u32, out: *mut Bytes) -> *mut c_void;
    fn pe_close(p: *mut c_void);
    fn pe_draw(p: *const c_void, json: *const u8, len: usize, how: *const [u32; 8], out: *mut Bytes) -> i32;
    fn pe_save(p: *const c_void, json: *const u8, len: usize, side: u32, quality: u8, out: *mut Bytes) -> i32;
}
fn none() -> Bytes { Bytes { data: ptr::null_mut(), len: 0, width: 0, height: 0 } }
fn take(o: &Bytes) -> Vec<u8> { unsafe { slice::from_raw_parts(o.data, o.len).to_vec() } }

fn open(files: &[Vec<u8>], side: u32) -> *mut c_void {
    let (mut size, mut out) = ([0u32; 2], none());
    let t = Instant::now();
    let p = unsafe {
        if let [one] = files {
            pe_open(one.as_ptr(), one.len(), side, size.as_mut_ptr(), &mut out)
        } else {
            let at: Vec<_> = files.iter().map(|f| f.as_ptr()).collect();
            let n: Vec<_> = files.iter().map(Vec::len).collect();
            pe_hdr(at.as_ptr(), n.as_ptr(), files.len(), side, size.as_mut_ptr(), &mut out)
        }
    };
    if p.is_null() { panic!("{}", String::from_utf8_lossy(&take(&out))) }
    println!("{} files at {side}: {size:?} in {} ms", files.len(), t.elapsed().as_millis());
    p
}

fn save(p: *const c_void, json: &str) -> Vec<u8> {
    let mut out = none();
    assert_eq!(unsafe { pe_save(p, json.as_ptr(), json.len(), 0, 93, &mut out) }, 1);
    take(&out)
}

/// Another exposure time in the file, for photos drawn from one.
fn exposed(mut jpeg: Vec<u8>, stops: i32) -> Vec<u8> {
    let tag = [0x9a, 0x82, 5, 0, 1, 0, 0, 0];
    let start = jpeg.windows(6).position(|w| w == b"Exif\0\0").unwrap() + 6;
    let (at, big) = match jpeg.windows(8).position(|w| w == tag) {
        Some(at) => (at, false),
        None => (jpeg.windows(8).position(|w| w == [0x82, 0x9a, 0, 5, 0, 0, 0, 1]).unwrap(), true),
    };
    let four: [u8; 4] = jpeg[at + 8..at + 12].try_into().unwrap();
    let to = start + if big { u32::from_be_bytes(four) } else { u32::from_le_bytes(four) } as usize;
    let (a, b) = (100 * 2u32.pow((stops + 4) as u32), 100 * 1600u32);
    let put = |v: u32| if big { v.to_be_bytes() } else { v.to_le_bytes() };
    jpeg[to..to + 4].copy_from_slice(&put(a));
    jpeg[to + 4..to + 8].copy_from_slice(&put(b));
    jpeg
}

#[test]
fn look() {
    let (Ok(from), Ok(to)) = (std::env::var("RAW_IN"), std::env::var("RAW_OUT")) else { return };
    let show = |name: &str, files: &[Vec<u8>], json: &str| {
        let p = open(files, 1600);
        let how = [1100, 1100, 0, 0, 0, 0, 0, 0];
        let mut out = none();
        assert_eq!(unsafe { pe_draw(p, json.as_ptr(), json.len(), &how, &mut out) }, 1);
        unsafe { pe_close(p) };
        let mut b = format!("P6 {} {} 255\n", out.width, out.height).into_bytes();
        take(&out).chunks(4).for_each(|p| b.extend(&p[..3]));
        fs::write(Path::new(&to).join(name), b).unwrap();
    };
    let bytes = fs::read(from).unwrap();
    let auto = r#"{"shadows":60,"highlights":-80}"#;

    // As the camera's JPEGs would be.
    let one = open(slice::from_ref(&bytes), 0);
    let jpegs: Vec<Vec<u8>> = [-2, 0, 2].iter().map(|ev| exposed(save(one, &format!("{{\"exposure\":{ev}}}")), *ev)).collect();
    unsafe { pe_close(one) };
    for (i, j) in jpegs.iter().enumerate() {
        fs::write(Path::new(&to).join(format!("bracket_{i}.jpg")), j).unwrap();
    }
    show("j0.ppm", &jpegs[1..2], "{}");
    show("j1.ppm", &jpegs, "{}");
    show("j2.ppm", &jpegs, auto);
    show("j3.ppm", &jpegs[1..2], auto);

    // As its RAW files would be: more and less light on the same sensor.
    let raw = lightcraft_raw::decode(&bytes).unwrap();
    let RawData::U16(cells) = &raw.data else { return };
    let (black, white) = (f64::from(raw.black.values[0]), f64::from(raw.white[0]));
    let raws: Vec<Vec<u8>> = [-2f64, 0.0, 2.0].iter().map(|ev| {
        let mut r = raw.clone();
        let k = 2f64.powf(*ev);
        r.data = RawData::U16(cells.iter().map(|v| {
            // (full in the file: brighter than anything)
            if f64::from(*v) > white * 0.98 { return white as u16; }
            ((f64::from(*v) - black) * k + black).round().clamp(0.0, white) as u16
        }).collect());
        r.metadata.exposure_time = Some(0.01 * k);
        lightcraft_raw::write_dng(&r, &DngWriteOptions::default()).unwrap()
    }).collect();
    show("r0.ppm", &raws[1..2], "{}");
    show("r1.ppm", &raws, "{}");
    show("r2.ppm", &raws, auto);
    show("r3.ppm", &raws[1..2], auto);
    let p = open(&raws, 0);
    unsafe { pe_close(p) };
}
