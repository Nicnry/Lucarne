//! Index des noms de fichiers, en mémoire, rangé par dossier.
//! Un changement ne relit que le dossier concerné : rien n'est reconstruit.
use crate::fuzzy;
use crate::walk::{self, Buffer};
use rayon::prelude::*;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};
use std::sync::{Arc, Condvar, Mutex, RwLock};
use std::time::{SystemTime, UNIX_EPOCH};

const EXCLUDED: [&str; 5] = ["node_modules", "__pycache__", "Pods", "DerivedData", "venv"];
/// Dossiers que le Finder présente comme un seul fichier : on ne descend pas dedans.
const PACKAGES: [&str; 31] = [
    "app", "appex", "band", "bundle", "component", "docset", "dsym", "fcpbundle", "framework", "imovielibrary", "kext", "key", "logicx",
    "mpkg", "musiclibrary", "numbers", "pages", "photoslibrary", "pkg", "playground", "plugin", "prefpane", "qlgenerator", "rtfd", "scptd",
    "tvlibrary", "workflow", "xcarchive", "xcodeproj", "xcworkspace", "xpc",
];
const MAX_ENTRIES: usize = 2_000_000;

/// Filtre de recherche. Valeurs partagées avec Swift (`FileKind`).
#[derive(Clone, Copy, PartialEq, Debug)]
#[repr(u8)]
pub enum Kind {
    Any = 0,
    Document = 1,
    Image = 2,
    Folder = 3,
}

impl Kind {
    pub fn from_raw(v: u8) -> Kind {
        match v {
            1 => Kind::Document,
            2 => Kind::Image,
            3 => Kind::Folder,
            _ => Kind::Any,
        }
    }

    pub fn of(name: &str, is_dir: bool) -> Kind {
        if is_dir {
            return Kind::Folder;
        }
        let Some((_, ext)) = name.rsplit_once('.') else { return Kind::Any };
        let is = |list: &[&str]| list.iter().any(|e| ext.eq_ignore_ascii_case(e));
        if is(&DOCUMENTS) {
            Kind::Document
        } else if is(&IMAGES) {
            Kind::Image
        } else {
            Kind::Any
        }
    }
}

const DOCUMENTS: [&str; 23] = [
    "pdf", "doc", "docx", "odt", "rtf", "rtfd", "txt", "md", "pages", "tex", "epub", "xls", "xlsx", "ods", "csv", "tsv", "numbers", "ppt",
    "pptx", "odp", "key", "eml", "webarchive",
];
const IMAGES: [&str; 18] =
    ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "svg", "raw", "dng", "cr2", "nef", "arw", "psd", "avif"];

struct Record {
    mask: u64,
    name_end: u32,
    folded_end: u32,
    modified: u32,
    is_dir: bool,
    kind: Kind,
}

pub struct Dir {
    path: String,
    path_folded: Vec<u8>,
    mask: u64,
    names: String,
    folded: Vec<u8>,
    records: Vec<Record>,
}

impl Dir {
    fn read(path: String, home: &str, buf: &mut Buffer) -> Dir {
        let mut d = Dir { path_folded: fuzzy::fold(path.strip_prefix(home).unwrap_or(&path)), path, mask: 0, names: String::new(), folded: vec![], records: vec![] };
        let (mut target, mut cargo) = (None, false);
        walk::read_dir(&d.path, buf, |f| {
            cargo |= f.name == "Cargo.toml";
            if f.hidden || EXCLUDED.contains(&f.name) {
                return;
            }
            if f.name == "target" {
                target = Some(d.records.len());
            }
            let start = d.folded.len();
            d.names.push_str(f.name);
            fuzzy::fold_into(f.name, &mut d.folded);
            let mask = fuzzy::mask(&d.folded[start..]);
            d.mask |= mask;
            let is_dir = f.is_dir && !is_package(f.name);
            d.records.push(Record {
                mask,
                name_end: d.names.len() as u32,
                folded_end: d.folded.len() as u32,
                modified: f.modified,
                is_dir,
                kind: Kind::of(f.name, is_dir),
            });
        });
        // Sorties de compilation Rust : on garde le nom, sans descendre.
        if let (Some(i), true) = (target, cargo) {
            d.records[i].is_dir = false;
        }
        d.names.shrink_to_fit();
        d.folded.shrink_to_fit();
        d.records.shrink_to_fit();
        d
    }

    fn name(&self, i: usize) -> &str {
        let start = if i == 0 { 0 } else { self.records[i - 1].name_end as usize };
        &self.names[start..self.records[i].name_end as usize]
    }

