#!/usr/bin/env python3
"""云下发密钥与签名工具

用法：
  python3 Tools/remote_keys.py keygen                 # 生成密钥对 → remote_keys.json
  python3 Tools/remote_keys.py sign config.json       # 用私钥签一份配置 → envelope.json
  python3 Tools/remote_keys.py verify envelope.json   # 用公钥验签

config.json 示例：
{
  "schema": 1,
  "issuedAt": 1765000000,
  "ttl": 604800,
  "notice": "今晚 23:00 维护 10 分钟",
  "minVersion": "1.0.2",
  "updateURL": "https://example.com/yunx",
  "flags": {"vault": true, "decryptLab": true},
  "hosts": [
    {"host": "drive-pc.quark.cn", "base": "https://edge.example.com/quark"}
  ],
  "licenseEndpoints": []
}

签名覆盖的是配置 JSON 的原始字节，所以：
  * 服务端必须签「将要下发的那个字符串」本身，不要先美化再签
  * 客户端不做 JSON 规范化
"""
import base64
import json
import pathlib
import sys

try:
    from cryptography.hazmat.primitives.asymmetric.ed25519 import (
        Ed25519PrivateKey,
        Ed25519PublicKey,
    )
    from cryptography.hazmat.primitives import serialization
except ImportError:
    sys.exit("缺少 cryptography：pip3 install cryptography")

KEYS = pathlib.Path("remote_keys.json")


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


def keygen() -> None:
    if KEYS.exists():
        sys.exit(f"{KEYS} 已存在，删掉再生成（旧密钥签的配置会全部失效）")
    private = Ed25519PrivateKey.generate()
    raw_private = private.private_bytes(
        encoding=serialization.Encoding.Raw,
        format=serialization.PrivateFormat.Raw,
        encryption_algorithm=serialization.NoEncryption(),
    )
    raw_public = private.public_key().public_bytes(
        encoding=serialization.Encoding.Raw,
        format=serialization.PublicFormat.Raw,
    )
    KEYS.write_text(json.dumps({
        "private_b64": b64(raw_private),
        "public_b64": b64(raw_public),
    }, indent=2))
    KEYS.chmod(0o600)
    print("私钥：remote_keys.json（不要提交到仓库、不要放进 App）")
    print("公钥（填进 Info.plist 的 RemoteConfigPubKey，或 RemoteConfigStore.publicKeyBase64）：")
    print(b64(raw_public))
    print()
    print("Workers 端验签/签名用同一条私钥；客户端只留公钥。")


def load_private() -> Ed25519PrivateKey:
    if not KEYS.exists():
        sys.exit("没有 remote_keys.json，先跑 keygen")
    raw = base64.b64decode(json.loads(KEYS.read_text())["private_b64"])
    return Ed25519PrivateKey.from_private_bytes(raw)


def sign(config_path: str) -> None:
    payload = pathlib.Path(config_path).read_bytes()
    json.loads(payload)  # 只做格式检查
    signature = load_private().sign(payload)
    envelope = {"p": b64(payload), "s": b64(signature)}
    out = pathlib.Path("envelope.json")
    out.write_text(json.dumps(envelope, separators=(",", ":")))
    print(f"已写出 {out}（{len(payload)} B payload）")


def verify(envelope_path: str) -> None:
    envelope = json.loads(pathlib.Path(envelope_path).read_text())
    payload = base64.b64decode(envelope["p"])
    signature = base64.b64decode(envelope["s"])
    public = Ed25519PublicKey.from_public_bytes(
        base64.b64decode(json.loads(KEYS.read_text())["public_b64"])
    )
    public.verify(signature, payload)
    print("验签通过")
    print(json.dumps(json.loads(payload), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    command = sys.argv[1]
    if command == "keygen":
        keygen()
    elif command == "sign" and len(sys.argv) == 3:
        sign(sys.argv[2])
    elif command == "verify" and len(sys.argv) == 3:
        verify(sys.argv[2])
    else:
        sys.exit(__doc__)
