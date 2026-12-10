//! Code manuel d'association d'Accio PC, côté appli.
//!
//! Quand l'iPhone ne peut pas lire le QR code, on recopie le code de 12 caractères que le PC
//! affiche à côté (`ABCD-EFGH-JKLM`). L'appli le prouve au PC par un échange de clé par mot de
//! passe (SPAKE2 sur Ed25519, côté A), puis ouvre la boîte que le PC lui renvoie, chiffrée par la
//! clé de l'échange : jeton, empreinte du certificat du moteur, code d'appairage. La suite est
//! celle du QR code.
//!
//! Format : `docs/collage.md` du compagnon, section « Code manuel d'association ». Aucune
//! cryptographie maison : `spake2`, `hmac`, `sha2` et `chacha20poly1305` de RustCrypto, les mêmes
//! primitives que le PC (`spake2` 0.4.0, HMAC-SHA256, ChaCha20-Poly1305 IETF).
//!
//! Interface C pour l'appli : `include/accio_code.h`.

pub mod association;

use std::ffi::{c_char, CStr};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{IpAddr, SocketAddr, TcpStream};
use std::time::Duration;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha2::Sha256;
use spake2::{Ed25519Group, Identity, Password, Spake2};

/// Première ligne d'un échange par code manuel
pub const ENTETE: &str = "ACCIOCODE1";

/// Caractères du code : ni 0, ni O, ni 1, ni I
pub const ALPHABET: &[u8; 32] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

/// Longueur du code, sans les tirets
pub const LONGUEUR: usize = 12;

/// Identités SPAKE2 : l'appli est le côté A, le PC le côté B
const ID_APPLI: &[u8] = b"accio-appli";
const ID_PC: &[u8] = b"accio-pc";

/// Messages dérivés de la clé de l'échange (HMAC-SHA256 avec la clé SPAKE2)
const PREUVE_APPLI: &[u8] = b"accio-code-1 preuve appli";
const CLE_BOITE: &[u8] = b"accio-code-1 boite pc";
const AAD_BOITE: &[u8] = b"accio-code-1";

/// Taille maximale d'une ligne de cet échange (celle du PC)
const LIGNE_MAX: usize = 4096;

/// Nonce et étiquette de ChaCha20-Poly1305
const NONCE: usize = 12;
const ETIQUETTE: usize = 16;

/// Pourquoi l'échange n'a rien donné
#[derive(Debug, PartialEq, Eq)]
pub enum Echec {
    /// Ce PC n'a aucune association en cours (ou le code a déjà servi)
    AucunCode,
    /// Code faux ; il reste `restants` essais sur ce code
    CodeFaux { restants: u32 },
    /// Trop d'essais : le code est annulé sur le PC
    CodeAnnule,
    /// La boîte ne s'ouvre pas : ce n'est pas le PC qui affiche ce code
    PasLeBonPc,
    /// Connexion impossible, coupée ou trop lente
    Reseau(String),
    /// Réponse que l'appli ne comprend pas
    Illisible(String),
    /// Le code saisi n'a pas 12 caractères de l'alphabet
    CodeInvalide,
}

/// Code saisi → code à prouver : majuscules, sans espaces ni tirets. `None` si un caractère
/// n'est pas de l'alphabet ou si la longueur ne va pas. Mêmes règles que le PC.
pub fn normaliser(saisie: &str) -> Option<String> {
    let code: String = saisie
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .map(|c| c.to_ascii_uppercase())
        .collect();
    (code.len() == LONGUEUR && code.bytes().all(|o| ALPHABET.contains(&o))).then_some(code)
}

