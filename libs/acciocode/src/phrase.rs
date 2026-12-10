//! Phrase de secours et clé de propriétaire, côté appli (`securite/src/proprietaire.rs` du
//! compagnon, `docs/collage.md`, « Clé de propriétaire »).
//!
//! - Phrase : encodage BIP-39 (licence MIT) des 16 octets d'entropie, 12 mots de la liste
//!   française officielle (`donnees/bip39-francais.txt`, SHA-256 `ebc3959a…517e59`), somme de
//!   contrôle de 4 bits. Quatre lettres suffisent par mot, sans les accents ni les majuscules.
//! - Graine ML-DSA-87 : `HKDF-SHA-256(sel "Accio PC proprietaire v1", entropie, info
//!   "ML-DSA-87 graine", 32 octets)` (RFC 5869). La clé elle-même vient d'OpenSSL (FIPS 204,
//!   `KeyGen_internal` sur cette graine).
//! - Nom de la demande d'accès d'un téléphone admis par la clé.

use std::ffi::{c_char, CStr};

use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

/// Entropie de la clé de propriétaire
pub const ENTROPIE: usize = 16;
/// Nombre de mots de la phrase
pub const MOTS: usize = 12;

const LISTE: &str = include_str!("donnees/bip39-francais.txt");

fn liste() -> impl Iterator<Item = &'static str> {
    LISTE.lines()
}

fn mot(i: usize) -> Option<&'static str> {
    liste().nth(i)
}

/// Lettre de base d'un caractère, minuscule, sans accent ; `None` pour une marque combinante
fn base(c: char) -> Option<char> {
    if ('\u{300}'..='\u{36f}').contains(&c) {
        return None;
    }
    let c = c.to_lowercase().next().unwrap_or(c);
    Some(match c {
        'à' | 'â' | 'ä' | 'á' => 'a',
        'ç' => 'c',
        'é' | 'è' | 'ê' | 'ë' => 'e',
        'î' | 'ï' | 'í' => 'i',
        'ô' | 'ö' | 'ó' => 'o',
        'ù' | 'û' | 'ü' | 'ú' => 'u',
        'ÿ' => 'y',
        autre => autre,
    })
}

fn simple(texte: &str) -> String {
    texte.chars().filter_map(base).collect()
}

/// Indice du mot tapé : le mot entier, ou au moins ses quatre premières lettres, sans accents
fn indice(tape: &str) -> Option<usize> {
    let t = simple(tape);
    if t.chars().count() < 4 && !liste().any(|m| simple(m) == t) {
        return None;
    }
    let mut trouves = liste()
        .enumerate()
        .filter(|(_, m)| simple(m) == t || (t.chars().count() >= 4 && simple(m).starts_with(&t)));
    let (i, _) = trouves.next()?;
    trouves.next().is_none().then_some(i)
}

/// Les 12 mots de l'entropie, séparés par une espace (UTF-8, accents décomposés)
pub fn mots(entropie: &[u8; ENTROPIE]) -> Option<String> {
    // 132 bits : l'entropie, puis les 4 premiers bits de son SHA-256
    let mut octets = entropie.to_vec();
    octets.push(Sha256::digest(entropie)[0] & 0xf0);
    let bit = |n: usize| usize::from(octets[n / 8] >> (7 - n % 8) & 1);
    let mut sortie = Vec::with_capacity(MOTS);
    for i in 0..MOTS {
        let indice = (0..11).fold(0, |v, k| v << 1 | bit(11 * i + k));
        sortie.push(mot(indice)?);
    }
    Some(sortie.join(" "))
}

/// L'entropie d'une phrase tapée : 12 mots séparés par des espaces, entiers ou réduits à leurs
/// quatre premières lettres, accents et majuscules libres ; somme de contrôle vérifiée.
pub fn entropie(saisie: &str) -> Option<[u8; ENTROPIE]> {
    let indices: Vec<usize> = saisie
        .split(|c: char| c.is_whitespace() || c == ',' || c == '-')
        .filter(|m| !m.is_empty())
        .map(indice)
        .collect::<Option<_>>()?;
    if indices.len() != MOTS {
        return None;
    }
    let mut octets = [0u8; ENTROPIE + 1];
    for (i, indice) in indices.iter().enumerate() {
        for k in 0..11 {
            if indice >> (10 - k) & 1 == 1 {
                let n = 11 * i + k;
                octets[n / 8] |= 0x80 >> (n % 8);
            }
        }
    }
    let mut entropie = [0u8; ENTROPIE];
    entropie.copy_from_slice(&octets[..ENTROPIE]);
    (Sha256::digest(entropie)[0] & 0xf0 == octets[ENTROPIE]).then_some(entropie)
}

