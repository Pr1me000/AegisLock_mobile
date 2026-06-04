# docs/ — Sommaire

Index de la documentation du repo mobile AegisLock.
Pour l'onboarding rapide d'un agent IA, commence par [`/CLAUDE.md`](../CLAUDE.md) à la racine.

---

## Référence (lecture obligatoire)

| Fichier | Contenu |
|---|---|
| [`architecture.md`](architecture.md) | Vue en 4 couches, carte des modules Flutter + Kotlin, threading, flux runtime |
| [`runbook.md`](runbook.md) | Build, lancer sur device, débugger. Pièges BLE et permissions connus |

## Protocole & design (à la racine)

| Fichier | Contenu |
|---|---|
| [`../DESKTOP_INTERACTIONS.md`](../DESKTOP_INTERACTIONS.md) | Spec complète du protocole BLE : Phase 0 (QR+PIN), Phase 1 (ECIES), Phase 2 (AES-GCM). Source de vérité partagée avec le desktop |
| [`../DESIGN.md`](../DESIGN.md) | Direction artistique : palette, typographie, composants, animations |

## Glossaire

Les termes BLE, ECIES, GATT, Phase 0/1/2, TOKEN, AES-GCM sont définis dans le glossaire du repo desktop :
`/home/prime/desktop/AegisLock/docs/glossary.md`
