#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
字符串加密工具
==============
把敏感字符串（API 地址、密钥）编译成密文，运行期解密。
效果：`strings App` 搜不到明文，静态分析成本大幅提高。

用法:
  python3 Tools/secure_strings.py "https://api.example.com"
  # 输出可直接粘进 Swift 的密文
"""
import base64, hashlib, secrets, sys
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

# 必须与 SecureString.swift 里的 salt 一致
BUNDLE_ID = "com.yunx.ios"
SALT = "yunx-license-v1"

def key() -> bytes:
    return hashlib.sha256(f"{BUNDLE_ID}|{SALT}".encode()).digest()

def encrypt(plain: str) -> str:
    nonce = secrets.token_bytes(12)
    ct = AESGCM(key()).encrypt(nonce, plain.encode(), None)
    return base64.b64encode(nonce + ct).decode()

def decrypt(b64: str) -> str:
    raw = base64.b64decode(b64)
    return AESGCM(key()).decrypt(raw[:12], raw[12:], None).decode()

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    if sys.argv[1] == "--decrypt" and len(sys.argv) > 2:
        print(decrypt(sys.argv[2]))
    else:
        for s in sys.argv[1:]:
            print(f'{s}\n  → "{encrypt(s)}"')