    fn folders(&self) -> impl Iterator<Item = &str> {
        (0..self.records.len()).filter(|&i| self.records[i].is_dir).map(|i| self.name(i))
    }
}

fn is_package(name: &str) -> bool {
    name.rsplit_once('.').is_some_and(|(stem, ext)| !stem.is_empty() && PACKAGES.iter().any(|p| ext.eq_ignore_ascii_case(p)))
}

#[derive(Debug, PartialEq)]
pub struct Hit {
    pub path: String,
    pub is_dir: bool,
    pub score: i32,
}

#[derive(Default)]
struct Pending {
    scanning: HashSet<String>,
    /// Changements reçus pendant le parcours de leur racine : rejoués ensuite.
    late: HashSet<String>,
}

pub struct Index {
    roots: Vec<String>,
    home: String,
    dirs: RwLock<HashMap<String, Dir>>,
    pending: Mutex<Pending>,
    count: AtomicUsize,
}

fn inside(path: &str, root: &str) -> bool {
    path.strip_prefix(root).is_some_and(|r| r.is_empty() || r.starts_with('/'))
}

impl Index {
    pub fn new(roots: Vec<String>, home: String) -> Arc<Self> {
        Arc::new(Index { roots, home, dirs: RwLock::default(), pending: Mutex::default(), count: AtomicUsize::new(0) })
    }

    pub fn count(&self) -> usize {
        self.count.load(Relaxed)
    }

    /// Un fil par racine : macOS peut bloquer l'accès à un dossier jusqu'à la réponse
    /// de l'utilisateur, ce qui ne doit pas retarder les autres.
    pub fn scan_all(self: &Arc<Self>, progress: impl Fn() + Send + Sync + 'static) {
        let progress = Arc::new(progress);
        for root in &self.roots {
            if !self.pending.lock().unwrap().scanning.insert(root.clone()) {
                continue;
            }
            let (me, root, progress) = (self.clone(), root.clone(), progress.clone());
            std::thread::spawn(move || {
                let found = me.walk(root.clone());
                me.replace(&root, found);
                let late: Vec<String> = {
                    let mut p = me.pending.lock().unwrap();
                    p.scanning.remove(&root);
                    let (mine, rest): (Vec<String>, Vec<String>) = p.late.drain().partition(|d| inside(d, &root));
                    p.late.extend(rest);
                    mine
                };
                me.changed(&late);
                progress();
            });
        }
    }

    fn replace(&self, root: &str, found: Vec<Dir>) {
        let mut dirs = self.dirs.write().unwrap();
        dirs.retain(|k, _| !inside(k, root));
        dirs.extend(found.into_iter().map(|d| (d.path.clone(), d)));
        self.count.store(dirs.values().map(|d| d.records.len()).sum(), Relaxed);
    }

    fn walk(&self, root: String) -> Vec<Dir> {
        struct Work {
            stack: Vec<String>,
            busy: usize,
        }
        let work = Mutex::new(Work { stack: vec![root], busy: 0 });
        let (wake, total) = (Condvar::new(), AtomicUsize::new(0));
        let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(6);
        let worker = || {
            let (mut out, mut buf) = (vec![], Buffer::new());
            let mut w = work.lock().unwrap();
            loop {
                if let Some(path) = w.stack.pop() {
                    w.busy += 1;
                    drop(w);
                    let d = Dir::read(path, &self.home, &mut buf);
                    let full = total.fetch_add(d.records.len(), Relaxed) > MAX_ENTRIES;
                    let next: Vec<String> = if full { vec![] } else { d.folders().map(|n| format!("{}/{}", d.path, n)).collect() };
                    out.push(d);
                    w = work.lock().unwrap();
                    w.busy -= 1;
                    w.stack.extend(next);
                    if w.stack.len() > 1 || (w.stack.is_empty() && w.busy == 0) {
                        wake.notify_all();
                    }
                } else if w.busy == 0 {
                    return out;
                } else {
                    w = wake.wait(w).unwrap();
                }
            }
        };
        std::thread::scope(|s| {
            let handles: Vec<_> = (0..threads).map(|_| s.spawn(worker)).collect();
            handles.into_iter().flat_map(|h| h.join().unwrap()).collect()
        })
    }

