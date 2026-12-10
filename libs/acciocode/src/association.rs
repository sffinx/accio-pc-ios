//! Association v3, côté appli : la même dérivation que le compagnon
//! (`securite/src/association.rs`, mêmes vecteurs).
//!
//! Le secret du QR code (ou de la boîte du code manuel) ne circule jamais. On en tire
//! `K = Argon2id(secret, sel = "Accio PC association 3\0" ‖ 16 premiers octets de l'empreinte du
//! PC)` (RFC 9106, 64 Mio, 3 passes, 4 voies), puis par HMAC-SHA-256 le nom de la demande
//! d'appairage au moteur et les preuves de l'appli (`A`) et du PC (`P`) sur l'exportateur TLS du
//! canal hybride. Tout est symétrique : un ordinateur quantique n'y gagne rien d'utile.

use std::ffi::c_char;

use hmac::{Hmac, Mac};
use sha2::Sha256;

/// Octets d'exportateur TLS que lient les preuves
pub const EXPORTATEUR: usize = 32;
/// Octets d'une preuve
pub const PREUVE: usize = 32;
/// Caractères du nom de la demande (80 bits en base 32)
pub const NOM: usize = 16;

const SEL: &[u8] = b"Accio PC association 3\0";
const CONTEXTE_NOM: &[u8] = b"Accio PC association 3 nom";
const CONTEXTE_PREUVE: &[u8] = b"Accio PC association 3 preuve\0";
const BASE32: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

/// Clé d'association, effacée à la fin de sa vie
pub struct Cle([u8; 32]);

impl Drop for Cle {
    fn drop(&mut self) {
        self.0.fill(0);
        std::hint::black_box(&self.0);
    }
}

impl Cle {
    /// `secret` : texte du QR code ou de la boîte ; `empreinte` : au moins les 16 premiers octets
    /// du SHA-256 du certificat du moteur
    pub fn deriver(secret: &[u8], empreinte: &[u8]) -> Option<Self> {
        if secret.is_empty() || empreinte.len() < 16 {
            return None;
        }
        let params = argon2::Params::new(64 * 1024, 3, 4, Some(32)).ok()?;
        let argon =
            argon2::Argon2::new(argon2::Algorithm::Argon2id, argon2::Version::V0x13, params);
        let mut sel = SEL.to_vec();
        sel.extend_from_slice(&empreinte[..16]);
        let mut cle = Cle([0u8; 32]);
        argon.hash_password_into(secret, &sel, &mut cle.0).ok()?;
        Some(cle)
    }

    pub fn depuis(octets: [u8; 32]) -> Self {
        Cle(octets)
    }

    pub fn octets(&self) -> &[u8; 32] {
        &self.0
    }

    fn mac(&self) -> Hmac<Sha256> {
        // HMAC accepte toute longueur de clé : jamais d'erreur ici
        match <Hmac<Sha256> as Mac>::new_from_slice(&self.0) {
            Ok(m) => m,
            Err(_) => unreachable!("HMAC-SHA-256 accepte une clé de 32 octets"),
        }
    }

    /// Nom de la demande d'appairage : base 32 des 80 premiers bits de `HMAC(K, contexte)`
    pub fn nom(&self) -> String {
        let mut mac = self.mac();
        mac.update(CONTEXTE_NOM);
        let tag = mac.finalize().into_bytes();
        let mut nom = String::with_capacity(NOM);
        let (mut tampon, mut bits) = (0u32, 0u32);
        for &o in &tag[..10] {
            tampon = (tampon << 8) | u32::from(o);
            bits += 8;
            while bits >= 5 {
                bits -= 5;
                nom.push(BASE32[((tampon >> bits) & 31) as usize] as char);
            }
            tampon &= (1 << bits) - 1;
        }
        nom
    }

    fn message(&self, role: u8, exportateur: &[u8; EXPORTATEUR]) -> Hmac<Sha256> {
        let mut mac = self.mac();
        mac.update(CONTEXTE_PREUVE);
        mac.update(&[role]);
        mac.update(exportateur);
        mac
    }

    /// Preuve de `role` (`b'A'` appli, `b'P'` PC) sur la connexion de cet exportateur
    pub fn preuve(&self, role: u8, exportateur: &[u8; EXPORTATEUR]) -> [u8; PREUVE] {
        self.message(role, exportateur)
            .finalize()
            .into_bytes()
            .into()
    }

