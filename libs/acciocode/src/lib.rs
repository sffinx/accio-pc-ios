//! Association d'Accio PC, côté appli.
//!
//! - [`association`] : clé de l'association v3, tirée par Argon2id du secret du QR code ou du
//!   code manuel, nom de la demande d'appairage, preuves HMAC-SHA-256 (format du compagnon,
//!   `docs/collage.md`, « Première association native » et « Code manuel d'association »).
//! - [`phrase`] : phrase de secours de 12 mots (BIP-39, liste française), graine de la clé de
//!   propriétaire, nom de la demande d'accès d'un téléphone admis par elle.
//! - [`normaliser`] : le code manuel de 12 caractères (`ABCD-EFGH-JKLM`) tel que l'utilisateur
//!   le tape. L'échange `ACCIOCODE2` lui-même passe par le canal TLS hybride de l'appli
//!   (OpenSSL, `BureauServices.m`) ; la clé du code vient de [`association`], salée par le PC.
//!
//! Aucune cryptographie maison : `argon2`, `hmac` et `sha2` de RustCrypto, les mêmes primitives
//! que le PC. Plus de SPAKE2 ni d'échange en clair.
//!
//! Interface C pour l'appli : `include/accio_code.h`.

pub mod association;
pub mod phrase;

use std::ffi::{c_char, CStr};

/// Caractères du code : ni 0, ni O, ni 1, ni I
pub const ALPHABET: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

/// Longueur du code, sans les tirets
pub const LONGUEUR: usize = 12;

/// Code saisi → 12 caractères de l'alphabet : majuscules, espaces et tirets retirés
pub fn normaliser(saisie: &str) -> Option<String> {
    let code: String = saisie
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .map(|c| c.to_ascii_uppercase())
        .collect();
    (code.len() == LONGUEUR && code.bytes().all(|o| ALPHABET.contains(&o))).then_some(code)
}

// Interface C (include/accio_code.h)

unsafe fn texte<'a>(c: *const c_char) -> Option<&'a str> {
    if c.is_null() {
        return None;
    }
    // SAFETY : chaîne C terminée par un zéro, fournie par l'appelant
    unsafe { CStr::from_ptr(c) }.to_str().ok()
}

/// Code saisi → 12 caractères + zéro final dans `sortie` (13 octets). Faux si le code ne va pas.
///
/// # Safety
/// `saisie` : chaîne C terminée par un zéro ; `sortie` : 13 octets au moins.
#[no_mangle]
pub unsafe extern "C" fn accio_code_normaliser(saisie: *const c_char, sortie: *mut c_char) -> bool {
    let Some(code) = (unsafe { texte(saisie) }).and_then(normaliser) else {
        return false;
    };
    if sortie.is_null() {
        return false;
    }
    // SAFETY : `sortie` a 13 octets (contrat de l'en-tête) ; le code est en ASCII
    unsafe {
        std::ptr::copy_nonoverlapping(code.as_ptr(), sortie.cast::<u8>(), LONGUEUR);
        *sortie.add(LONGUEUR) = 0;
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalisation_comme_le_pc() {
        assert_eq!(normaliser(" abcd-efgh jkLM "), Some("ABCDEFGHJKLM".into()));
        for faux in [
            "ABCD-EFGH-JKL0",
            "ABCD-EFGH-JKLO",
            "ABCD-EFGH-JKL1",
            "ABCD-EFGH-JKLI",
            "ABCD-EFGH-JKL",
            "ABCD-EFGH-JKLMN",
            "ABCD-EFGH-JKLÉ",
        ] {
            assert_eq!(normaliser(faux), None, "{faux}");
        }
    }

    #[test]
    fn interface_c() {
        let mut sortie = [0 as c_char; 13];
        let saisie = c"abcd efgh-jklm";
        assert!(unsafe { accio_code_normaliser(saisie.as_ptr(), sortie.as_mut_ptr()) });
        let code = unsafe { CStr::from_ptr(sortie.as_ptr()) };
        assert_eq!(code.to_str().expect("ASCII"), "ABCDEFGHJKLM");
        assert!(!unsafe { accio_code_normaliser(c"ABCD".as_ptr(), sortie.as_mut_ptr()) });
    }
}