    /// Dossiers signalés par FSEvents.
    pub fn changed(&self, paths: &[String]) {
        let mut buf = Buffer::new();
        for path in paths {
            let path = path.strip_suffix('/').unwrap_or(path);
            {
                let mut p = self.pending.lock().unwrap();
                if p.scanning.iter().any(|r| inside(path, r)) {
                    p.late.insert(path.to_string());
                    continue;
                }
            }
            let before: HashSet<String> = match self.dirs.read().unwrap().get(path) {
                Some(d) => d.folders().map(String::from).collect(),
                None => continue, // dossier exclu ou inconnu
            };
            let new = Dir::read(path.to_string(), &self.home, &mut buf);
            let after: HashSet<String> = new.folders().map(String::from).collect();
            let added: Vec<Dir> = after.difference(&before).flat_map(|n| self.walk(format!("{path}/{n}"))).collect();
            let gone: Vec<String> = before.difference(&after).map(|n| format!("{path}/{n}")).collect();

            let mut dirs = self.dirs.write().unwrap();
            if !gone.is_empty() {
                dirs.retain(|k, _| !gone.iter().any(|g| inside(k, g)));
            }
            dirs.insert(path.to_string(), new);
            dirs.extend(added.into_iter().map(|d| (d.path.clone(), d)));
            self.count.store(dirs.values().map(|d| d.records.len()).sum(), Relaxed);
        }
    }

    /// Sans texte mais avec un filtre : les éléments modifiés le plus récemment.
    pub fn search(&self, query: &str, limit: usize, kind: Kind) -> Vec<Hit> {
        let folded = fuzzy::fold(query);
        let words: Vec<(&[u8], u64)> = folded.split(|b| b.is_ascii_whitespace()).filter(|w| !w.is_empty()).map(|w| (w, fuzzy::mask(w))).collect();
        if (words.is_empty() && kind == Kind::Any) || limit == 0 {
            return vec![];
        }
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs()) as f32;
        let dirs = self.dirs.read().unwrap();

        let mut best = if self.count() < 20_000 {
            dirs.values().fold(vec![], |out, d| scan(&words, now, limit, kind, out, d))
        } else {
            dirs.par_iter().map(|(_, d)| d).fold(Vec::new, |out, d| scan(&words, now, limit, kind, out, d)).reduce(Vec::new, |mut a, b| {
                a.extend(b);
                a
            })
        };
        keep(&mut best, limit);
        best.into_iter().map(|(score, _, d, i)| Hit { path: format!("{}/{}", d.path, d.name(i)), is_dir: d.records[i].is_dir, score }).collect()
    }
}

type Ranked<'a> = (i32, u32, &'a Dir, usize);

fn keep(v: &mut Vec<Ranked>, limit: usize) {
    let order = |a: &Ranked, b: &Ranked| (b.0, b.1).cmp(&(a.0, a.1)).then_with(|| (&a.2.path, a.3).cmp(&(&b.2.path, b.3)));
    if v.len() > limit {
        v.select_nth_unstable_by(limit, order);
        v.truncate(limit);
    }
    v.sort_unstable_by(order);
}