/// Prouve le code au PC (`code` déjà normalisé) et renvoie le contenu de sa boîte (JSON)
pub fn demander(
    code: &str,
    lecture: &mut impl BufRead,
    ecriture: &mut impl Write,
) -> Result<Vec<u8>, Echec> {
    let (etat, ours) = Spake2::<Ed25519Group>::start_a(
        &Password::new(code.as_bytes()),
        &Identity::new(ID_APPLI),
        &Identity::new(ID_PC),
    );
    let mut debut = format!("{ENTETE}\n").into_bytes();
    debut.extend_from_slice(ligne_json(&json!({"spake2": B64.encode(&ours)})).as_bytes());
    envoyer(ecriture, &debut)?;

    let reponse = lire_json(lecture)?;
    refus(&reponse)?;
    let theirs = champ_base64(&reponse, "spake2")?;
    let cle = etat
        .finish(&theirs)
        .map_err(|e| Echec::Illisible(format!("échange : {e:?}")))?;

    let preuve = hmac_sha256(&cle, PREUVE_APPLI);
    envoyer(
        ecriture,
        ligne_json(&json!({"preuve": B64.encode(preuve)})).as_bytes(),
    )?;

    let reponse = lire_json(lecture)?;
    refus(&reponse)?;
    let boite = champ_base64(&reponse, "boite")?;
    ouvrir(&cle, &boite)
}

/// Échange complet avec le PC à `adresse` (port du canal : port HTTP du moteur moins 3)
pub fn demander_a(
    adresse: SocketAddr,
    saisie: &str,
    connexion: Duration,
    etape: Duration,
) -> Result<Vec<u8>, Echec> {
    let code = normaliser(saisie).ok_or(Echec::CodeInvalide)?;
    let flux = TcpStream::connect_timeout(&adresse, connexion)
        .map_err(|e| Echec::Reseau(format!("connexion : {e}")))?;
    let reglages = flux
        .set_read_timeout(Some(etape))
        .and_then(|()| flux.set_write_timeout(Some(etape)))
        .and_then(|()| flux.set_nodelay(true));
    reglages.map_err(|e| Echec::Reseau(e.to_string()))?;
    let mut lecture = BufReader::new(
        flux.try_clone()
            .map_err(|e| Echec::Reseau(e.to_string()))?,
    );
    let mut ecriture = flux;
    demander(&code, &mut lecture, &mut ecriture)
}

fn refus(reponse: &Value) -> Result<(), Echec> {
    let Some(erreur) = reponse.get("erreur") else {
        return Ok(());
    };
    Err(match erreur.as_str().unwrap_or_default() {
        "aucun_code" => Echec::AucunCode,
        "code_faux" => Echec::CodeFaux {
            restants: reponse
                .get("restants")
                .and_then(Value::as_u64)
                .and_then(|n| u32::try_from(n).ok())
                .unwrap_or(0),
        },
        "code_annule" => Echec::CodeAnnule,
        autre => Echec::Illisible(format!("refus inconnu : {autre}")),
    })
}

fn champ_base64(message: &Value, champ: &str) -> Result<Vec<u8>, Echec> {
    message
        .get(champ)
        .and_then(Value::as_str)
        .and_then(|t| B64.decode(t).ok())
        .ok_or_else(|| Echec::Illisible(format!("« {champ} » attendu")))
}

fn hmac_sha256(cle: &[u8], message: &[u8]) -> [u8; 32] {
    // HMAC accepte une clé de toute longueur : new_from_slice n'échoue pas
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(cle).expect("HMAC : toute clé convient");
    m.update(message);
    m.finalize().into_bytes().into()
}

/// Boîte du PC : nonce (12 octets) ‖ texte chiffré ‖ étiquette (16 octets), ChaCha20-Poly1305
fn ouvrir(cle: &[u8], boite: &[u8]) -> Result<Vec<u8>, Echec> {
    if boite.len() < NONCE + ETIQUETTE {
        return Err(Echec::PasLeBonPc);
    }
    let (nonce, chiffre) = boite.split_at(NONCE);
    let cle_boite = hmac_sha256(cle, CLE_BOITE);
    ChaCha20Poly1305::new(Key::from_slice(&cle_boite))
        .decrypt(
            Nonce::from_slice(nonce),
            Payload {
                msg: chiffre,
                aad: AAD_BOITE,
            },
        )
        .map_err(|_| Echec::PasLeBonPc)
}

fn ligne_json(message: &Value) -> String {
    let mut ligne = message.to_string();
    ligne.push('\n');
    ligne
}

fn envoyer(ecriture: &mut impl Write, octets: &[u8]) -> Result<(), Echec> {
    ecriture
        .write_all(octets)
        .and_then(|()| ecriture.flush())
        .map_err(|e| Echec::Reseau(format!("envoi : {e}")))
}

