"""Apple App Attest verification using Python stdlib + OpenSSL CLI.

Implements Apple's official validation specification:
- Attestation: CBOR decoding, X.509 certificate chain verification against
  Apple App Attest Root CA, leaf extension OID 1.2.840.113635.100.8.2 nonce
  check, public key SHA-256 == keyId, rpIdHash, signCount == 0, AAGUID, and
  credentialId checks.
- Assertion: CBOR decoding, rpIdHash, monotonic signCount > last_count, and
  ECDSA P-256 SHA-256 signature verification over authenticatorData || clientDataHash.
"""

from __future__ import annotations

import base64
import hashlib
import os
import struct
import subprocess
import tempfile
from dataclasses import dataclass
from typing import Any


APPLE_NONCE_OID = "1.2.840.113635.100.8.2"
AAGUID_PRODUCTION = b"appattest\x00\x00\x00\x00\x00\x00\x00"
AAGUID_DEVELOPMENT = b"appattestdevelop"


class AttestationError(ValueError):
    """Raised when an App Attest payload fails structural or cryptographic verification."""


# ---------------------------------------------------------------------------
# Minimal RFC 8949 CBOR decoder (supports ints, bytes, text, arrays, maps, simple)
# ---------------------------------------------------------------------------

def decode_cbor(data: bytes) -> Any:
    if not data:
        raise AttestationError("Empty CBOR payload")
    value, offset = _cbor_read(data, 0, depth=0)
    if offset != len(data):
        raise AttestationError("Trailing bytes in CBOR payload")
    return value


def _cbor_read_length(data: bytes, offset: int, ai: int) -> tuple[int, int]:
    if ai < 24:
        return ai, offset
    if ai == 24:
        if offset + 1 > len(data):
            raise AttestationError("Truncated CBOR uint8")
        return data[offset], offset + 1
    if ai == 25:
        if offset + 2 > len(data):
            raise AttestationError("Truncated CBOR uint16")
        return struct.unpack_from(">H", data, offset)[0], offset + 2
    if ai == 26:
        if offset + 4 > len(data):
            raise AttestationError("Truncated CBOR uint32")
        return struct.unpack_from(">I", data, offset)[0], offset + 4
    if ai == 27:
        if offset + 8 > len(data):
            raise AttestationError("Truncated CBOR uint64")
        return struct.unpack_from(">Q", data, offset)[0], offset + 8
    raise AttestationError(f"Unsupported CBOR additional info: {ai}")


def _cbor_read(data: bytes, offset: int, depth: int) -> tuple[Any, int]:
    if depth > 16:
        raise AttestationError("CBOR nesting too deep")
    if offset >= len(data):
        raise AttestationError("Unexpected end of CBOR data")
    initial = data[offset]
    offset += 1
    major = initial >> 5
    ai = initial & 0x1F

    if major == 0:  # unsigned int
        return _cbor_read_length(data, offset, ai)
    if major == 1:  # negative int
        n, offset = _cbor_read_length(data, offset, ai)
        return -1 - n, offset
    if major == 2:  # byte string
        length, offset = _cbor_read_length(data, offset, ai)
        if offset + length > len(data):
            raise AttestationError("Truncated CBOR byte string")
        return data[offset : offset + length], offset + length
    if major == 3:  # text string
        length, offset = _cbor_read_length(data, offset, ai)
        if offset + length > len(data):
            raise AttestationError("Truncated CBOR text string")
        try:
            text = data[offset : offset + length].decode("utf-8")
        except UnicodeDecodeError as exc:
            raise AttestationError("Invalid UTF-8 in CBOR text string") from exc
        return text, offset + length
    if major == 4:  # array
        count, offset = _cbor_read_length(data, offset, ai)
        if count > 256:
            raise AttestationError("CBOR array too large")
        items = []
        for _ in range(count):
            item, offset = _cbor_read(data, offset, depth + 1)
            items.append(item)
        return items, offset
    if major == 5:  # map
        count, offset = _cbor_read_length(data, offset, ai)
        if count > 256:
            raise AttestationError("CBOR map too large")
        result = {}
        for _ in range(count):
            k, offset = _cbor_read(data, offset, depth + 1)
            v, offset = _cbor_read(data, offset, depth + 1)
            if not isinstance(k, (str, int, bytes)):
                raise AttestationError("Unsupported CBOR map key type")
            result[k] = v
        return result, offset
    if major == 6:  # semantic tag - unwrap value
        _, offset = _cbor_read_length(data, offset, ai)
        return _cbor_read(data, offset, depth + 1)
    if major == 7:
        if ai == 20:
            return False, offset
        if ai == 21:
            return True, offset
        if ai == 22:
            return None, offset
        raise AttestationError(f"Unsupported CBOR simple value: {ai}")
    raise AttestationError(f"Unknown CBOR major type: {major}")


