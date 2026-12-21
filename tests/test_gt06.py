import pytest

from gps_service.protocol.gt06 import (
    GT06Frame,
    GT06ProtocolError,
    build_login_ack,
    crc16_x25,
    parse_frame,
)


def make_frame(protocol: int, information: bytes, serial: bytes = b"\x12\x34") -> bytes:
    body = bytes((protocol,)) + information + serial
    length = len(body) + 2
    checksum = crc16_x25(bytes((length,)) + body).to_bytes(2, "big")
    return b"\x78\x78" + bytes((length,)) + body + checksum + b"\x0d\x0a"


def test_crc16_x25_check_value() -> None:
    assert crc16_x25(b"123456789") == 0x906E


def test_parse_valid_short_frame() -> None:
    raw = make_frame(0x13, b"")
    frame = parse_frame(raw)
    assert frame.protocol_number == 0x13
    assert frame.serial == b"\x12\x34"
    assert frame.information == b""


def test_reject_corrupt_checksum() -> None:
    raw = bytearray(make_frame(0x13, b""))
    raw[4] ^= 0x01
    with pytest.raises(GT06ProtocolError, match="CRC"):
        parse_frame(bytes(raw))


def test_reject_length_mismatch() -> None:
    raw = make_frame(0x13, b"")
    with pytest.raises(GT06ProtocolError, match="length"):
        parse_frame(raw + b"\x00")


def test_login_ack_uses_original_serial() -> None:
    frame = parse_frame(make_frame(0x01, b"\x01\x23\x45\x67\x89\x01\x23\x45"))
    ack = build_login_ack(frame)
    parsed = parse_frame(ack)
    assert parsed.protocol_number == 0x01
    assert parsed.serial == b"\x12\x34"


def test_ack_rejects_non_login_frame() -> None:
    frame = GT06Frame(b"", 0x13, b"", b"\x00\x01", False)
    with pytest.raises(GT06ProtocolError):
        build_login_ack(frame)
