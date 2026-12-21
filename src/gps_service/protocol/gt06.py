"""Strict GT06-family framing primitives.

Only framing, CRC-16/X.25 verification, login IMEI extraction and login ACK
construction are implemented here. Telemetry packet layouts vary by vendor and
firmware and must be added only with verified packet captures.
"""

from dataclasses import dataclass


class GT06ProtocolError(ValueError):
    """Raised when a GT06 frame is malformed or unsupported."""


@dataclass(frozen=True, slots=True)
class GT06Frame:
    raw: bytes
    protocol_number: int
    information: bytes
    serial: bytes
    long_header: bool


def crc16_x25(data: bytes) -> int:
    """Return CRC-16/X.25 (reflected polynomial 0x8408)."""
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0x8408 if crc & 1 else 0)
    return crc ^ 0xFFFF


def parse_frame(raw: bytes, max_frame_bytes: int = 1024) -> GT06Frame:
    if len(raw) < 10 or len(raw) > max_frame_bytes:
        raise GT06ProtocolError("invalid frame size")
    if raw[:2] == b"\x78\x78":
        long_header = False
        length = raw[2]
        header_size = 3
    elif raw[:2] == b"\x79\x79":
        if len(raw) < 11:
            raise GT06ProtocolError("truncated long frame")
        long_header = True
        length = int.from_bytes(raw[2:4], "big")
        header_size = 4
    else:
        raise GT06ProtocolError("invalid start marker")

    expected = header_size + length + 2
    if expected != len(raw):
        raise GT06ProtocolError("frame length mismatch")
    if raw[-2:] != b"\x0d\x0a":
        raise GT06ProtocolError("invalid stop marker")

    body_end = len(raw) - 4
    crc_offset = len(raw) - 4
    transmitted_crc = int.from_bytes(raw[crc_offset:crc_offset + 2], "big")
    calculated_crc = crc16_x25(raw[2:crc_offset])
    if transmitted_crc != calculated_crc:
        raise GT06ProtocolError("CRC mismatch")

    protocol_number = raw[header_size]
    information = raw[header_size + 1:body_end - 2]
    serial = raw[body_end - 2:body_end]
    return GT06Frame(raw, protocol_number, information, serial, long_header)


def decode_login_imei(frame: GT06Frame) -> str:
    """Decode the common 8-byte BCD login identifier into a 15-digit IMEI."""
    if frame.protocol_number != 0x01:
        raise GT06ProtocolError("frame is not a login packet")
    if len(frame.information) != 8:
        raise GT06ProtocolError("unsupported login payload length")
    digits = "".join(f"{(byte >> 4) & 0x0F}{byte & 0x0F}" for byte in frame.information)
    if not digits.startswith("0") or not digits.isdigit():
        raise GT06ProtocolError("invalid login IMEI encoding")
    imei = digits[1:]
    if len(imei) != 15 or not imei.isdigit():
        raise GT06ProtocolError("invalid IMEI length")
    return imei


def build_login_ack(frame: GT06Frame) -> bytes:
    """Build the standard short-frame login response for the supplied serial."""
    if frame.long_header or frame.protocol_number != 0x01:
        raise GT06ProtocolError("login ACK supports short GT06 login frames only")
    body = bytes((0x01,)) + frame.serial
    length = len(body) + 2
    crc_input = bytes((length,)) + body
    checksum = crc16_x25(crc_input).to_bytes(2, "big")
    return b"\x78\x78" + bytes((length,)) + body + checksum + b"\x0d\x0a"