# ---------------------------------------------------------------------------
# Minimal ASN.1 DER parser for X.509 certificate extensions & public key bitstring
# ---------------------------------------------------------------------------

def _der_read_tlv(data: bytes, offset: int) -> tuple[int, bytes, int]:
    if offset >= len(data):
        raise AttestationError("Truncated ASN.1 DER tag")
    tag = data[offset]
    offset += 1
    if offset >= len(data):
        raise AttestationError("Truncated ASN.1 DER length")
    first = data[offset]
    offset += 1
    if first < 0x80:
        length = first
    else:
        num_bytes = first & 0x7F
        if num_bytes == 0 or num_bytes > 4 or offset + num_bytes > len(data):
            raise AttestationError("Invalid ASN.1 DER length")
        length = int.from_bytes(data[offset : offset + num_bytes], "big")
        offset += num_bytes
    if offset + length > len(data):
        raise AttestationError("Truncated ASN.1 DER value")
    return tag, data[offset : offset + length], offset + length


def _der_iter_children(content: bytes) -> list[tuple[int, bytes]]:
    items: list[tuple[int, bytes]] = []
    offset = 0
    while offset < len(content):
        tag, value, offset = _der_read_tlv(content, offset)
        items.append((tag, value))
    return items


def _der_decode_oid(raw: bytes) -> str:
    if not raw:
        raise AttestationError("Empty OID")
    first = raw[0]
    parts = [first // 40, first % 40]
    value = 0
    for byte in raw[1:]:
        value = (value << 7) | (byte & 0x7F)
        if not (byte & 0x80):
            parts.append(value)
            value = 0
    if raw[-1] & 0x80:
        raise AttestationError("Truncated OID arc")
    return ".".join(str(p) for p in parts)


def extract_leaf_nonce_and_uncompressed_pubkey(cert_der: bytes) -> tuple[bytes, bytes]:
    """Extract the 32-byte Apple App Attest nonce (OID 1.2.840.113635.100.8.2)
    and the 65-byte uncompressed P-256 public key point (0x04 || X || Y) from a DER X.509 cert.
    """
    tag, cert_seq, end = _der_read_tlv(cert_der, 0)
    if tag != 0x30 or end != len(cert_der):
        raise AttestationError("Invalid X.509 Certificate SEQUENCE")
    cert_children = _der_iter_children(cert_seq)
    if len(cert_children) < 1 or cert_children[0][0] != 0x30:
        raise AttestationError("Missing TBSCertificate")
    tbs_children = _der_iter_children(cert_children[0][1])

    idx = 0
    # Optional version [0] EXPLICIT
    if idx < len(tbs_children) and tbs_children[idx][0] == 0xA0:
        idx += 1
    # serialNumber, signature, issuer, validity, subject, subjectPublicKeyInfo
    if idx + 5 >= len(tbs_children):
        raise AttestationError("Malformed TBSCertificate fields")
    spki_tag, spki_val = tbs_children[idx + 5]
    if spki_tag != 0x30:
        raise AttestationError("Invalid SubjectPublicKeyInfo")
    spki_children = _der_iter_children(spki_val)
    if len(spki_children) < 2 or spki_children[1][0] != 0x03:
        raise AttestationError("Missing SubjectPublicKey BIT STRING")
    bitstring = spki_children[1][1]
    if len(bitstring) < 2 or bitstring[0] != 0:
        raise AttestationError("Invalid SubjectPublicKey bit string padding")
    pubkey_point = bitstring[1:]
    if len(pubkey_point) != 65 or pubkey_point[0] != 0x04:
        raise AttestationError("Leaf certificate public key is not uncompressed P-256 point")

    # Find extensions [3] EXPLICIT SEQUENCE OF Extension
    ext_container = None
    for child_tag, child_val in tbs_children[idx + 6 :]:
        if child_tag == 0xA3:
            ext_container = child_val
            break
    if ext_container is None:
        raise AttestationError("Leaf certificate has no X.509 extensions")
    ext_seq_tag, ext_seq_val, _ = _der_read_tlv(ext_container, 0)
    if ext_seq_tag != 0x30:
        raise AttestationError("Invalid extensions SEQUENCE")

    nonce_bytes: bytes | None = None
    for ext_tag, ext_val in _der_iter_children(ext_seq_val):
        if ext_tag != 0x30:
            continue
        fields = _der_iter_children(ext_val)
        if len(fields) < 2 or fields[0][0] != 0x06:
            continue
        oid = _der_decode_oid(fields[0][1])
        if oid != APPLE_NONCE_OID:
            continue
        # Extension value is the last OCTET STRING (optional critical BOOLEAN may sit in between)
        extn_value_tag, extn_value = fields[-1]
        if extn_value_tag != 0x04:
            raise AttestationError("Nonce extension value is not OCTET STRING")
        # Apple encodes: SEQUENCE { [1] EXPLICIT OCTET STRING(32) }
        inner_tag, inner_seq, _ = _der_read_tlv(extn_value, 0)
        if inner_tag != 0x30:
            raise AttestationError("Invalid Apple nonce extension SEQUENCE")
        inner_children = _der_iter_children(inner_seq)
        if not inner_children or inner_children[0][0] != 0xA1:
            raise AttestationError("Missing [1] tag in Apple nonce extension")
        oct_tag, oct_val, _ = _der_read_tlv(inner_children[0][1], 0)
        if oct_tag != 0x04 or len(oct_val) != 32:
            raise AttestationError("Apple nonce extension does not contain 32-byte OCTET STRING")
        nonce_bytes = oct_val
        break

    if nonce_bytes is None:
        raise AttestationError(f"Leaf certificate missing Apple nonce extension {APPLE_NONCE_OID}")

    return nonce_bytes, pubkey_point


def der_to_pem(der: bytes, label: str = "CERTIFICATE") -> bytes:
    b64 = base64.encodebytes(der).decode("ascii")
    return f"-----BEGIN {label}-----\n{b64}-----END {label}-----\n".encode("ascii")


# ---------------------------------------------------------------------------
# OpenSSL helpers
# ---------------------------------------------------------------------------

def _run_openssl(args: list[str], *, input_bytes: bytes | None = None) -> bytes:
    try:
        proc = subprocess.run(
            ["openssl", *args],
            input=input_bytes,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=10,
            check=False,
        )
    except FileNotFoundError as exc:
        raise AttestationError("OpenSSL CLI not installed on server") from exc
    except subprocess.TimeoutExpired as exc:
        raise AttestationError("OpenSSL verification timed out") from exc
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", errors="replace").strip().splitlines()
        msg = detail[-1] if detail else f"exit {proc.returncode}"
        raise AttestationError(f"OpenSSL check failed: {msg}")
    return proc.stdout


def verify_certificate_chain_and_extract_pubkey(x5c: list[bytes], root_ca_pem_path: str) -> bytes:
    if len(x5c) < 2:
        raise AttestationError("Attestation x5c must contain at least leaf and intermediate certificates")
    if not root_ca_pem_path or not os.path.isfile(root_ca_pem_path):
        raise AttestationError("Apple App Attest Root CA file is not configured")

    with tempfile.TemporaryDirectory(prefix="slashwod-attest-") as tmp:
        leaf_path = os.path.join(tmp, "leaf.pem")
        untrusted_path = os.path.join(tmp, "untrusted.pem")
        with open(leaf_path, "wb") as f:
            f.write(der_to_pem(x5c[0], "CERTIFICATE"))
        with open(untrusted_path, "wb") as f:
            for cert_der in x5c[1:]:
                f.write(der_to_pem(cert_der, "CERTIFICATE"))

        # Verify chain strictly against the configured Apple App Attest Root CA only (-no-CApath/-no-CAfile-default)
        _run_openssl([
            "verify",
            "-no-CApath",
            "-no-CAstore",
            "-CAfile", root_ca_pem_path,
            "-untrusted", untrusted_path,
            leaf_path,
        ])
        pubkey_pem = _run_openssl(["x509", "-in", leaf_path, "-pubkey", "-noout"])
        if b"BEGIN PUBLIC KEY" not in pubkey_pem:
            raise AttestationError("Failed to extract leaf public key")
        return pubkey_pem


def verify_ecdsa_sha256_signature(public_key_pem: bytes, message: bytes, signature_der: bytes) -> None:
    with tempfile.TemporaryDirectory(prefix="slashwod-assert-") as tmp:
        pub_path = os.path.join(tmp, "pub.pem")
        sig_path = os.path.join(tmp, "sig.der")
        with open(pub_path, "wb") as f:
            f.write(public_key_pem)
        with open(sig_path, "wb") as f:
            f.write(signature_der)
        _run_openssl(
            ["dgst", "-sha256", "-verify", pub_path, "-signature", sig_path],
            input_bytes=message,
        )


# ---------------------------------------------------------------------------
# High-level App Attest verifiers
# ---------------------------------------------------------------------------

@dataclass(frozen=True)
class VerifiedAttestation:
    key_id: str
    public_key_pem: str
    environment: str  # "production" or "development"


@dataclass(frozen=True)
class VerifiedAssertion:
    sign_count: int


def compute_request_client_data_hash(challenge: str, method: str, path: str, body: bytes) -> bytes:
    """Deterministic clientDataHash binding the one-time challenge, HTTP method/path, and exact request body."""
    body_sha256_hex = hashlib.sha256(body).hexdigest()
    canonical = f"{challenge}\n{method.upper()}\n{path}\n{body_sha256_hex}".encode("utf-8")
    return hashlib.sha256(canonical).digest()


def verify_attestation(
    *,
    key_id_b64: str,
    challenge: str,
    attestation_b64: str,
    app_id: str,
    root_ca_pem_path: str,
    allow_development: bool = False,
) -> VerifiedAttestation:
    try:
        key_id_raw = base64.b64decode(key_id_b64, validate=True)
        attestation_raw = base64.b64decode(attestation_b64, validate=True)
    except Exception as exc:
        raise AttestationError("Invalid base64 encoding in attestation payload") from exc

    if len(key_id_raw) != 32:
        raise AttestationError("App Attest key_id must decode to 32 bytes")

    obj = decode_cbor(attestation_raw)
    if not isinstance(obj, dict):
        raise AttestationError("Attestation object must be a CBOR map")
    if obj.get("fmt") != "apple-appattest":
        raise AttestationError("Unexpected attestation format")
    att_stmt = obj.get("attStmt")
    auth_data = obj.get("authData")
    if not isinstance(att_stmt, dict) or not isinstance(auth_data, bytes):
        raise AttestationError("Missing attStmt or authData")
    x5c = att_stmt.get("x5c")
    if not isinstance(x5c, list) or not all(isinstance(c, bytes) for c in x5c):
        raise AttestationError("Invalid x5c certificate array")

    # 1. Verify X.509 chain up to Apple App Attest Root CA and extract PEM public key
    pubkey_pem = verify_certificate_chain_and_extract_pubkey(x5c, root_ca_pem_path)

    # 2. Compute expected nonce and compare with leaf certificate OID 1.2.840.113635.100.8.2
    cert_nonce, pubkey_point = extract_leaf_nonce_and_uncompressed_pubkey(x5c[0])
    client_data_hash = hashlib.sha256(challenge.encode("utf-8")).digest()
    expected_nonce = hashlib.sha256(auth_data + client_data_hash).digest()
    if cert_nonce != expected_nonce:
        raise AttestationError("Attestation nonce mismatch")

    # 3. Verify SHA-256 of leaf public key uncompressed point equals key_id
    if hashlib.sha256(pubkey_point).digest() != key_id_raw:
        raise AttestationError("Leaf public key hash does not match key_id")

    # 4. Parse and validate authenticatorData
    # rpIdHash (32) + flags (1) + signCount (4) + aaguid (16) + credIdLen (2) + credId (L)
    if len(auth_data) < 55:
        raise AttestationError("authenticatorData too short for attestation")
    rp_id_hash = auth_data[0:32]
    flags = auth_data[32]
    sign_count = struct.unpack_from(">I", auth_data, 33)[0]
    aaguid = auth_data[37:53]
    cred_id_len = struct.unpack_from(">H", auth_data, 53)[0]
    if len(auth_data) < 55 + cred_id_len:
        raise AttestationError("Truncated credentialId in authenticatorData")
    cred_id = auth_data[55 : 55 + cred_id_len]

    expected_rp_id_hash = hashlib.sha256(app_id.encode("utf-8")).digest()
    if rp_id_hash != expected_rp_id_hash:
        raise AttestationError("App ID (rpIdHash) mismatch")
    if not (flags & 0x40):
        raise AttestationError("Attested credential data flag not set")
    if sign_count != 0:
        raise AttestationError("Initial attestation signCount must be 0")

    if aaguid == AAGUID_PRODUCTION:
        environment = "production"
    elif allow_development and aaguid == AAGUID_DEVELOPMENT:
        environment = "development"
    else:
        raise AttestationError("Disallowed App Attest environment AAGUID")

    if cred_id != key_id_raw:
        raise AttestationError("credentialId does not match key_id")

    return VerifiedAttestation(
        key_id=key_id_b64,
        public_key_pem=pubkey_pem.decode("ascii"),
        environment=environment,
    )


def verify_assertion(
    *,
    assertion_b64: str,
    public_key_pem: str,
    last_sign_count: int,
    app_id: str,
    client_data_hash: bytes,
) -> VerifiedAssertion:
    if len(client_data_hash) != 32:
        raise AttestationError("clientDataHash must be 32 bytes")
    try:
        assertion_raw = base64.b64decode(assertion_b64, validate=True)
    except Exception as exc:
        raise AttestationError("Invalid base64 encoding in assertion payload") from exc

    obj = decode_cbor(assertion_raw)
    if not isinstance(obj, dict):
        raise AttestationError("Assertion object must be a CBOR map")
    signature = obj.get("signature")
    auth_data = obj.get("authenticatorData")
    if not isinstance(signature, bytes) or not isinstance(auth_data, bytes):
        raise AttestationError("Assertion missing signature or authenticatorData")
    if len(auth_data) < 37:
        raise AttestationError("Assertion authenticatorData too short")

    rp_id_hash = auth_data[0:32]
    sign_count = struct.unpack_from(">I", auth_data, 33)[0]

    expected_rp_id_hash = hashlib.sha256(app_id.encode("utf-8")).digest()
    if rp_id_hash != expected_rp_id_hash:
        raise AttestationError("Assertion App ID (rpIdHash) mismatch")
    if sign_count <= last_sign_count:
        raise AttestationError("Assertion signCount did not strictly increase")

    # Apple App Attest computes nonce = SHA256(authenticatorData || clientDataHash),
    # then signs nonce with ECDSA-SHA256 (i.e. OpenSSL dgst -sha256 over the 32-byte nonce).
    nonce = hashlib.sha256(auth_data + client_data_hash).digest()
    verify_ecdsa_sha256_signature(
        public_key_pem.encode("ascii"),
        nonce,
        signature,
    )
    return VerifiedAssertion(sign_count=sign_count)
