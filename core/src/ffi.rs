//! Interface C appelée par Swift. Contrat : pointeurs valides, chaînes UTF-8 avec leur longueur.
use crate::{
    fuzzy,
    index::{Index, Kind},
};
use std::borrow::Cow;
use std::ffi::c_void;
use std::sync::Arc;

unsafe fn text<'a>(p: *const u8, len: usize) -> Cow<'a, str> {
    if p.is_null() || len == 0 { Cow::Borrowed("") } else { String::from_utf8_lossy(std::slice::from_raw_parts(p, len)) }
}

/// Liste de chemins séparés par des octets nuls.
unsafe fn list(p: *const u8, len: usize) -> Vec<String> {
    text(p, len).split('\0').filter(|s| !s.is_empty()).map(String::from).collect()
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_score(q: *const u8, q_len: usize, name: *const u8, name_len: usize) -> i32 {
    fuzzy::score_query(&text(q, q_len), &text(name, name_len))
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_index_new(roots: *const u8, roots_len: usize, home: *const u8, home_len: usize) -> *const Index {
    Arc::into_raw(Index::new(list(roots, roots_len), text(home, home_len).into_owned()))
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_index_free(i: *const Index) {
    drop(Arc::from_raw(i));
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_index_count(i: *const Index) -> usize {
    (*i).count()
}

/// `done` est appelé depuis un fil quelconque, une fois par racine. `ctx` doit rester valide.
#[no_mangle]
pub unsafe extern "C" fn lucarne_index_scan(i: *const Index, ctx: *mut c_void, done: extern "C" fn(*mut c_void)) {
    Arc::increment_strong_count(i);
    let ctx = ctx as usize;
    Arc::from_raw(i).scan_all(move || done(ctx as *mut c_void));
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_index_changed(i: *const Index, paths: *const u8, len: usize) {
    (*i).changed(&list(paths, len));
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_index_search(
    i: *const Index, q: *const u8, q_len: usize, limit: usize, kind: u8, ctx: *mut c_void,
    each: extern "C" fn(*mut c_void, *const u8, usize, bool, i32),
) {
    for h in (*i).search(&text(q, q_len), limit, Kind::from_raw(kind)) {
        each(ctx, h.path.as_ptr(), h.path.len(), h.is_dir, h.score);
    }
}

#[no_mangle]
pub unsafe extern "C" fn lucarne_kind(name: *const u8, len: usize) -> u8 {
    Kind::of(&text(name, len), false) as u8
}
