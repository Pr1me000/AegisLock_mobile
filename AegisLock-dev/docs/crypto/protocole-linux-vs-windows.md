# Protocole AegisLock — divergence Linux ↔ Windows

État au 2026-05-21. Ce document **n'est pas une spec à implémenter** : c'est
un point de décision à trancher avant tout développement Windows.

---

## 1. Constat — les deux specs ne décrivent pas le même protocole

| Aspect              | Linux actuel (`appairage-et-chiffrement.md`)          | Windows souhaité (`chiffrement_windows.md`)              |
|---------------------|--------------------------------------------------------|----------------------------------------------------------|
| Parrainage          | PIN 6 chiffres via QR code, payload `{id}:{PIN}` clair | Enrôlement explicite via `EnrollTool` CLI, échange de pubKey |
| Identité téléphone  | `identifier` UTF-8 stable (string)                     | Paire ECDSA P-256 persistante (clé privée en Keystore / Secure Enclave) |
| Auth récurrente     | TOKEN = SHA-256(identifier) → salt HKDF                | Challenge-response ECDSA : PC envoie nonce 32 o, phone signe |
| Canal commandes     | Advertisement BLE non connecté + AES-GCM               | GATT connecté (WRITE/NOTIFY) + ECIES sur le mot de passe |
| Stockage côté PC    | `paired_device.json` (token texte)                     | `pubkey.bin` + `credential.blob` (DPAPI(ECIES(mdp)))     |
| Mot de passe Windows| Non concerné                                           | Chiffré ECIES côté PC, déchiffré à chaque unlock          |

→ Le téléphone aujourd'hui parle un protocole **PIN + AES-GCM advert**.
La spec Windows demande **clé publique persistante + challenge-response GATT**.
Ce sont deux mondes.

---

## 2. Trois options possibles

### Option A — Aligner Windows sur le protocole Linux actuel
- Windows utilise le même flow : parrainage PIN, advertisements AES-GCM,
  bibliothèque WinRT pour le scan.
- Côté téléphone : aucun changement.
- **Bloquant** : sous Windows, déverrouiller depuis l'écran de verrouillage
  requiert qu'un Credential Provider obtienne le mot de passe. Le protocole
  Linux n'a aucun mécanisme pour récupérer/déchiffrer le mot de passe Windows.
  → Inadapté techniquement.

### Option B — Aligner Linux sur le protocole Windows (recommandé)
- Le téléphone génère une **paire ECDSA P-256 persistante** au premier parrainage.
- Phase 0 devient un échange de clé publique signée par le PIN éphémère
  (le PIN sert encore à empêcher un autre téléphone de squatter pendant
  l'enrôlement, mais n'est plus le secret long-terme).
- Phase 1 et Phase 2 deviennent challenge-response ECDSA :
  - PC envoie un nonce.
  - Téléphone signe `nonce || "lock"` ou `nonce || "unlock"`.
  - PC vérifie la signature.
- Côté Linux : `paired_device.json` stocke `pubkey_phone` au lieu d'un token texte.
- Côté Windows : même protocole + ajoute la couche ECIES sur le mot de passe
  Windows (spécifique à l'OS).
- **Avantages** :
  - Vraie authentification (pas juste un secret partagé).
  - Le téléphone n'a plus à mémoriser un `identifier` arbitraire.
  - Compteur anti-replay couvert par le nonce généré par le PC.
  - Plus de risque que TOKEN soit devinable (le défaut #2 de l'audit disparaît).
- **Coût** :
  - Refactor du téléphone (génération + stockage Keystore).
  - Refactor des deux modules `gatt/ecies_server.py` et `ble/ble.py`.

### Option C — Téléphone bilingue
- L'app mobile détecte l'OS du PC et utilise le bon protocole.
- Avantage : Linux ne change pas, Windows obtient ce dont il a besoin.
- Inconvénient : double code path mobile, double surface de bug, deux specs à
  maintenir en parallèle, deux modes de pairing à exposer côté UX phone.
- À éviter sauf si Option B est jugée trop chère.

---

## 3. Recommandation

**Option B**, parce que :

1. Le protocole Linux actuel a déjà été identifié comme faible à plusieurs
   endroits par l'audit (PIN devinable, TOKEN dérivé du hostname, pas
   d'authentification de `PK_phone` en Phase 1). Un refactor est de toute
   façon souhaitable.
2. Une clé publique persistante côté téléphone élimine ces faiblesses d'un
   coup.
3. Un seul protocole = un seul module mobile à maintenir = un seul fichier
   de spec.
4. Le module `src/platform/` reste mince : il gère `lock_computer()`,
   `unlock_computer()`, et côté Windows le bloc supplémentaire DPAPI/CP/service.

---

## 4. Avant tout code Windows — todo

- [ ] Décider Option A/B/C (cf. §2-3).
- [ ] Si B : geler la spec mobile (Keystore Android + Secure Enclave iOS).
- [ ] Si B : récrire `docs/crypto/appairage-et-chiffrement.md` côté Linux pour
      refléter le nouveau protocole, puis ré-aligner `gatt/ecies_server.py` et
      `ble/ble.py`.
- [ ] Si B : décider du transport BLE — advertisement (comme aujourd'hui) ou
      GATT connecté (comme la spec Windows). Le choix impacte la consommation
      batterie côté mobile et la latence d'unlock.
- [ ] Ensuite seulement : écrire `src/platform/windows/credential_provider/`
      et le service Windows.
