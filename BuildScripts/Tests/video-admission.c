// À lier à la bibliothèque du moteur épinglé, sur la plateforme du test.
#include <punktfunk_core.h>
#include <assert.h>
#include <stdio.h>

static void verifier(AuAdmission *etat, uint32_t index, uint32_t perte, uint32_t flags,
                     bool retenir, bool demander) {
    bool retenue = !retenir, cle = !demander;
    assert(punktfunk_au_admission_note(etat, index, perte, flags, true, PUNKTFUNK_CONCEALED_NONE,
                                       &retenue, &cle) == PUNKTFUNK_STATUS_OK);
    assert(retenue == retenir && cle == demander);
}

int main(void) {
    AuAdmission *etat = punktfunk_au_admission_new();
    // Deux pertes rapprochées. Le journal ancien ne dit pas où se situaient
    // les ancres. Tester séparément la reprise par IDR et par ancre RFI.
    for (unsigned i = 0; i < 8; ++i) verifier(etat, i, 0, i == 0 ? PUNKTFUNK_FLAG_SOF : 0, false, false);
    for (unsigned i = 12; i < 34; ++i) verifier(etat, i, i == 12 ? 4 : 0, 0, true, false);
    verifier(etat, 34, 0, PUNKTFUNK_FLAG_SOF, false, false);
    for (unsigned i = 35; i < 70; ++i) verifier(etat, i, 0, 0, false, false);
    verifier(etat, 75, 5, 0, true, false);
    verifier(etat, 76, 0, PUNKTFUNK_USER_FLAG_RECOVERY_ANCHOR, false, false);
    verifier(etat, 77, 0, 0, false, false);
    verifier(etat, 82, 4, PUNKTFUNK_USER_FLAG_RECOVERY_POINT, true, true);
    verifier(etat, 83, 0, PUNKTFUNK_FLAG_SOF, false, false);
    verifier(etat, 90, 6, PUNKTFUNK_USER_FLAG_RECOVERY_ANCHOR, false, false);
    verifier(etat, 95, 4, PUNKTFUNK_FLAG_SOF, false, false);
    punktfunk_au_admission_free(etat);
    puts("Admission stricte validée avec pertes, ancre, rafraîchissement progressif et image clé.");
}
