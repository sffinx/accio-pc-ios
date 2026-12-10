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

#endif