/// Mots de la liste qui commencent par `debut` (sans accents), au plus `max`
pub fn suggestions(debut: &str, max: usize) -> Vec<&'static str> {
    let d = simple(debut);
    if d.is_empty() {
        return Vec::new();
    }
    liste()
        .filter(|m| simple(m).starts_with(&d))
        .take(max)
        .collect()
}

fn hmac(cle: &[u8], morceaux: &[&[u8]]) -> [u8; 32] {
    // HMAC accepte toute longueur de clé : jamais d'erreur ici
    let mut m = match <Hmac<Sha256> as Mac>::new_from_slice(cle) {
        Ok(m) => m,
        Err(_) => unreachable!("HMAC-SHA-256 accepte toute clé"),
    };
    for x in morceaux {
        m.update(x);
    }
    m.finalize().into_bytes().into()
}

/// Graine ML-DSA-87 de la clé de propriétaire (HKDF-SHA-256, une seule sortie de 32 octets)
pub fn graine(entropie: &[u8; ENTROPIE]) -> [u8; 32] {
    let prk = hmac(b"Accio PC proprietaire v1", &[entropie]);
    hmac(&prk, &[b"ML-DSA-87 graine", &[1]])
}

/// Nom de la demande d'accès au moteur d'un téléphone admis par la clé de propriétaire
pub fn nom_demande(empreinte_appareil: &[u8; 32]) -> String {
    const BASE32: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let h = Sha256::new()
        .chain_update(b"Accio PC proprietaire v1 nom\0")
        .chain_update(empreinte_appareil)
        .finalize();
    let mut nom = String::with_capacity(16);
    let (mut tampon, mut bits) = (0u32, 0u32);
    for &o in &h[..10] {
        tampon = (tampon << 8) | u32::from(o);
        bits += 8;
        while bits >= 5 {
            bits -= 5;
            nom.push(char::from(BASE32[((tampon >> bits) & 31) as usize]));
        }
        tampon &= (1 << bits) - 1;
    }
    nom
}

// Interface C (include/accio_code.h)

unsafe fn ecrire(texte: &str, sortie: *mut c_char, max: usize) -> bool {
    if sortie.is_null() || texte.len() + 1 > max {
        return false;
    }
    // SAFETY : `sortie` a `max` octets (contrat de l'en-tête) ; texte.len() + 1 <= max
    unsafe {
        std::ptr::copy_nonoverlapping(texte.as_ptr(), sortie.cast::<u8>(), texte.len());
        *sortie.add(texte.len()) = 0;
    }
    true
}

unsafe fn octets<'a, const N: usize>(p: *const u8) -> Option<&'a [u8; N]> {
    // SAFETY : N octets lisibles (contrat de l'en-tête)
    (!p.is_null()).then(|| unsafe { &*p.cast::<[u8; N]>() })
}

/// # Safety
/// `entropie` : 16 octets ; `sortie` : `max` octets.
#[no_mangle]
pub unsafe extern "C" fn accio_phrase_mots(
    entropie: *const u8,
    sortie: *mut c_char,
    max: usize,
) -> bool {
    match (unsafe { octets::<ENTROPIE>(entropie) }).and_then(mots) {
        Some(m) => unsafe { ecrire(&m, sortie, max) },
        None => false,
    }
}

