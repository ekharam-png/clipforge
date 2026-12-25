//! For trying the search for faces:
//!   FACE_MODEL=sface.onnx FACES_IN=folder cargo test --release --test faces_look -- --nocapture
use std::ffi::c_void;
use std::{fs, ptr, slice, time::Instant};

use photo_engine as _;

#[repr(C)]
struct Bytes { data: *mut u8, len: usize, width: u32, height: u32 }
unsafe extern "C" {
    fn pe_faces_open(path: *const u8, len: usize, out: *mut Bytes) -> *mut c_void;
    fn pe_faces_close(f: *mut c_void);
    fn pe_faces(f: *const c_void, data: *const u8, len: usize, out: *mut Bytes) -> i32;
}

#[test]
fn look() {
    let (Ok(model), Ok(from)) = (std::env::var("FACE_MODEL"), std::env::var("FACES_IN")) else { return };
    let mut out = Bytes { data: ptr::null_mut(), len: 0, width: 0, height: 0 };
    let t = Instant::now();
    let f = unsafe { pe_faces_open(model.as_ptr(), model.len(), &mut out) };
    assert!(!f.is_null(), "{}", String::from_utf8_lossy(unsafe { slice::from_raw_parts(out.data, out.len) }));
    println!("ready in {} ms", t.elapsed().as_millis());
    let mut files: Vec<_> = fs::read_dir(from).unwrap().map(|e| e.unwrap().path()).filter(|p| p.extension().is_some_and(|e| e == "jpg")).collect();
    files.sort();
    for p in files {
        let bytes = fs::read(&p).unwrap();
        let t = Instant::now();
        assert_eq!(unsafe { pe_faces(f, bytes.as_ptr(), bytes.len(), &mut out) }, 1);
        let json = unsafe { slice::from_raw_parts(out.data, out.len) };
        let found: serde_json::Value = serde_json::from_slice(json).unwrap();
        println!("{}: {} faces in {} ms", p.file_name().unwrap().to_string_lossy(), found.as_array().unwrap().len(), t.elapsed().as_millis());
        fs::write(p.with_extension("json"), json).unwrap();
    }
    unsafe { pe_faces_close(f) };
}
