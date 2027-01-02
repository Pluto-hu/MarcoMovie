"""Offline issuer. Use the existing AI Lab key outside the worktree. No secret is shipped."""
import argparse
import base64
import json
from pathlib import Path
import secrets
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import gen_ai_beta_code as lab
import sign_manifest as ed


def encode(data):
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def issue(seed_path, days=0):
    """Create a transferable signed voucher. Each device may unlock one additional item."""
    if not 0 <= days <= 3650:
        raise ValueError("有效期为 0 到 3650 天")
    seed, pub = lab.read_ed25519_seed(seed_path)
    if pub.hex() != lab.DEFAULT_PUBKEY_HEX:
        raise ValueError("签发密钥与客户端公钥不匹配")
    payload = {"v": 2, "id": secrets.token_hex(16), "extra": 1, "exp": int(time.time()) + days * 86400 if days else 0}
    data = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode()
    return "MMBUDDY1." + encode(data) + "." + encode(ed.sign(seed, b"marco-buddy-v1:" + data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="签发可直接输入的 MarcoBuddy 兑换码。每台设备限额外领取一件单品，离线码不限制跨设备使用。")
    parser.add_argument("--seed", type=Path, required=True, help="已有 AI 实验室签发密钥的本地路径")
    parser.add_argument("--days", type=int, default=0, help="兑换有效天数，默认不限时")
    options = parser.parse_args()
    print(issue(options.seed, options.days))
