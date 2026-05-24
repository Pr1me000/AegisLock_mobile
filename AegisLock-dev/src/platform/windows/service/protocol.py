"""
AegisLock — platform/windows/service/protocol.py
Constantes du protocole IPC service <-> Credential Provider.

Tout est aligne sur docs/crypto/communication-windows-unlock.md section 5
(« Protocole de messages TLV »). Ne pas changer les valeurs sans mettre a
jour la spec et incrementer PROTOCOL_VERSION cote HELLO.

Format de trame :
    type   (1 octet)
    length (4 octets big-endian, <= MAX_PAYLOAD)
    payload(length octets)
"""
from __future__ import annotations

# --------------------------------------------------------------------------
# Version protocole — incremente uniquement en cas de breaking change.
# --------------------------------------------------------------------------
PROTOCOL_VERSION: int = 0x01

# --------------------------------------------------------------------------
# Limites de trame
# --------------------------------------------------------------------------
MAX_PAYLOAD: int = 4096
HEADER_SIZE: int = 1 + 4  # type(1) + length(4)
MAX_FRAME: int = HEADER_SIZE + MAX_PAYLOAD

# Nom du pipe (chemin Windows). Reproduit cote client et serveur.
PIPE_NAME: str = r"\\.\pipe\AegisLockUnlock"

# SDDL stricte : Allow LocalSystem, Deny Everyone, Deny AuthenticatedUsers.
# Voir spec IPC §4 « Decodage SDDL ».
PIPE_SDDL: str = "D:(A;;GA;;;SY)(D;;GA;;;WD)(D;;GA;;;AU)"

# SID attendu du client (LocalSystem). Verifier strictement apres
# ImpersonateNamedPipeClient.
EXPECTED_CLIENT_SID: str = "S-1-5-18"

# --------------------------------------------------------------------------
# Types de messages
# --------------------------------------------------------------------------
MSG_HELLO: int = 0x01
MSG_HELLO_ACK: int = 0x02
MSG_NONCE_REQUEST: int = 0x10
MSG_NONCE_RESPONSE: int = 0x11
MSG_SIGNATURE_INFO: int = 0x20
MSG_AUTH_OK: int = 0x30
MSG_AUTH_FAIL: int = 0x31
MSG_ERROR: int = 0x40
MSG_HEARTBEAT: int = 0x50
MSG_HEARTBEAT_ACK: int = 0x51

# Set des types connus — utilise par tlv.decode_frame pour rejeter
# proprement un type inconnu (-> ERR_UNKNOWN_TYPE).
KNOWN_TYPES: frozenset[int] = frozenset({
    MSG_HELLO,
    MSG_HELLO_ACK,
    MSG_NONCE_REQUEST,
    MSG_NONCE_RESPONSE,
    MSG_SIGNATURE_INFO,
    MSG_AUTH_OK,
    MSG_AUTH_FAIL,
    MSG_ERROR,
    MSG_HEARTBEAT,
    MSG_HEARTBEAT_ACK,
})

# --------------------------------------------------------------------------
# Codes de statut (HELLO_ACK)
# --------------------------------------------------------------------------
HELLO_STATUS_READY: int = 0x00
HELLO_STATUS_BLE_DOWN: int = 0x01
HELLO_STATUS_NO_ENROLLMENT: int = 0x02
HELLO_STATUS_REKEYING: int = 0x03
HELLO_STATUS_VERSION_MISMATCH: int = 0xFF

# --------------------------------------------------------------------------
# Codes de raison (AUTH_FAIL)
# --------------------------------------------------------------------------
AUTH_FAIL_SIGNATURE: int = 0x01
AUTH_FAIL_WRONG_SESSION: int = 0x02
AUTH_FAIL_BLE_DOWN: int = 0x03
AUTH_FAIL_TIMEOUT: int = 0x04
AUTH_FAIL_REKEYING: int = 0x05
AUTH_FAIL_DECRYPT: int = 0x06

# --------------------------------------------------------------------------
# Codes d'erreur (ERROR)
# --------------------------------------------------------------------------
ERR_UNKNOWN_TYPE: int = 0x0001
ERR_INVALID_LENGTH: int = 0x0002
ERR_INVALID_STATE: int = 0x0003
ERR_TIMEOUT: int = 0x0004

# Limite stricte du mot de passe (AUTH_OK) — 256 caracteres UTF-16 = 512 octets.
MAX_PASSWORD_BYTES: int = 512
# Taille fixe du nonce (NONCE_RESPONSE) — 32 octets (BCryptGenRandom).
NONCE_SIZE: int = 32
# Taille fixe d'une signature ECDSA P-256 raw r||s.
SIGNATURE_SIZE: int = 64
# Taille du thumbprint dans SIGNATURE_INFO.
THUMBPRINT_SIZE: int = 8
