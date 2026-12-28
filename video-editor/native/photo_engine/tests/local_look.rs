//! For looking at found parts, removed and copied things by eye.
//!   LOOK_IN=file LOOK_OUT=file.ppm LOOK_WHAT=grass LOOK_JSON='{…}' cargo test --release --test local_look
//! LOOK_WHAT (sky, grass, snow; subject in LOOK_BOX=left,top,right,bottom) is found and shown in red; without it the edit
//! LOOK_JSON is drawn. LOOK_COVER: its first spot is covered from the best place. LOOK_SHOW: the id of a part shown in red.
use std::ffi::c_void;
use std::{env, fs, ptr, slice};

#[repr(C)]
struct Bytes { data: *mut u8, len: usize, width: u32, height: u32 }
use photo_engine as _;
unsafe extern "C" {
    fn pe_open(data: *const u8, len: usize, side: u32, size: *mut u32, out: *mut Bytes) -> *mut c_void;
    fn pe_close(p: *mut c_void);
    fn pe_select(p: *const c_void, what: u32, around: *const f64, out: *mut Bytes) -> i32;
    fn pe_cover(p: *const c_void, json: *const u8, len: usize, spot: u32, way: *mut f64) -> i32;
    fn pe_draw(p: *const c_void, json: *const u8, len: usize, how: *const [u32; 8], out: *mut Bytes) -> i32;
}

#[test]
fn look() {
    let (Ok(from), Ok(to)) = (env::var("LOOK_IN"), env::var("LOOK_OUT")) else { return };
    let bytes = fs::read(from).unwrap();
    let mut json = env::var("LOOK_JSON").unwrap_or("{}".into());
    let mut show = env::var("LOOK_SHOW").ok().and_then(|v| v.parse().ok()).unwrap_or(0);
    let mut size = [0u32; 2];
    let mut out = Bytes { data: ptr::null_mut(), len: 0, width: 0, height: 0 };
    unsafe {
        let p = pe_open(bytes.as_ptr(), bytes.len(), 1600, size.as_mut_ptr(), &mut out);
        assert!(!p.is_null());
        if let Ok(what) = env::var("LOOK_WHAT") {
            let n = ["sky", "subject", "grass", "snow"].iter().position(|w| *w == what).unwrap() as u32;
            let around: Vec<f64> = env::var("LOOK_BOX").unwrap_or_default().split(',').filter_map(|v| v.parse().ok()).collect();
            assert_eq!(pe_select(p, n, if around.len() == 4 { around.as_ptr() } else { ptr::null() }, &mut out), 1);
            let found = String::from_utf8_lossy(slice::from_raw_parts(out.data, out.len)).into_owned();
            if found.is_empty() { return println!("no {what}"); }
            // LOOK_SET: what is done to it, as in "exposure":-2; without it the part is shown.
            let set = env::var("LOOK_SET").map(|v| format!(",{v}")).unwrap_or_default();
            show = u32::from(set.is_empty());
            json = format!(r#"{{"areas":[{{"id":1,"kind":"{what}","found":"{found}"{set}}}]}}"#);
        }
        if env::var("LOOK_COVER").is_ok() {
            let mut way = [0f64; 2];
            assert_eq!(pe_cover(p, json.as_ptr(), json.len(), 0, way.as_mut_ptr()), 1);
            json = json.replacen(r#""size""#, &format!(r#""from":[{},{}],"size""#, way[0], way[1]), 1);
        }
        assert_eq!(pe_draw(p, json.as_ptr(), json.len(), &[1200, 1200, 0, 0, 0, 0, 0, show], &mut out), 1);
        let mut b = format!("P6 {} {} 255\n", out.width, out.height).into_bytes();
        slice::from_raw_parts(out.data, out.len).chunks(4).for_each(|p| b.extend(&p[..3]));
        fs::write(to, b).unwrap();
        pe_close(p);
    }
}
