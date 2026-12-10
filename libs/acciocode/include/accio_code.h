// Association d'Accio PC (bibliothèque Rust libs/acciocode, côté appli) : clé de l'association v3
// et du code manuel, preuves. L'échange ACCIOCODE2 passe par le canal TLS hybride (BureauServices.m).
// Format : docs/collage.md du compagnon, « Code manuel d'association » et « Première association native ».

#ifndef ACCIO_CODE_H
#define ACCIO_CODE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Saisie → code de 12 caractères + zéro final dans sortie (13 octets). Faux si le code ne va pas :
// majuscules, espaces et tirets retirés, alphabet ABCDEFGHJKLMNPQRSTUVWXYZ23456789.
bool accio_code_normaliser(const char *saisie, char *sortie);
// Clé tirée par Argon2id (64 Mio, une fraction de seconde : hors du fil principal) d'un texte
// (longueur octets) et de 16 octets de sel : secret du QR code et 16 premiers octets de
// l'empreinte du PC (association v3), ou code manuel et sel envoyé par le PC (ACCIOCODE2).
bool accio_association_cle(const uint8_t *secret, size_t longueur, const uint8_t *empreinte, uint8_t *cle);
// Nom de la demande d'appairage au moteur : 16 caractères et un zéro final (17 octets).
bool accio_association_nom(const uint8_t *cle, char *nom);
// Preuve de role ('A' appli, 'P' PC) sur l'exportateur TLS de 32 octets : 32 octets.
bool accio_association_preuve(const uint8_t *cle, uint8_t role, const uint8_t *exportateur, uint8_t *preuve);
// Vrai si preuve (32 octets) est celle de role sur cet exportateur (temps constant).
bool accio_association_verifier(const uint8_t *cle, uint8_t role, const uint8_t *exportateur, const uint8_t *preuve);

// Phrase de secours (BIP-39, liste française) et clé de propriétaire (docs/collage.md du
// compagnon, « Clé de propriétaire »). Les 12 mots de l'entropie (16 octets), séparés par une
// espace, en UTF-8 aux accents décomposés, zéro final compris dans max (256 suffisent).
bool accio_phrase_mots(const uint8_t *entropie, char *sortie, size_t max);
// Phrase tapée → entropie (16 octets) : 12 mots entiers ou leurs 4 premières lettres, accents et
// majuscules libres. Faux si un mot est inconnu ou ambigu, ou si la somme de contrôle est fausse.
bool accio_phrase_entropie(const char *saisie, uint8_t *entropie);
// Au plus nombre mots de la liste qui commencent par debut (sans accents), séparés par '\n'.
bool accio_phrase_suggestions(const char *debut, size_t nombre, char *sortie, size_t max);
// Graine ML-DSA-87 (32 octets) de la clé de propriétaire : HKDF-SHA-256 de l'entropie.
bool accio_proprietaire_graine(const uint8_t *entropie, uint8_t *graine);
// Nom de la demande d'accès d'un téléphone admis par la clé (empreinte de son certificat, 32
// octets) : 16 caractères et un zéro final (17 octets).
bool accio_proprietaire_nom_demande(const uint8_t *empreinte, char *nom);

#endif