/// # Safety
/// `saisie` : chaîne C (UTF-8) terminée par un zéro ; `entropie` : 16 octets.
#[no_mangle]
pub unsafe extern "C" fn accio_phrase_entropie(saisie: *const c_char, entropie: *mut u8) -> bool {
    if saisie.is_null() || entropie.is_null() {
        return false;
    }
    // SAFETY : chaîne C terminée par un zéro (contrat de l'en-tête)
    let Ok(texte) = unsafe { CStr::from_ptr(saisie) }.to_str() else {
        return false;
    };
    let Some(e) = self::entropie(texte) else {
        return false;
    };
    // SAFETY : `entropie` a 16 octets (contrat de l'en-tête)
    unsafe { std::ptr::copy_nonoverlapping(e.as_ptr(), entropie, ENTROPIE) };
    true
}

/// # Safety
/// `debut` : chaîne C (UTF-8) terminée par un zéro ; `sortie` : `max` octets.
#[no_mangle]
pub unsafe extern "C" fn accio_phrase_suggestions(
    debut: *const c_char,
    nombre: usize,
    sortie: *mut c_char,
    max: usize,
) -> bool {
    if debut.is_null() {
        return false;
    }
    // SAFETY : chaîne C terminée par un zéro (contrat de l'en-tête)
    let Ok(texte) = unsafe { CStr::from_ptr(debut) }.to_str() else {
        return false;
    };
    unsafe { ecrire(&suggestions(texte, nombre).join("\n"), sortie, max) }
}

/// # Safety
/// `entropie` : 16 octets ; `graine` : 32 octets.
#[no_mangle]
pub unsafe extern "C" fn accio_proprietaire_graine(entropie: *const u8, graine: *mut u8) -> bool {
    let Some(e) = (unsafe { octets::<ENTROPIE>(entropie) }) else {
        return false;
    };
    if graine.is_null() {
        return false;
    }
    let g = self::graine(e);
    // SAFETY : `graine` a 32 octets (contrat de l'en-tête)
    unsafe { std::ptr::copy_nonoverlapping(g.as_ptr(), graine, 32) };
    true
}

