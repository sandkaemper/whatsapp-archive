"""Decoders for WhatsApp protobuf metadata stored in ChatStorage.sqlite."""

from __future__ import annotations

import json


def protobuf_fields(data: bytes | None):
    """Yield (field number, wire type, value) tuples from a protobuf message."""
    if not data:
        return
    offset = 0

    def varint(position: int) -> tuple[int, int]:
        value = shift = 0
        while position < len(data):
            byte = data[position]
            position += 1
            value |= (byte & 0x7F) << shift
            if byte < 0x80:
                return value, position
            shift += 7
            if shift > 63:
                break
        raise ValueError("Ungültiger protobuf varint")

    try:
        while offset < len(data):
            tag, offset = varint(offset)
            number, wire = tag >> 3, tag & 7
            if not number:
                return
            if wire == 0:
                value, offset = varint(offset)
            elif wire == 1:
                value, offset = data[offset:offset + 8], offset + 8
            elif wire == 2:
                size, offset = varint(offset)
                value, offset = data[offset:offset + size], offset + size
            elif wire == 5:
                value, offset = data[offset:offset + 4], offset + 4
            else:
                return
            yield number, wire, value
    except (IndexError, ValueError):
        return


def quoted_stanza_id(metadata: bytes | None) -> str | None:
    """Read a quoted message's stanza ID from field 5 of ZMETADATA."""
    for number, wire, value in protobuf_fields(metadata):
        if number == 5 and wire == 2:
            candidate = value.decode("utf-8", errors="replace").strip()
            if candidate and len(candidate) <= 128:
                return candidate
    return None


def parse_poll_metadata(value: object) -> str | None:
    """Extract the poll question and option labels from WhatsApp metadata."""
    if not isinstance(value, bytes) or not value:
        return None

    def decoded_text(data: bytes) -> str | None:
        try:
            text = data.decode("utf-8").strip()
        except UnicodeDecodeError:
            return None
        return text if text and all(character.isprintable() for character in text) else None

    try:
        outer = list(protobuf_fields(value))
        payload = next(item for number, wire, item in outer if number == 8 and wire == 2)
        poll_fields = list(protobuf_fields(payload))
        question = next(
            decoded_text(item) for number, wire, item in poll_fields
            if number == 2 and wire == 2 and decoded_text(item)
        )
        options = []
        for number, wire, item in poll_fields:
            if number != 3 or wire != 2:
                continue
            option_fields = list(protobuf_fields(item))
            label = next(
                decoded_text(option_item) for option_number, option_wire, option_item in option_fields
                if option_number == 1 and option_wire == 2 and decoded_text(option_item)
            )
            if label:
                options.append(label)
    except (StopIteration, ValueError, IndexError):
        return None
    if not question or len(options) < 2:
        return None
    return json.dumps({"question": question, "options": options}, ensure_ascii=False, separators=(",", ":"))
