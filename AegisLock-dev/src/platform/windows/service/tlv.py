"""
AegisLock — platform/windows/service/tlv.py
Encodage/decodage des trames TLV du protocole service <-> CP.

Code pur Python : aucune dependance Win32, testable sur Linux. Toute la
logique de validation est ici (longueur, type inconnu, depassement) pour
que les modules pipe_server.py / pipe_client.py puissent rester minces.

Reference : docs/crypto/communication-windows-unlock.md §5.

Erreurs leves :
- TLVDecodeError : trame malformee (longueur invalide, type inconnu, header
  tronque, payload incomplet). Le code d'erreur (ERR_*) accompagne
  l'exception pour pouvoir construire un MSG_ERROR derriere.
"""
from __future__ import annotations

from dataclasses import dataclass

from . import protocol


class TLVDecodeError(ValueError):
    """Erreur de decodage d'une trame TLV. `code` correspond a un ERR_*."""

    def __init__(self, code: int, message: str):
        super().__init__(message)
        self.code: int = code


@dataclass(frozen=True)
class Frame:
    """Trame TLV decodee."""
    msg_type: int
    payload: bytes

    def __post_init__(self) -> None:
        # Garde-fou : pas de payload > MAX_PAYLOAD meme apres construction.
        if len(self.payload) > protocol.MAX_PAYLOAD:
            raise TLVDecodeError(
                protocol.ERR_INVALID_LENGTH,
                f"payload trop grand ({len(self.payload)} > {protocol.MAX_PAYLOAD})",
            )


def encode_frame(msg_type: int, payload: bytes = b"") -> bytes:
    """Encode une trame TLV en bytes prets a etre envoyes sur le pipe.

    Leve TLVDecodeError si msg_type inconnu ou payload trop grand.
    """
    if msg_type not in protocol.KNOWN_TYPES:
        raise TLVDecodeError(
            protocol.ERR_UNKNOWN_TYPE,
            f"type inconnu 0x{msg_type:02X}",
        )
    if len(payload) > protocol.MAX_PAYLOAD:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"payload trop grand ({len(payload)} > {protocol.MAX_PAYLOAD})",
        )
    header = bytes([msg_type]) + len(payload).to_bytes(4, "big", signed=False)
    return header + payload


def decode_frame(raw: bytes) -> Frame:
    """Decode une trame TLV complete (header + payload).

    Leve TLVDecodeError si :
    - raw < HEADER_SIZE      -> ERR_INVALID_LENGTH
    - length > MAX_PAYLOAD   -> ERR_INVALID_LENGTH
    - len(raw) != HEADER+len -> ERR_INVALID_LENGTH (sous- ou sur-dimensionne)
    - msg_type inconnu       -> ERR_UNKNOWN_TYPE
    """
    if len(raw) < protocol.HEADER_SIZE:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"header tronque ({len(raw)} < {protocol.HEADER_SIZE})",
        )
    msg_type = raw[0]
    length = int.from_bytes(raw[1:5], "big", signed=False)
    if length > protocol.MAX_PAYLOAD:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"longueur annoncee > MAX_PAYLOAD ({length} > {protocol.MAX_PAYLOAD})",
        )
    expected_total = protocol.HEADER_SIZE + length
    if len(raw) != expected_total:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"taille trame incoherente ({len(raw)} != {expected_total})",
        )
    if msg_type not in protocol.KNOWN_TYPES:
        raise TLVDecodeError(
            protocol.ERR_UNKNOWN_TYPE,
            f"type inconnu 0x{msg_type:02X}",
        )
    payload = raw[protocol.HEADER_SIZE:]
    return Frame(msg_type=msg_type, payload=payload)


def parse_header(raw_header: bytes) -> tuple[int, int]:
    """Parse uniquement le header (5 octets). Retourne (type, length).

    Utile cote pipe_server pour lire d'abord HEADER_SIZE octets, allouer
    le bon buffer, puis lire `length` octets de payload.
    """
    if len(raw_header) != protocol.HEADER_SIZE:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"header doit faire {protocol.HEADER_SIZE} octets (recu {len(raw_header)})",
        )
    msg_type = raw_header[0]
    length = int.from_bytes(raw_header[1:5], "big", signed=False)
    if length > protocol.MAX_PAYLOAD:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"longueur annoncee > MAX_PAYLOAD ({length} > {protocol.MAX_PAYLOAD})",
        )
    return msg_type, length


# --------------------------------------------------------------------------
# Helpers de construction pour les messages standards
# --------------------------------------------------------------------------
def build_hello(version: int = protocol.PROTOCOL_VERSION) -> bytes:
    """HELLO : version(1B) + reserved(1B, 0x00)."""
    return encode_frame(protocol.MSG_HELLO, bytes([version & 0xFF, 0x00]))


def build_hello_ack(status: int, version: int = protocol.PROTOCOL_VERSION) -> bytes:
    """HELLO_ACK : version(1B) + status(1B)."""
    return encode_frame(
        protocol.MSG_HELLO_ACK, bytes([version & 0xFF, status & 0xFF])
    )


def build_nonce_request() -> bytes:
    return encode_frame(protocol.MSG_NONCE_REQUEST, b"")


def build_nonce_response(nonce: bytes) -> bytes:
    if len(nonce) != protocol.NONCE_SIZE:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"nonce doit faire {protocol.NONCE_SIZE} octets (recu {len(nonce)})",
        )
    return encode_frame(protocol.MSG_NONCE_RESPONSE, nonce)


def build_signature_info(signature_rs: bytes, thumbprint: bytes) -> bytes:
    if len(signature_rs) != protocol.SIGNATURE_SIZE:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"signature doit faire {protocol.SIGNATURE_SIZE} octets",
        )
    if len(thumbprint) != protocol.THUMBPRINT_SIZE:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"thumbprint doit faire {protocol.THUMBPRINT_SIZE} octets",
        )
    return encode_frame(protocol.MSG_SIGNATURE_INFO, signature_rs + thumbprint)


def build_auth_ok(password_utf16_le: bytes) -> bytes:
    """AUTH_OK : password_len(2B BE) + password_utf16_le (au plus 512 octets)."""
    if len(password_utf16_le) % 2 != 0:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            "longueur du mot de passe UTF-16 LE doit etre paire",
        )
    if len(password_utf16_le) > protocol.MAX_PASSWORD_BYTES:
        raise TLVDecodeError(
            protocol.ERR_INVALID_LENGTH,
            f"mot de passe trop long ({len(password_utf16_le)} > {protocol.MAX_PASSWORD_BYTES})",
        )
    payload = len(password_utf16_le).to_bytes(2, "big", signed=False) + password_utf16_le
    return encode_frame(protocol.MSG_AUTH_OK, payload)


def build_auth_fail(reason_code: int) -> bytes:
    return encode_frame(protocol.MSG_AUTH_FAIL, bytes([reason_code & 0xFF]))


def build_error(code: int, message: str = "") -> bytes:
    msg_bytes = message.encode("utf-8")[:256]
    payload = code.to_bytes(2, "big", signed=False) + msg_bytes
    return encode_frame(protocol.MSG_ERROR, payload)


def build_heartbeat() -> bytes:
    return encode_frame(protocol.MSG_HEARTBEAT, b"")


def build_heartbeat_ack() -> bytes:
    return encode_frame(protocol.MSG_HEARTBEAT_ACK, b"")