    /// Vrai si `preuve` est celle de `role` sur cette connexion (comparaison à temps constant)
    pub fn verifier(&self, role: u8, exportateur: &[u8; EXPORTATEUR], preuve: &[u8]) -> bool {
        self.message(role, exportateur).verify_slice(preuve).is_ok()
    }
}

/// Clé d'association (32 octets dans `cle`) tirée de `secret` (`longueur` octets) et des 16
/// premiers octets de l'empreinte du PC. Une fraction de seconde : hors du fil principal.
///
/// # Safety
/// `secret` : `longueur` octets ; `empreinte` : 16 octets ; `cle` : 32 octets.
#[no_mangle]
pub unsafe extern "C" fn accio_association_cle(
    secret: *const u8,
    longueur: usize,
    empreinte: *const u8,
    cle: *mut u8,
) -> bool {
    if secret.is_null() || empreinte.is_null() || cle.is_null() || longueur == 0 || longueur > 256 {
        return false;
    }
    // SAFETY : tailles garanties par l'appelant (contrat de l'en-tête)
    let (secret, empreinte) = unsafe {
        (
            std::slice::from_raw_parts(secret, longueur),
            std::slice::from_raw_parts(empreinte, 16),
        )
    };
    let Some(k) = Cle::deriver(secret, empreinte) else {
        return false;
    };
    // SAFETY : `cle` a 32 octets
    unsafe { std::ptr::copy_nonoverlapping(k.octets().as_ptr(), cle, 32) };
    true
}

/// Lit une clé de 32 octets
///
/// # Safety
/// `cle` : 32 octets lisibles, ou nul.
unsafe fn lire_cle(cle: *const u8) -> Option<Cle> {
    if cle.is_null() {
        return None;
    }
    let mut octets = [0u8; 32];
    // SAFETY : `cle` a 32 octets (contrat de l'en-tête)
    unsafe { std::ptr::copy_nonoverlapping(cle, octets.as_mut_ptr(), 32) };
    Some(Cle::depuis(octets))
}

/// Nom de la demande d'appairage : 16 caractères et un zéro final dans `nom` (17 octets)
///
/// # Safety
/// `cle` : 32 octets ; `nom` : 17 octets.
#[no_mangle]
pub unsafe extern "C" fn accio_association_nom(cle: *const u8, nom: *mut c_char) -> bool {
    let Some(k) = (unsafe { lire_cle(cle) }) else {
        return false;
    };
    if nom.is_null() {
        return false;
    }
    let texte = k.nom();
    // SAFETY : `nom` a 17 octets ; le nom fait 16 caractères ASCII
    unsafe {
        std::ptr::copy_nonoverlapping(texte.as_ptr(), nom.cast::<u8>(), NOM);
        *nom.add(NOM) = 0;
    }
    true
}

/// Preuve de `role` (`'A'` ou `'P'`) sur l'exportateur TLS (32 octets) : 32 octets dans `preuve`
///
/// # Safety
/// `cle` et `exportateur` : 32 octets lisibles ; `preuve` : 32 octets.
#[no_mangle]
pub unsafe extern "C" fn accio_association_preuve(
    cle: *const u8,
    role: u8,
    exportateur: *const u8,
    preuve: *mut u8,
) -> bool {
    let Some(k) = (unsafe { lire_cle(cle) }) else {
        return false;
    };
    if exportateur.is_null() || preuve.is_null() || !matches!(role, b'A' | b'P') {
        return false;
    }
    let mut ex = [0u8; EXPORTATEUR];
    // SAFETY : tailles garanties par l'appelant
    unsafe { std::ptr::copy_nonoverlapping(exportateur, ex.as_mut_ptr(), EXPORTATEUR) };
    let p = k.preuve(role, &ex);
    // SAFETY : `preuve` a 32 octets
    unsafe { std::ptr::copy_nonoverlapping(p.as_ptr(), preuve, PREUVE) };
    true
}

