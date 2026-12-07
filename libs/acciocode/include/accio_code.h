// Code manuel d'association d'Accio PC (bibliothèque Rust libs/acciocode, côté appli).
// Format de l'échange : docs/collage.md du compagnon, section « Code manuel d'association ».

#ifndef ACCIO_CODE_H
#define ACCIO_CODE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define ACCIO_CODE_RECU 0            // contenu de la boîte du PC (JSON) écrit dans sortie
#define ACCIO_CODE_AUCUN_CODE 1      // ce PC n'a aucune association en cours
#define ACCIO_CODE_FAUX 2            // code faux ; *restants : essais restants sur ce code
#define ACCIO_CODE_ANNULE 3          // trop d'essais : le code est annulé sur le PC
#define ACCIO_CODE_PAS_LE_BON_PC 4   // la boîte ne s'ouvre pas : ce n'est pas le PC du code
#define ACCIO_CODE_RESEAU 5          // connexion impossible, coupée ou trop lente
#define ACCIO_CODE_ILLISIBLE 6       // réponse incomprise
#define ACCIO_CODE_INVALIDE 7        // le code n'a pas 12 caractères de l'alphabet
#define ACCIO_CODE_TAMPON 8          // sortie trop petite

// Saisie → code de 12 caractères + zéro final dans sortie (13 octets). Faux si le code ne va pas :
// majuscules, espaces et tirets retirés, alphabet ABCDEFGHJKLMNPQRSTUVWXYZ23456789.
bool accio_code_normaliser(const char *saisie, char *sortie);

// Échange complet avec le PC : adresse IPv4 ou IPv6 en chiffres, port du canal (port HTTP du
// moteur moins 3). Bloquant : 3 s au plus pour se connecter, delai_ms par étape.
int32_t accio_code_demander(const char *adresse, uint16_t port, const char *code, uint32_t delai_ms,
                            uint8_t *sortie, size_t sortie_max, size_t *sortie_len, uint32_t *restants);

#endif