/// # Safety
/// `empreinte` : 32 octets ; `nom` : 17 octets.
#[no_mangle]
pub unsafe extern "C" fn accio_proprietaire_nom_demande(
    empreinte: *const u8,
    nom: *mut c_char,
) -> bool {
    match unsafe { octets::<32>(empreinte) } {
        Some(e) => unsafe { ecrire(&nom_demande(e), nom, 17) },
        None => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(o: &[u8]) -> String {
        o.iter().map(|b| format!("{b:02x}")).collect()
    }

    fn sans_accents(m: &str) -> String {
        simple(m)
    }

    #[test]
    fn liste_officielle() {
        assert_eq!(liste().count(), 2048);
        assert_eq!(mot(0), Some("abaisser"));
        assert_eq!(
            hex(&Sha256::digest(LISTE.as_bytes())),
            "ebc3959ab7801a1df6bac4fa7d970652f1df76b683cd2f4003c941c63d517e59"
        );
        // Quatre lettres sans accents distinguent chaque mot
        let mut prefixes: Vec<String> = liste()
            .map(|m| simple(m).chars().take(4).collect())
            .collect();
        prefixes.sort();
        prefixes.dedup();
        assert_eq!(prefixes.len(), 2048);
    }

    /// Vecteurs officiels de BIP-39 (indices de « legal winner thank year… » et « letter advice
    /// cage absurd… »), sur la liste française
    #[test]
    fn vecteurs_bip39() {
        let m = mots(&[0x7f; 16]).unwrap();
        assert_eq!(
            m.split(' ').map(sans_accents).collect::<Vec<_>>().join(" "),
            "implorer visage sonnette voyage veloce pourpre volaille tribunal implorer visage sonnette voyelle"
        );
        let m = mots(&[0x80; 16]).unwrap();
        assert_eq!(
            m.split(' ').map(sans_accents).collect::<Vec<_>>().join(" "),
            "indexer acompte bolide abrasif agreable dedale abusif appuyer indexer acompte bolide abolir"
        );
        let e: [u8; 16] = std::array::from_fn(|i| i as u8);
        assert_eq!(
            mots(&e).unwrap().split(' ').map(sans_accents).collect::<Vec<_>>().join(" "),
            "abaisser agreable inductif agreable eligible achat bolide boucle amateur exister derober bloquer"
        );
    }

    #[test]
    fn saisie_libre_et_somme_de_controle() {
        for e in [
            [0x7f; 16],
            [0x80; 16],
            [0; 16],
            [0xff; 16],
            std::array::from_fn(|i| (i * 37) as u8),
        ] {
            let m = mots(&e).unwrap();
            assert_eq!(entropie(&m), Some(e));
            let quatre: Vec<String> = m
                .split(' ')
                .map(|x| simple(x).chars().take(4).collect())
                .collect();
            assert_eq!(entropie(&quatre.join(" ").to_uppercase()), Some(e));
        }
        // Accents précomposés, tapés au clavier
        let e: [u8; 16] = std::array::from_fn(|i| i as u8);
        assert_eq!(
            entropie("abaisser agréable inductif AGRÉABLE éligible achat bolide boucle amateur exister dérober bloquer"),
            Some(e)
        );
        // Dernier mot changé : somme fausse ; 11 mots ; mot inconnu ; trois lettres
        let somme_fausse = mot(indice("bloquer").unwrap() ^ 1).unwrap();
        assert_eq!(
            entropie(&format!(
                "abaisser agreable inductif agreable eligible achat bolide boucle amateur exister derober {somme_fausse}"
            )),
            None
        );
        assert_eq!(entropie("abaisser agreable inductif agreable eligible achat bolide boucle amateur exister derober"), None);
        assert_eq!(entropie("abaisser agreable inductif agreable eligible achat bolide boucle amateur exister derober zzzz"), None);
        assert_eq!(entropie("aba agreable inductif agreable eligible achat bolide boucle amateur exister derober bloquer"), None);
    }

    #[test]
    fn suggestions_sans_accents() {
        assert_eq!(suggestions("gaz", 5), vec!["gazelle", "gazon"]);
        assert_eq!(suggestions("gaze", 5), vec!["gazelle"]);
        assert_eq!(suggestions("", 5), Vec::<&str>::new());
        assert_eq!(suggestions("ELIG", 5).len(), 1);
    }

    /// Vecteurs du compagnon (`securite/src/proprietaire.rs`), recoupés avec OpenSSL 3.5.9
    #[test]
    fn vecteurs_du_compagnon() {
        let e: [u8; 16] = std::array::from_fn(|i| i as u8);
        assert_eq!(
            hex(&graine(&e)),
            "034b341c59a8015fdcd63c54a36f09be28b8237f2c29e6e058394a563df0e0e8"
        );
        assert_eq!(nom_demande(&[0x11; 32]), "B2HUCY6YMKDWNXDV");
    }

    #[test]
    fn interface_c() {
        let e: [u8; 16] = std::array::from_fn(|i| i as u8);
        let mut sortie = [0 as c_char; 256];
        assert!(unsafe { accio_phrase_mots(e.as_ptr(), sortie.as_mut_ptr(), sortie.len()) });
        let phrase = unsafe { CStr::from_ptr(sortie.as_ptr()) }.to_owned();
        let mut relue = [0u8; 16];
        assert!(unsafe { accio_phrase_entropie(phrase.as_ptr(), relue.as_mut_ptr()) });
        assert_eq!(relue, e);
        assert!(!unsafe { accio_phrase_mots(e.as_ptr(), sortie.as_mut_ptr(), 10) });
        let mut g = [0u8; 32];
        assert!(unsafe { accio_proprietaire_graine(e.as_ptr(), g.as_mut_ptr()) });
        assert_eq!(g, graine(&e));
        let mut nom = [0 as c_char; 17];
        assert!(unsafe { accio_proprietaire_nom_demande([0x11; 32].as_ptr(), nom.as_mut_ptr()) });
        assert_eq!(
            unsafe { CStr::from_ptr(nom.as_ptr()) }.to_str().unwrap(),
            "B2HUCY6YMKDWNXDV"
        );
        assert!(unsafe {
            accio_phrase_suggestions(c"gaz".as_ptr(), 3, sortie.as_mut_ptr(), sortie.len())
        });
        assert_eq!(
            unsafe { CStr::from_ptr(sortie.as_ptr()) }.to_str().unwrap(),
            "gazelle\ngazon"
        );
    }
}