fn lire_json(lecture: &mut impl BufRead) -> Result<Value, Echec> {
    let mut octets = Vec::new();
    let limite = u64::try_from(LIGNE_MAX).unwrap_or(u64::MAX) + 1;
    let n = lecture
        .take(limite)
        .read_until(b'\n', &mut octets)
        .map_err(|e| Echec::Reseau(format!("réception : {e}")))?;
    if n == 0 || octets.last() != Some(&b'\n') {
        return Err(if octets.len() > LIGNE_MAX {
            Echec::Illisible("ligne trop longue".into())
        } else {
            Echec::Reseau("connexion coupée".into())
        });
    }
    serde_json::from_slice(&octets).map_err(|_| Echec::Illisible("pas du JSON".into()))
}

// Interface C (include/accio_code.h)

/// Contenu de la boîte écrit dans `sortie`
pub const ACCIO_CODE_RECU: i32 = 0;
pub const ACCIO_CODE_AUCUN_CODE: i32 = 1;
pub const ACCIO_CODE_FAUX: i32 = 2;
pub const ACCIO_CODE_ANNULE: i32 = 3;
pub const ACCIO_CODE_PAS_LE_BON_PC: i32 = 4;
pub const ACCIO_CODE_RESEAU: i32 = 5;
pub const ACCIO_CODE_ILLISIBLE: i32 = 6;
pub const ACCIO_CODE_INVALIDE: i32 = 7;
pub const ACCIO_CODE_TAMPON: i32 = 8;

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

