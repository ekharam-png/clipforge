//! For looking at RAW files by eye: writes what the engine draws, and says
//! how far it is from the camera's own JPEG.
//!   RAW_IN=folder RAW_OUT=folder cargo test --release --test raw_look -- --nocapture
use std::ffi::c_void;
use std::{fs, path::Path, ptr, slice, time::Instant};

#[repr(C)]
struct Bytes { data: *mut u8, len: usize, width: u32, height: u32 }
use photo_engine as _;
unsafe extern "C" {
    fn pe_open(data: *const u8, len: usize, side: u32, size: *mut u32, out: *mut Bytes) -> *mut c_void;
    fn pe_close(p: *mut c_void);
    fn pe_draw(p: *const c_void, json: *const u8, len: usize, how: *const [u32; 8], out: *mut Bytes) -> i32;
}

fn draw(bytes: &[u8], side: u32, json: &str) -> Result<(u32, u32, Vec<u8>, [u32; 2], u128), String> {
    let mut size = [0u32; 2];
    let mut out = Bytes { data: ptr::null_mut(), len: 0, width: 0, height: 0 };
    let t = Instant::now();
    unsafe {
        let p = pe_open(bytes.as_ptr(), bytes.len(), side, size.as_mut_ptr(), &mut out);
        let text = |o: &Bytes| String::from_utf8_lossy(slice::from_raw_parts(o.data, o.len)).into_owned();
        if p.is_null() { return Err(text(&out)); }
        let ms = t.elapsed().as_millis();
        let how = [900, 900, 0, 0, 0, 0, 0, 0];
        let ok = pe_draw(p, json.as_ptr(), json.len(), &how, &mut out);
        pe_close(p);
        if ok == 0 { return Err(text(&out)); }
        Ok((out.width, out.height, slice::from_raw_parts(out.data, out.len).to_vec(), size, ms))
    }
}

#[test]
fn look() {
    let (Ok(from), Ok(to)) = (std::env::var("RAW_IN"), std::env::var("RAW_OUT")) else { return };
    let save = |name: &str, d: &(u32, u32, Vec<u8>, [u32; 2], u128)| {
        let mut b = format!("P6 {} {} 255\n", d.0, d.1).into_bytes();
        d.2.chunks(4).for_each(|p| b.extend(&p[..3]));
        fs::write(Path::new(&to).join(name), b).unwrap();
    };
    let mut files: Vec<_> = fs::read_dir(from).unwrap().map(|e| e.unwrap().path()).collect();
    files.sort();
    for f in files.iter().filter(|f| f.extension().is_some_and(|e| e.eq_ignore_ascii_case("nef"))) {
        let bytes = fs::read(f).unwrap();
        let name = f.file_stem().unwrap().to_string_lossy().into_owned();
        match draw(&bytes, 1600, "{}") {
            Err(e) => println!("{name}: {e}"),
            Ok(d) => {
                save(&format!("{name}-a.ppm"), &d);
                let up = draw(&bytes, 1600, r#"{"shadows":60,"highlights":-60,"exposure":0.5}"#).unwrap();
                save(&format!("{name}-c.ppm"), &up);
                let mut off = String::new();
                if let Some(jpeg) = lightcraft_raw::embedded_preview(&bytes)
                    && let Ok(j) = draw(&jpeg, 1600, "{}")
                {
                    save(&format!("{name}-b.ppm"), &j);
                    if (j.0, j.1) == (d.0, d.1) {
                        let sum: u64 = d.2.iter().zip(&j.2).map(|(a, b)| u64::from(a.abs_diff(*b))).sum();
                        off = format!("{:.1} of 255 from the camera", sum as f64 / (d.2.len() as f64 * 0.75));
                    }
                }
                println!("{name}: {:?} open {} ms  {off}", d.3, d.4);
            }
        }
    }
}