/// Vrai si `preuve` (32 octets) est celle de `role` sur cet exportateur (temps constant)
///
/// # Safety
/// `cle`, `exportateur` et `preuve` : 32 octets lisibles.
#[no_mangle]
pub unsafe extern "C" fn accio_association_verifier(
    cle: *const u8,
    role: u8,
    exportateur: *const u8,
    preuve: *const u8,
) -> bool {
    let Some(k) = (unsafe { lire_cle(cle) }) else {
        return false;
    };
    if exportateur.is_null() || preuve.is_null() || !matches!(role, b'A' | b'P') {
        return false;
    }
    let mut ex = [0u8; EXPORTATEUR];
    // SAFETY : tailles garanties par l'appelant
    let recue = unsafe {
        std::ptr::copy_nonoverlapping(exportateur, ex.as_mut_ptr(), EXPORTATEUR);
        std::slice::from_raw_parts(preuve, PREUVE)
    };
    k.verifier(role, &ex, recue)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(o: &[u8]) -> String {
        o.iter().map(|b| format!("{b:02x}")).collect()
    }

    /// Les vecteurs du compagnon (securite/src/association.rs), recoupés avec OpenSSL 3.5.9
    #[test]
    fn vecteurs_du_compagnon() {
        let k = Cle::deriver(b"0123456789", &[0x11; 16]).unwrap();
        let ex = [0x22; EXPORTATEUR];
        assert_eq!(
            hex(k.octets()),
            "9079ed0c4cede2b123aa244127fc6f545e01c959085a4bc836b1bbbeef24b3c6"
        );
        assert_eq!(
            hex(&k.preuve(b'A', &ex)),
            "d22607984acaa9a0f796f494b15e99f8900db40c572667bc4c20af4e84b0ea2b"
        );
        assert_eq!(
            hex(&k.preuve(b'P', &ex)),
            "42fe0bb1dd20866ea2f5af16d7540b3eadf32864ab5cd4a0822a76d0891d55b1"
        );
        // 07d51a17cf7b428d4fb1 en base 32
        assert_eq!(k.nom(), "A7KRUF6PPNBI2T5R");
        // 32 octets d'empreinte : seuls les 16 premiers salent
        let mut longue = [0x11u8; 32];
        longue[20] = 0;
        assert_eq!(
            Cle::deriver(b"0123456789", &longue).unwrap().octets(),
            k.octets()
        );
    }

    /// Code manuel (`ACCIOCODE2`) : la même clé, salée par les 16 octets aléatoires du PC.
    /// Vecteurs d'OpenSSL 3.5.9, repris dans `src/code_manuel.rs` du compagnon.
    #[test]
    fn vecteurs_du_code_manuel() {
        let k = Cle::deriver(b"ABCDEFGHJKLM", &[0x33; 16]).unwrap();
        let ex = [0x44; EXPORTATEUR];
        assert_eq!(
            hex(k.octets()),
            "be7f0b74792f5ba4c092ada49741de44067899fe711d3f62e03bb1bf98d7142a"
        );
        assert_eq!(
            hex(&k.preuve(b'A', &ex)),
            "9e40f9dde04fba47d2851151e1f0a5bc6fac727088f6f3f7ca95dd16fa53232f"
        );
        assert_eq!(
            hex(&k.preuve(b'P', &ex)),
            "760e044533e61ed92a20a89eb81034a981acd12d6c4397d5ee4c1893fb1ff77c"
        );
    }

    #[test]
    fn interface_c() {
        let mut cle = [0u8; 32];
        let secret = b"ABCDEFGHIJKLMNOP";
        assert!(unsafe {
            accio_association_cle(
                secret.as_ptr(),
                secret.len(),
                [7u8; 16].as_ptr(),
                cle.as_mut_ptr(),
            )
        });
        assert!(!unsafe {
            accio_association_cle(secret.as_ptr(), 0, [7u8; 16].as_ptr(), cle.as_mut_ptr())
        });
        let mut nom = [0 as c_char; 17];
        assert!(unsafe { accio_association_nom(cle.as_ptr(), nom.as_mut_ptr()) });
        assert_eq!(nom[16], 0);
        let ex = [3u8; 32];
        let mut p = [0u8; 32];
        assert!(unsafe {
            accio_association_preuve(cle.as_ptr(), b'A', ex.as_ptr(), p.as_mut_ptr())
        });
        assert!(!unsafe {
            accio_association_preuve(cle.as_ptr(), b'X', ex.as_ptr(), p.as_mut_ptr())
        });
        assert!(unsafe { accio_association_verifier(cle.as_ptr(), b'A', ex.as_ptr(), p.as_ptr()) });
        assert!(!unsafe {
            accio_association_verifier(cle.as_ptr(), b'P', ex.as_ptr(), p.as_ptr())
        });
        p[0] ^= 1;
        assert!(!unsafe {
            accio_association_verifier(cle.as_ptr(), b'A', ex.as_ptr(), p.as_ptr())
        });
    }
}