/// Échange complet avec le PC (`adresse` : IPv4 ou IPv6 en chiffres, `port` : port du canal).
/// Bloquant : 3 s au plus pour se connecter, `delai_ms` par étape.
///
/// # Safety
/// Chaînes C terminées par un zéro ; `sortie` : `sortie_max` octets ; `sortie_len` et
/// `restants` : adresses valides ou nulles.
#[no_mangle]
pub unsafe extern "C" fn accio_code_demander(
    adresse: *const c_char,
    port: u16,
    code: *const c_char,
    delai_ms: u32,
    sortie: *mut u8,
    sortie_max: usize,
    sortie_len: *mut usize,
    restants: *mut u32,
) -> i32 {
    let ip = unsafe { texte(adresse) }
        .map(|a| a.trim_start_matches('[').trim_end_matches(']'))
        .and_then(|a| a.parse::<IpAddr>().ok());
    let Some(ip) = ip else {
        return ACCIO_CODE_RESEAU;
    };
    let Some(saisie) = (unsafe { texte(code) }) else {
        return ACCIO_CODE_INVALIDE;
    };
    let issue = demander_a(
        SocketAddr::new(ip, port),
        saisie,
        Duration::from_secs(3),
        Duration::from_millis(u64::from(delai_ms.max(1000))),
    );
    match issue {
        Ok(contenu) => {
            if sortie.is_null() || contenu.len() > sortie_max {
                return ACCIO_CODE_TAMPON;
            }
            // SAFETY : `sortie` a `sortie_max` octets, contenu.len() <= sortie_max
            unsafe {
                std::ptr::copy_nonoverlapping(contenu.as_ptr(), sortie, contenu.len());
                if !sortie_len.is_null() {
                    *sortie_len = contenu.len();
                }
            }
            ACCIO_CODE_RECU
        }
        Err(Echec::AucunCode) => ACCIO_CODE_AUCUN_CODE,
        Err(Echec::CodeFaux { restants: n }) => {
            if !restants.is_null() {
                // SAFETY : adresse valide (contrat de l'en-tête)
                unsafe { *restants = n };
            }
            ACCIO_CODE_FAUX
        }
        Err(Echec::CodeAnnule) => ACCIO_CODE_ANNULE,
        Err(Echec::PasLeBonPc) => ACCIO_CODE_PAS_LE_BON_PC,
        Err(Echec::Reseau(_)) => ACCIO_CODE_RESEAU,
        Err(Echec::Illisible(_)) => ACCIO_CODE_ILLISIBLE,
        Err(Echec::CodeInvalide) => ACCIO_CODE_INVALIDE,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    /// PC simulé avec les mêmes primitives. L'essai contre le code du PC lui-même :
    /// `verifier-code-manuel.ps1` (outil de vérification sur le PC).
    fn pc(code: &str, contenu: &[u8], lecture: &mut impl BufRead, ecriture: &mut impl Write) {
        let mut entete = String::new();
        lecture.read_line(&mut entete).expect("entête");
        assert_eq!(entete, "ACCIOCODE1\n");
        let m = lire_json(lecture).expect("message A");
        let theirs = champ_base64(&m, "spake2").expect("spake2");
        let (etat, ours) = Spake2::<Ed25519Group>::start_b(
            &Password::new(code.as_bytes()),
            &Identity::new(ID_APPLI),
            &Identity::new(ID_PC),
        );
        envoyer(
            ecriture,
            ligne_json(&json!({"spake2": B64.encode(&ours)})).as_bytes(),
        )
        .expect("envoi");
        let cle = etat.finish(&theirs).expect("clé");
        let m = lire_json(lecture).expect("preuve");
        let preuve = champ_base64(&m, "preuve").expect("preuve");
        if preuve != hmac_sha256(&cle, PREUVE_APPLI) {
            let refus = json!({"erreur": "code_faux", "restants": 4});
            envoyer(ecriture, ligne_json(&refus).as_bytes()).expect("envoi");
            return;
        }
        let cle_boite = hmac_sha256(&cle, CLE_BOITE);
        let nonce = [9u8; NONCE];
        let chiffre = ChaCha20Poly1305::new(Key::from_slice(&cle_boite))
            .encrypt(
                Nonce::from_slice(&nonce),
                Payload {
                    msg: contenu,
                    aad: AAD_BOITE,
                },
            )
            .expect("chiffrement");
        let mut boite = nonce.to_vec();
        boite.extend_from_slice(&chiffre);
        let reponse = json!({"boite": B64.encode(boite)});
        envoyer(ecriture, ligne_json(&reponse).as_bytes()).expect("envoi");
    }

    fn echange(code_pc: &'static str, saisi: &str) -> Result<Vec<u8>, Echec> {
        let ecoute = TcpListener::bind("127.0.0.1:0").expect("écoute");
        let adresse = ecoute.local_addr().expect("adresse");
        let fil = std::thread::spawn(move || {
            let (s, _) = ecoute.accept().expect("connexion");
            let mut lecture = BufReader::new(s.try_clone().expect("socket"));
            let mut ecriture = s;
            pc(code_pc, b"{\"code\":\"1234\"}", &mut lecture, &mut ecriture);
        });
        let issue = demander_a(adresse, saisi, Duration::from_secs(3), Duration::from_secs(5));
        fil.join().expect("fil");
        issue
    }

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
    fn bon_code() {
        assert_eq!(
            echange("ABCDEFGHJKLM", "abcd-efgh-jklm").expect("accepté"),
            b"{\"code\":\"1234\"}"
        );
    }

    #[test]
    fn code_faux() {
        assert_eq!(
            echange("ABCDEFGHJKLM", "ABCD-EFGH-JKLN"),
            Err(Echec::CodeFaux { restants: 4 })
        );
    }

    #[test]
    fn code_invalide_sans_connexion() {
        let adresse = SocketAddr::from(([127, 0, 0, 1], 9));
        assert_eq!(
            demander_a(adresse, "ABC", Duration::from_secs(1), Duration::from_secs(1)),
            Err(Echec::CodeInvalide)
        );
    }

    #[test]
    fn boite_d_un_autre_pc() {
        let cle = [7u8; 32];
        let cle_boite = hmac_sha256(&cle, CLE_BOITE);
        let nonce = [1u8; NONCE];
        let chiffre = ChaCha20Poly1305::new(Key::from_slice(&cle_boite))
            .encrypt(
                Nonce::from_slice(&nonce),
                Payload {
                    msg: b"contenu",
                    aad: AAD_BOITE,
                },
            )
            .expect("chiffrement");
        let mut boite = nonce.to_vec();
        boite.extend_from_slice(&chiffre);
        assert_eq!(ouvrir(&cle, &boite).expect("ouverte"), b"contenu");
        assert_eq!(ouvrir(&[8u8; 32], &boite), Err(Echec::PasLeBonPc));
        assert_eq!(ouvrir(&cle, &boite[..20]), Err(Echec::PasLeBonPc));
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