/// Ajoute à `out` les noms de `d` qui correspondent à tous les mots.
fn scan<'a>(words: &[(&[u8], u64)], now: f32, limit: usize, kind: Kind, mut out: Vec<Ranked<'a>>, d: &'a Dir) -> Vec<Ranked<'a>> {
    let mut in_path = [0i32; 8];
    if words.len() > 1 {
        for (k, (w, _)) in words.iter().take(8).enumerate() {
            in_path[k] = if fuzzy::score(w, &d.path_folded) >= 500 { 450 } else { 0 };
        }
    }
    // Aucun nom du dossier ne peut convenir : on le saute en entier.
    if words.iter().enumerate().any(|(k, (_, m))| d.mask & m != *m && in_path.get(k).is_none_or(|s| *s == 0)) {
        return out;
    }
    let mut start = 0;
    for (i, r) in d.records.iter().enumerate() {
        let name = &d.folded[start..r.folded_end as usize];
        start = r.folded_end as usize;
        if kind != Kind::Any && r.kind != kind {
            continue;
        }
        if words.is_empty() {
            out.push((0, r.modified, d, i));
            continue;
        }
        let (mut sum, mut in_name) = (0, false);
        for (k, (w, m)) in words.iter().enumerate() {
            let mut s = if r.mask & m == *m { fuzzy::score(w, name) } else { 0 };
            in_name |= s > 0;
            if s == 0 {
                s = in_path.get(k).copied().unwrap_or(0);
            }
            if s == 0 {
                sum = 0;
                break;
            }
            sum += s;
        }
        if sum > 0 && in_name {
            let days = ((now - r.modified as f32) / 86400.0).max(0.0);
            out.push((sum / words.len() as i32 + (80.0 / (1.0 + days / 14.0)) as i32, r.modified, d, i));
        }
    }
    if out.len() > 4096.max(limit * 4) {
        keep(&mut out, limit);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::mpsc;

    fn ready(i: &Arc<Index>) {
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        i.scan_all(move || tx.lock().unwrap().send(()).unwrap());
        rx.recv().unwrap();
    }

    fn temp(name: &str) -> String {
        let p = std::env::temp_dir().join(format!("lucarne-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p.canonicalize().unwrap().to_str().unwrap().into()
    }

    #[test]
    fn scans_skips_and_follows_changes() {
        let base = temp("scan");
        for d in ["2024/node_modules", "app.app/Contents", "crate/target/debug", ".cache", "boucle"] {
            fs::create_dir_all(format!("{base}/{d}")).unwrap();
        }
        for f in ["2024/Facture été.pdf", "2024/node_modules/facture.js", "app.app/Contents/facture", "crate/Cargo.toml", "crate/target/debug/facture", ".cache/facture"] {
            fs::write(format!("{base}/{f}"), "x").unwrap();
        }
        std::os::unix::fs::symlink(&base, format!("{base}/boucle/retour")).unwrap();
        let i = Index::new(vec![base.clone()], String::new());
        ready(&i);
        let paths = |q: &str| i.search(q, 9, Kind::Any).into_iter().map(|h| h.path).collect::<Vec<_>>();
        assert_eq!(paths("facture ete"), [format!("{base}/2024/Facture été.pdf")]);
        assert_eq!(paths("facture"), [format!("{base}/2024/Facture été.pdf")]);
        assert_eq!(paths("2024 facture").len(), 1);
        let n = i.count();

        fs::create_dir_all(format!("{base}/neuf/sous")).unwrap();
        fs::write(format!("{base}/neuf/sous/contrat.txt"), "x").unwrap();
        fs::remove_dir_all(format!("{base}/2024")).unwrap();
        i.changed(&[format!("{base}/")]);
        assert_eq!((paths("contrat").len(), paths("facture").len()), (1, 0));
        assert_eq!(i.count(), n + 1); // -2024 -facture +neuf +sous +contrat
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn large_folder_needs_several_reads() {
        let base = temp("large");
        for k in 0..5000 {
            fs::write(format!("{base}/un nom de fichier assez long pour remplir le tampon {k}.txt"), "").unwrap();
        }
        let i = Index::new(vec![base.clone()], String::new());
        ready(&i);
        assert_eq!(i.count(), 5000);
        assert!(i.search("tampon 4999", 1, Kind::Any)[0].path.ends_with("tampon 4999.txt"));
        assert_eq!(i.search("nom", 25, Kind::Any).len(), 25);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn odd_queries_do_not_panic() {
        let base = temp("odd");
        fs::write(format!("{base}/a b c d e f g h i j k.txt"), "").unwrap();
        let i = Index::new(vec![base.clone(), "/nexiste/pas".into()], String::new());
        ready(&i);
        for q in ["", "  ", "a b c d e f g h i j k", "\u{301}", "é\0x", &"z".repeat(10_000)] {
            i.search(q, 5, Kind::Any);
        }
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn filters_by_kind() {
        let base = temp("kind");
        fs::create_dir_all(format!("{base}/plage")).unwrap();
        for f in ["plage.JPG", "plage.pdf", "plage.rs", "plage"] {
            let p = if f == "plage" { format!("{base}/plage/note.txt") } else { format!("{base}/{f}") };
            fs::write(p, "").unwrap();
        }
        let i = Index::new(vec![base.clone()], String::new());
        ready(&i);
        let names = |q: &str, k| {
            let mut v: Vec<_> = i.search(q, 9, k).into_iter().map(|h| h.path[base.len() + 1..].to_string()).collect();
            v.sort();
            v
        };
        assert_eq!(names("plage", Kind::Image), ["plage.JPG"]);
        assert_eq!(names("plage", Kind::Document), ["plage.pdf"]);
        assert_eq!(names("plage", Kind::Folder), ["plage"]);
        assert_eq!(names("", Kind::Document), ["plage.pdf", "plage/note.txt"]);
        assert!(names("", Kind::Any).is_empty());
        fs::remove_dir_all(&base).unwrap();
    }
}
