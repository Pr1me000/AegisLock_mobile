"""
AegisLock — tests/test_tlv.py
Tests unitaires du module TLV. Executable sur Linux (code pur Python).

Lancement : `python -m unittest tests.test_tlv` ou `make test`.
"""
from __future__ import annotations

import unittest

from src.platform.windows.service import protocol, tlv


class TestEncodeDecodeRoundTrip(unittest.TestCase):
    """Verifie qu'encode -> decode rend la trame d'origine pour chaque type."""

    def test_hello_round_trip(self) -> None:
        raw = tlv.build_hello()
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_HELLO)
        self.assertEqual(frame.payload, bytes([protocol.PROTOCOL_VERSION, 0x00]))

    def test_hello_ack_round_trip(self) -> None:
        raw = tlv.build_hello_ack(status=protocol.HELLO_STATUS_READY)
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_HELLO_ACK)
        self.assertEqual(frame.payload, bytes([protocol.PROTOCOL_VERSION, 0x00]))

    def test_nonce_request_round_trip(self) -> None:
        raw = tlv.build_nonce_request()
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_NONCE_REQUEST)
        self.assertEqual(frame.payload, b"")

    def test_nonce_response_round_trip(self) -> None:
        nonce = bytes(range(32))
        raw = tlv.build_nonce_response(nonce)
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_NONCE_RESPONSE)
        self.assertEqual(frame.payload, nonce)

    def test_signature_info_round_trip(self) -> None:
        sig = bytes([0xAA] * protocol.SIGNATURE_SIZE)
        thumb = bytes([0xBB] * protocol.THUMBPRINT_SIZE)
        raw = tlv.build_signature_info(sig, thumb)
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_SIGNATURE_INFO)
        self.assertEqual(frame.payload, sig + thumb)

    def test_auth_ok_round_trip(self) -> None:
        password = "Hello!".encode("utf-16-le")
        raw = tlv.build_auth_ok(password)
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_AUTH_OK)
        self.assertEqual(int.from_bytes(frame.payload[:2], "big"), len(password))
        self.assertEqual(frame.payload[2:], password)

    def test_auth_fail_round_trip(self) -> None:
        raw = tlv.build_auth_fail(protocol.AUTH_FAIL_TIMEOUT)
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_AUTH_FAIL)
        self.assertEqual(frame.payload, bytes([protocol.AUTH_FAIL_TIMEOUT]))

    def test_error_round_trip(self) -> None:
        raw = tlv.build_error(protocol.ERR_INVALID_LENGTH, "trop grand")
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_ERROR)
        self.assertEqual(
            int.from_bytes(frame.payload[:2], "big"), protocol.ERR_INVALID_LENGTH
        )
        self.assertEqual(frame.payload[2:].decode("utf-8"), "trop grand")

    def test_heartbeat_round_trip(self) -> None:
        raw = tlv.build_heartbeat()
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_HEARTBEAT)
        self.assertEqual(frame.payload, b"")

    def test_heartbeat_ack_round_trip(self) -> None:
        raw = tlv.build_heartbeat_ack()
        frame = tlv.decode_frame(raw)
        self.assertEqual(frame.msg_type, protocol.MSG_HEARTBEAT_ACK)
        self.assertEqual(frame.payload, b"")


class TestEncodeRejects(unittest.TestCase):
    """encode_frame doit rejeter les types inconnus et les payloads trop grands."""

    def test_unknown_type_rejected(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.encode_frame(0xEF, b"")
        self.assertEqual(ctx.exception.code, protocol.ERR_UNKNOWN_TYPE)

    def test_payload_too_big_rejected(self) -> None:
        big = b"\x00" * (protocol.MAX_PAYLOAD + 1)
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.encode_frame(protocol.MSG_NONCE_RESPONSE, big)
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)


class TestDecodeRejects(unittest.TestCase):
    """decode_frame doit rejeter chaque cas malforme avec le bon code d'erreur."""

    def test_header_too_short(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.decode_frame(b"\x01\x00")
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)

    def test_length_exceeds_max(self) -> None:
        # Header annonce length = MAX_PAYLOAD + 1, sans meme regarder le payload.
        bad = bytes([protocol.MSG_HELLO]) + (protocol.MAX_PAYLOAD + 1).to_bytes(
            4, "big"
        )
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.decode_frame(bad + b"")
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)

    def test_total_size_mismatch_undersized(self) -> None:
        # Annonce length=10 mais ne fournit que 5 octets de payload.
        bad = bytes([protocol.MSG_NONCE_RESPONSE]) + (10).to_bytes(4, "big") + b"\x00" * 5
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.decode_frame(bad)
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)

    def test_total_size_mismatch_oversized(self) -> None:
        # Annonce length=0 mais inclut un payload de 3 octets.
        bad = bytes([protocol.MSG_HEARTBEAT]) + (0).to_bytes(4, "big") + b"\xff\xff\xff"
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.decode_frame(bad)
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)

    def test_unknown_type_rejected_on_decode(self) -> None:
        # Header bien forme, length=0, mais type=0xEF inconnu.
        bad = bytes([0xEF]) + (0).to_bytes(4, "big")
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.decode_frame(bad)
        self.assertEqual(ctx.exception.code, protocol.ERR_UNKNOWN_TYPE)


class TestParseHeader(unittest.TestCase):
    """parse_header isole le header pour permettre la lecture en deux temps."""

    def test_parses_valid_header(self) -> None:
        header = bytes([protocol.MSG_AUTH_OK]) + (42).to_bytes(4, "big")
        msg_type, length = tlv.parse_header(header)
        self.assertEqual(msg_type, protocol.MSG_AUTH_OK)
        self.assertEqual(length, 42)

    def test_rejects_wrong_size(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.parse_header(b"\x01\x00\x00")
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)

    def test_rejects_length_overflow(self) -> None:
        header = bytes([protocol.MSG_HELLO]) + (protocol.MAX_PAYLOAD + 1).to_bytes(
            4, "big"
        )
        with self.assertRaises(tlv.TLVDecodeError) as ctx:
            tlv.parse_header(header)
        self.assertEqual(ctx.exception.code, protocol.ERR_INVALID_LENGTH)


class TestHelpersValidation(unittest.TestCase):
    """Les builders rejettent les payloads malformes avant encodage."""

    def test_nonce_wrong_size(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError):
            tlv.build_nonce_response(b"\x00" * 31)

    def test_signature_wrong_size(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError):
            tlv.build_signature_info(b"\x00" * 63, b"\x00" * 8)

    def test_thumbprint_wrong_size(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError):
            tlv.build_signature_info(b"\x00" * 64, b"\x00" * 7)

    def test_password_must_be_even_length(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError):
            tlv.build_auth_ok(b"\x00" * 5)

    def test_password_too_long(self) -> None:
        with self.assertRaises(tlv.TLVDecodeError):
            tlv.build_auth_ok(b"\x00" * (protocol.MAX_PASSWORD_BYTES + 2))


if __name__ == "__main__":
    unittest.main()
