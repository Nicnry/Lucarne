//! Recherche floue sur des octets UTF-8 normalisés (minuscules, sans accents).
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

pub fn fold_into(s: &str, out: &mut Vec<u8>) {
    if s.is_ascii() {
        out.extend(s.bytes().map(|b| b.to_ascii_lowercase()));
        return;
    }
    let mut buf = [0u8; 4];
    for c in s.nfd().filter(|c| !is_combining_mark(*c)).flat_map(char::to_lowercase) {
        out.extend_from_slice(c.encode_utf8(&mut buf).as_bytes());
    }
}

pub fn fold(s: &str) -> Vec<u8> {
    let mut v = Vec::with_capacity(s.len());
    fold_into(s, &mut v);
    v
}

/// Un bit par lettre ou chiffre : écarte presque tous les candidats sans les parcourir.
pub fn mask(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0, |m, &b| {
        m | 1u64 << match b {
            b'a'..=b'z' => b - b'a',
            b'0'..=b'9' => b - b'0' + 26,
            _ => 36 + b % 28,
        }
    })
}

#[inline(always)]
fn alnum(b: u8) -> bool {
    b.is_ascii_lowercase() || b.is_ascii_digit() || b >= 128
}

#[inline(always)]
fn boundary(t: &[u8], i: usize) -> bool {
    i == 0 || !alnum(t[i - 1])
}

/// 0 = pas de correspondance, 1000 = identique.
pub fn score(q: &[u8], t: &[u8]) -> i32 {
    let (n, m) = (q.len(), t.len());
    if n == 0 || n > m {
        return 0;
    }
    let penalty = (m - n).min(60) as i32;

    let mut best = 0;
    for i in 0..=m - n {
        if t[i] == q[0] && t[i..i + n] == *q {
            if i == 0 {
                return if n == m { 1000 } else { 900 - penalty };
            }
            if boundary(t, i) {
                return 800 - penalty;
            }
            best = 560 - penalty;
        }
    }
    if best > 0 || n < 2 {
        return best;
    }

    // Initiales consécutives : « vsc » → Visual Studio Code.
    let mut matched = 0;
    for i in 0..m {
        if matched == n {
            break;
        }
        if alnum(t[i]) && boundary(t, i) {
            if t[i] == q[matched] {
                matched += 1;
            } else if matched > 0 {
                break;
            }
        }
    }
    if matched == n {
        return 720 - penalty / 2;
    }

    // Abréviation : chaque saut doit tomber sur un début de mot (« vscode »), sauf de rares
    // lettres oubliées (« safri »). Des lettres simplement éparpillées ne suffisent pas.
    // Trop courte, une saisie se retrouverait dans n'importe quel long nom.
    if n < 4 {
        return 0;
    }
    let budget = (n / 4).min(2);
    for start in 0..=m - n {
        if t[start] != q[0] || !boundary(t, start) {
            continue;
        }
        let (mut qi, mut ti, mut jumps, mut missed) = (1, start + 1, 0, 0);
        while qi < n && ti < m {
            if t[ti] == q[qi] {
                qi += 1;
                ti += 1;
            } else if missed < budget && alnum(t[ti]) && t.get(ti + 1) == Some(&q[qi]) {
                missed += 1;
                ti += 1;
            } else if let Some(k) = (ti..m).find(|&k| t[k] == q[qi] && boundary(t, k)) {
                jumps += 1;
                ti = k;
            } else {
                break;
            }
        }
        if qi == n {
            best = best.max(480 - missed as i32 * 50 - jumps * 15 - penalty / 3);
        }
    }
    best
}

/// Requête complète contre un nom : tous les mots doivent correspondre, dans n'importe quel ordre.
pub fn score_query(query: &str, name: &str) -> i32 {
    let (q, t) = (fold(query.trim()), fold(name));
    let best = score(&q, &t);
    let words: Vec<&[u8]> = q.split(|b| b.is_ascii_whitespace()).filter(|w| !w.is_empty()).collect();
    if words.len() < 2 {
        return best;
    }
    let mut sum = 0;
    for w in &words {
        match score(w, &t) {
            0 => return best,
            s => sum += s,
        }
    }
    best.max(sum / words.len() as i32 - 40)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ranking() {
        let s = score_query;
        assert_eq!(s("safari", "Safari"), 1000);
        assert!(s("reglages", "Réglages Système") > 800);
        assert!(s("reglages", "Re\u{301}glages") > 800); // noms décomposés, fréquents sur macOS
        assert!(s("vsc", "Visual Studio Code") > 600);
        assert!(s("code", "Visual Studio Code") > s("code", "Barcodes"));
        assert!(s("code studio", "Visual Studio Code") > 0);
        assert!(s("vscode", "Visual Studio Code") > 400 && s("safri", "Safari") > 400 && s("chrme", "Google Chrome") > 400);
        // Lettres éparpillées dans un nom sans rapport.
        assert_eq!((s("saf", "SearchFilter.swift"), s("saf", "Sables dorés, film"), s("note", "Nouvel hôtel")), (0, 0, 0));
        assert_eq!((s("xyz", "Safari"), s("", "Safari"), s("safari", "")), (0, 0, 0));
    }

    #[test]
    fn mask_never_rejects_a_match() {
        for (q, t) in [("fact", "facture été"), ("2024", "bilan-2024.pdf"), ("é-", "été-1")] {
            let (q, t) = (fold(q), fold(t));
            assert!(score(&q, &t) > 0 && mask(&t) & mask(&q) == mask(&q));
        }
    }
}
