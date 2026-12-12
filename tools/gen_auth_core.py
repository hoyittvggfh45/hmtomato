#!/usr/bin/env python3
"""生成 assets/auth/core.bin（鉴权核心密文）。

密钥派生必须与 lib/auth/auth_gate.dart 的 deriveKeys 逐字一致
（2026-12-12 改版：原 feed 帖签名一路换成 TG 鉴权公钥指纹，
原签名鉴权链 feed.txt/hmauth 已整项移除）：
    material = sha256(f"{self_sig}|{sha256(tg_pub_jwk)}|{seed}")
    enc      = sha256(material_bytes + b"|enc")
    mac      = sha256(material_bytes + b"|mac")
    blob     = b"ZKA1" + iv(16) + hmac_sha256(mac, iv+ct)(32) + aes256cbc(enc, iv, plain)

seed 由三段分片错位拼合（lib/auth/auth_seed*.dart）：
    B[4:] + A[:4] + C[8:] + B[:4] + C[:8] + A[4:]
"""
import hashlib
import hmac
import json
import os
import subprocess
import sys

SEED_A = "q7K2mV9z"
SEED_B = "Lp4Xr8Tb"
SEED_C = "Ws3Ny6HdPq5"
SEED = SEED_B[4:] + SEED_A[:4] + SEED_C[8:] + SEED_B[:4] + SEED_C[:8] + SEED_A[4:]

# TG 鉴权公钥 JWK，必须与 lib/auth/tg_auth_config.dart 的
# kTgAuthPublicKeyJwk 逐字一致（公钥可公开；私钥只在 Worker secret）。
TG_PUB_JWK = (
    '{"kty":"EC","crv":"P-256",'
    '"x":"wtk-gK4fGSAxLnilRllOZw4uVZpmZMroY51zYHr-8QI",'
    '"y":"ve1Tr8jNVkWCE06yfCYPkvegU27oqORHf5EKWkcrSUc"}'
)
TG_PUB_FP = hashlib.sha256(TG_PUB_JWK.encode()).hexdigest()


def derive(self_sig: str):
    material = hashlib.sha256(f"{self_sig}|{TG_PUB_FP}|{SEED}".encode()).digest()
    enc = hashlib.sha256(material + b"|enc").digest()
    mac = hashlib.sha256(material + b"|mac").digest()
    return enc, mac


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: gen_auth_core.py <self_sig_hex> [out]")
        return 2
    self_sig = sys.argv[1].lower()
    out = sys.argv[2] if len(sys.argv) > 2 else "assets/auth/core.bin"
    plain = json.dumps(
        {
            "v": 1,
            "seed": hashlib.sha256((self_sig + TG_PUB_FP + SEED).encode()).hexdigest(),
            "issued": "2026-12-12",
        },
        separators=(",", ":"),
    ).encode()
    # PKCS7 填充
    pad = 16 - len(plain) % 16
    plain_padded = plain + bytes([pad]) * pad
    iv = os.urandom(16)
    enc, mac = derive(self_sig)
    ct = subprocess.run(
        ["openssl", "enc", "-aes-256-cbc", "-K", enc.hex(), "-iv", iv.hex(), "-nosalt"],
        input=plain_padded, capture_output=True, check=True,
    ).stdout
    tag = hmac.new(mac, iv + ct, hashlib.sha256).digest()
    blob = b"ZKA1" + iv + tag + ct
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "wb") as fh:
        fh.write(blob)
    print(f"seed={SEED} len={len(SEED)}")
    print(f"wrote {out} {len(blob)} bytes (self={self_sig[:8]}... tgfp={TG_PUB_FP[:8]}...)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
